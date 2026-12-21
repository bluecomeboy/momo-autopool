#!/bin/sh
# =============================================================================
# 仓库卫生自检：确认没有敏感/临时文件被纳入版本控制。
#
# 背景：早期临时检测用 `env.conf` 子串匹配，误把安全的 env.conf.example
#       判为敏感文件。本脚本改用"完整文件名/basename 精确匹配"，并显式把
#       *.example 模板列为白名单，消除该类误报。
# 用法：sh tests/test_repo_hygiene.sh   （在仓库根目录执行亦可）
# 退出码：0=干净；1=发现问题
# =============================================================================
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

rc=0
pass(){ echo "  [PASS] $1"; }
bad(){  echo "  [FAIL] $1 -> $2"; rc=1; }

# 用 git ls-files 检查真实被追踪的文件，按完整相对路径/精确后缀匹配。
absent(){ # $1=grep -E 模式  $2=说明
    hits=$(git ls-files | grep -E "$1" || true)
    [ -z "$hits" ] && pass "$2" || bad "$2" "$hits"
}

echo "=== repo hygiene ==="
absent '(^|/)env\.conf$'          'no real config/env.conf tracked'
absent '\.pyc$'                   'no compiled *.pyc tracked'
absent '(^|/)__pycache__/'        'no __pycache__ tracked'
absent '(^|/)\.verify/'           'no .verify/ build artifacts tracked'
absent '\.bak$|\.bak-'            'no backup files tracked'
absent '\.imported$'              'no .imported files tracked'

# env.conf.example 是安全模板，必须在库内且不含真实凭证。
if git ls-files --error-unmatch config/env.conf.example >/dev/null 2>&1; then
    pass 'env.conf.example tracked (safe template, whitelisted)'
else
    bad 'env.conf.example tracked' 'missing'
fi
# 模板里只允许出现 uci 键名，不得出现真实 secret / 已知测试值 / 32 位十六进制串。
if grep -qE '587885|f7c7ebec|Bearer [A-Za-z0-9]{20,}|[0-9a-f]{32}' config/env.conf.example; then
    bad 'env.conf.example has no credential-like value' \
        "$(grep -nE '587885|f7c7ebec|Bearer [A-Za-z0-9]{20,}|[0-9a-f]{32}' config/env.conf.example | head -3)"
else
    pass 'env.conf.example has no credential-like value'
fi

echo "=== summary: $([ "$rc" -eq 0 ] && echo CLEAN || echo DIRTY) ==="
exit "$rc"

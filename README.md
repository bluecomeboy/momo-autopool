# momo-autopool —— 可复刻的 momo 订阅池自动化项目

把在一台 Kwrt/OpenWrt 路由上对 `momo` 插件的二次开发，整理成一个**可迁移、可配置、可回退**的独立项目。核心能力原样保留，所有环境相关的路径、端口、阈值集中到一个配置文件 `config/env.conf`，换路由时只改这一处。

![LuCI 自动重建状态页](docs/images/status-page.png)

> 上图为 LuCI「服务 → Momo → 自动重建状态」实测截图：卡片区显示重建状态、自愈心跳、AUTO/UDP 池数量与门槛，下方支持在线调参与手动重建。详见 [运维手册 5.1](docs/05-运维手册.md)。

| 项目项 | 内容 |
| --- | --- |
| 目标平台 | OpenWrt / Kwrt（opkg），mipsel_24kc / aarch64 / x86_64 均可（逻辑与架构无关） |
| 依赖插件 | `momo` + `luci-app-momo` + `sing-box`（由插件提供） |
| 运行时 | Python 3（yamlmini 已内置于 `core/`）、bash/sh、curl、uci、ubus、flock |
| 配置单一来源 | `config/env.conf`（由 `env.conf.example` 复制而来） |
| 安装位置 | 源码整包放 `PREFIX`（默认 `/etc/momo/autopool`），脚本部署到 momo 原有路径 |
| 状态面板 | yacd 浮动胶囊 + LuCI「自动重建状态」页 + ubus 在线操作接口 |
| 许可证 | MIT（见 `LICENSE`，含依赖项目致谢） |
| 版本 | v1.2.2（2026-12-22，新增 OOM 内存防线诊断与 doctor 自检项；v1.2.1 含全局 DNS 出口改造、落地回归修复与临时路径发布门禁，v1.2 为早期里程碑） |

---

## 1. 它解决什么问题

原插件只做「订阅刷新 → 生成配置」，缺少质量筛选、自愈与可观测。本项目在不改 momo 核心的前提下，叠加了一条完整流水线：

**订阅签名监控 → 候选去重 → 阶梯实测（dead 跳过/定期复活）→ 延迟评分 → 带宽门 → 跨轮并集 → YouTube CDN 复测 → 生成并热加载配置 → 健康自检**，并把每一步的状态暴露到面板，支持手动重建与在线调参。

## 2. 目录结构

```
momo-autopool-portable/
├── README.md                       # 本文件：总览 + 快速开始
├── config/
│   ├── defaults.sh                 # ★ 统一默认参数（shell 脚本唯一权威默认来源）
│   ├── env.conf.example            # ★ 适配层主配置（迁移时唯一必改文件）
│   ├── pool_policy.json.example    # 选池策略（门槛/区域/协议/urltest URL）
│   └── mixin.uc.example            # DNS/DoH 覆盖示例（可选）
├── lib/
│   ├── adapt.sh                    # Shell 适配层：加载 env.conf + 默认值兜底
│   └── momoenv.py                  # Python 适配层：读取同一个 env.conf
├── core/                           # 核心流水线（保留原逻辑，路径已参数化）
│   ├── gen.py                      # 订阅解析/三元组去重/评分/选池/生成 profile
│   ├── yamlmini.py                 # 轻量 YAML 解析依赖（随项目携带）
│   ├── measure.sh                  # 串行多 URL 实测（插件原始）
│   ├── measure_bw.py               # 带宽实测（插件原始）
│   ├── measure_step.sh             # 阶梯式实测：dead 跳过 + 每 N 轮复活
│   ├── merge_pool.py               # 跨轮优质节点并集
│   ├── yt_real.py                  # YouTube CDN 真实速度判据
│   ├── update_sub.sh               # 重建主流程（备份→实测→选池→部署→回滚）
│   ├── watch.sh                    # 订阅守望者：签名变化触发、抢占式重建
│   └── doctor.sh                   # 健康自检（单实例/FATAL/API/漂移/深检）
├── ui/                             # 状态与操作层
│   ├── status.py                   # 状态源：每分钟写 status.json（原子替换）
│   ├── luci_status.js              # LuCI 卡片式状态页（含在线设置与手动重建）
│   ├── momo.rebuild                # ubus 接口（trigger/set_heartbeat/set_policy）
│   ├── momo-status-acl.json        # rpcd ACL 模板
│   ├── momo-status-menu.json       # LuCI 菜单模板
│   ├── yacd_patch.py               # 向 yacd 注入状态胶囊 + 刷新 PWA 缓存
│   ├── patch_guard.py              # 向 guard.sh 注入心跳行（幂等）
│   ├── manual_build.sh             # 手动重建触发（与 watcher 互斥语义一致）
│   ├── set_heartbeat.sh            # 心跳阈值/巡检间隔写入
│   └── set_policy.sh               # 带宽门槛写入
├── bin/                            # 部署与运维
│   ├── deploy.sh                   # ★ 一键部署入口（编排全阶段，幂等+回滚+并发锁）
│   ├── check_config.sh             # 配置自检（语法/必填/占位符/端口）
│   ├── check_ports.sh              # ★ 端口占用检查（区分本服务/其他进程）
│   ├── preflight.sh                # 部署前兼容性探测（只读）
│   ├── install.sh                  # 安装（幂等 + 时间戳备份）
│   ├── harden_momo.sh              # ★ 插件层加固（853 劫持/fd 上限/安全重启；可选）
│   ├── verify.sh                   # 安装后验证
│   ├── healthcheck.sh              # 运行态健康检查
│   ├── migrate.sh                  # 跨路由导出/导入配置与状态
│   └── uninstall.sh                # 卸载 / 从备份回滚
├── tests/
│   ├── test_offline.py             # 离线功能测试（无需路由，python3 运行）
│   ├── test_deploy_offline.sh      # 部署编排冒烟测试（无需路由）
│   ├── test_harden_offline.sh      # 插件加固测试（桩化，无需路由）
│   ├── test_luci_compat_offline.sh # LuCI 压缩视图补丁幂等测试（无需路由）
│   ├── test_repo_hygiene.sh        # 仓库敏感文件精确匹配自检（防误报）
│   └── test_temp_path_gate.sh      # ★ 发布门禁：临时路径残留检测 + 渲染一致性
└── docs/
    ├── 01-架构与功能.md
    ├── 02-部署与迁移.md
    ├── 03-配置参考.md
    ├── 04-兼容性.md
    └── 05-运维手册.md
```

## 3. 快速开始（在新路由上）

### 3.1 一键部署（推荐，单条命令）

```sh
# 上传整包后，一条命令完成：配置检查 → 依赖安装 → 构建安装 → 服务启动 → 部署后验证
scp -r momo-autopool-portable root@<router>:/etc/momo/autopool
ssh root@<router> 'cd /etc/momo/autopool && sh bin/deploy.sh --install-deps --bootstrap'
```

> **全新路由**（尚未在 LuCI 添加/刷新订阅）：加 `--bootstrap`，把订阅/secret/profile/面板等待就绪项降为 WARN，部署后只校验安装结构，跳过依赖节点的 `healthcheck`。
> **依赖已就绪的老路由**：`sh bin/deploy.sh`（无需 bootstrap，仍执行完整 verify + healthcheck）。
> **生产环境**：加 `--rollback-on-fail`（任一阶段失败自动从最近备份回滚）。
> **部署后立即重建**：再加 `--rebuild`（异步触发，不阻塞）。
> **含 momo 插件层加固**：再加 `--harden`，把 DoT 853 纳入 DNS 劫持、把 sing-box fd 上限写入 UCI、并用安全重启收敛单实例（改插件文件前自动备份；默认关，需显式开启）。

**前置条件**：① 目标机为 OpenWrt/Kwrt（opkg 环境）且为 root，架构 mipsel_24kc / aarch64 / x86_64 均可（sing-box 需有对应架构二进制）；② 已有 **Python 3.x**（仅标准库、无 pip 依赖）与基础命令 `opkg/uci/ubus/curl/ip/awk/sed/grep/md5sum/setsid/logread/crontab/flock`（`preflight.sh` 逐项检查；缺 `flock` 直接退出码 2；`--install-deps` 只补 `momo`/`luci-app-momo`/`sing-box`，Python 与基础命令需固件自带或手动 `opkg install`）；③ 整包保持 `core/ ui/ lib/ config/ bin/` 同级相对结构（源码放 `/etc/momo/autopool`，运行时文件由 `install.sh` 复制到 `/etc/momo/auto` 等系统路径；源码包**无需手动 chmod**，脚本均以 `sh`/`python3` 显式调用，安装时自动设权限）；④ 首次部署核对 `config/env.conf` 的路径与端口（缺省时脚本自动生成模板副本，按 `docs/03-配置参考.md` 修改）；⑤ 关键端口（API 9090 / mixed 7891 / DNS 1053 / redirect 2080）未被其他进程占用（部署前默认检查，可用 `DEPLOY_PORT_CHECK=0` 关闭）。

部署脚本会：加载 `config/defaults.sh` 统一默认参数 → 校验 `env.conf` → **端口占用检查** → 探测/按需安装依赖 → 备份并渲染安装 → 启动服务 →（可选）插件层加固 → 运行 `verify.sh`（bootstrap 下跳过 `healthcheck`）。全程有时间戳日志（`$BASE/logs/deploy-*.log`），重复执行安全（幂等 + 并发锁 + 重建互斥）。**现行落地方案（基线快照、强制不变式、部署后核对、菜单缓存/自愈 cron 回归处置、发布门禁）见 `docs/02-部署与迁移.md` 第 2.0.1 节**；常见失败处理见同文档「常见失败与处理」。

### 3.2 分步部署（需要逐阶段确认时）

```sh
# 1) 上传整包到目标路由
scp -r momo-autopool-portable root@<router>:/etc/momo/autopool

# 2) 生成并按新路由修改配置（重点核对路径与端口）
cd /etc/momo/autopool
cp config/env.conf.example config/env.conf
vi config/env.conf            # 只改这里；说明见 docs/03-配置参考.md

# 3) 配置自检（新增：校验语法/必填/占位符/端口范围）
sh bin/check_config.sh

# 4) 部署前探测（只读，确认依赖齐全）
sh bin/preflight.sh

# 5) 安装（自动备份 + 渲染模板 + 注册 cron/rpcd）
sh bin/install.sh

# 6) 验证
sh bin/verify.sh
sh bin/healthcheck.sh

# 7) 观察首个订阅刷新后的自动重建
#    打开 http://<router>/cgi-bin/luci/admin/services/momo/status
#    或 yacd 面板右下角状态胶囊
```

**从旧路由迁移**：在旧机 `sh bin/migrate.sh export`，把包拷到新机后 `sh bin/migrate.sh import <包目录>`，再改 `env.conf` 并执行 `sh bin/deploy.sh`。详见 `docs/02-部署与迁移.md`。

## 4. 设计原则

1. **单一配置来源**：所有环境相关值都在 `env.conf`；Shell 用 `adapt.sh` source，Python 用 `momoenv.py` 读取，二者解析同一文件，避免两处漂移。出厂默认值集中在 `config/defaults.sh`（Shell 侧）与 `lib/momoenv.py` 的 `DEFAULTS`（Python 侧），新增参数必须同步这两处。
2. **保留核心逻辑**：`gen.py`、`update_sub.sh` 等核心算法与原实现一致，只把硬编码路径/端口/阈值改为变量，默认回退值等于原值，因此"不改配置也能跑"。
3. **模板渲染**：ucode/ACL/菜单/视图中的路径用 `__BASE__` 等占位符，安装时按 `env.conf` 渲染，杜绝跨路由路径残留。
4. **幂等与可回退**：`install.sh` 每次先做时间戳备份；`patch_guard.py`、`yacd_patch.py` 幂等；`uninstall.sh --rollback` 可从最近备份还原。
5. **敏感信息不外泄**：配置文件不含密码/API secret，运行时从 `uci` 读取；迁移包不导出 secret。

## 5. 关键能力对照

| 能力 | 实现文件 | 说明 |
| --- | --- | --- |
| 一键部署（幂等/回滚/分级验证） | `bin/deploy.sh` | 单命令完成依赖安装→配置检查→端口检查→构建→服务启动→装后验证；`--bootstrap` 适配全新路由 |
| 端口占用防护 | `bin/check_ports.sh` | 部署前区分端口空闲/本服务占用/其他进程占用，避免服务起不来 |
| 插件层加固（可选） | `bin/harden_momo.sh` | 853 DoT 劫持 + fd 上限写入 UCI + 安全重启收敛单实例；幂等、带备份、`--harden` 开启 |
| 多订阅聚合 + 三元组去重 | `core/gen.py` | 按 `(type,server,port)` 去重，消除别名重复 |
| dead 跳过 + 定期复活 | `core/measure_step.sh` | 每 `REVIVE_EVERY` 轮全量复测 |
| 带宽门 + 跨轮并集 | `core/gen.py` + `core/merge_pool.py` | 门槛可在线调，合格不足时按带宽降序放宽 |
| YouTube CDN 复测 | `core/yt_real.py` | 以真实 CDN 速度为唯一判据，`min_keep` 兜底 |
| 抢占式重建 + 失败回滚 | `core/watch.sh` + `core/update_sub.sh` | 区分 watcher 本体与重建任务 PID |
| 自愈心跳 | `ui/patch_guard.py` | 每次 cron 写心跳戳，面板按阈值判活 |
| 状态可观测 | `ui/status.py` + `ui/luci_status.js` + `ui/yacd_patch.py` | 卡片页 5 秒刷新，胶囊 10 秒刷新 |
| 在线操作 | `ui/momo.rebuild` + `ui/*.sh` | 手动重建、心跳参数、带宽门槛 |

## 6. 验证状态

本地离线验证全部通过：

- Python / Shell / JS / JSON 语法校验：全部 OK
- 离线功能测试 `tests/test_offline.py`：**80/80 PASS**（配置三处同源、模板占位符、LuCI 菜单 key 相对路径、luci-compat 纳入部署、DNS 全局出口规则顺序与回退）
- 部署编排冒烟测试 `tests/test_deploy_offline.sh`：**26/26 PASS**（配置自检、失败中止、锁清理、bootstrap 分级、**guard cron 保留且唯一**、status cron、bootstrap 统一命名、**依赖冲突/服务启动失败均非 0 且提示清晰**、端口重复拒绝、**bootstrap 渲染 view/ACL 路径 == 配置**）
- 插件加固测试 `tests/test_harden_offline.sh`：**17/17 PASS**（853 劫持改写/备份、fd UCI、**重复加固全 skip 不删表**、模板不匹配安全跳过）
- LuCI 兼容自愈测试 `tests/test_luci_compat_offline.sh`：**8/8 PASS**（压缩单行视图补丁、幂等、覆盖后重打、备份保留）
- 仓库卫生自检 `tests/test_repo_hygiene.sh`：**8/8 PASS / CLEAN**（敏感文件精确匹配，`env.conf.example` 白名单防误报）
- **临时路径发布门禁 `tests/test_temp_path_gate.sh`：11/11 PASS**（部署源无临时目录字面量、离线测试四个接口路径隔离、四模板全渲染、verify 含渲染一致性断言、实际渲染路径==配置、负向自测确认被污染产物必 FAIL）
- 配置自检 `bin/check_config.sh` 对 example：**70 PASS / 0 FAIL**；对坏端口/重复端口正确拒绝
- 模板渲染测试：占位符全部正确替换，渲染后 JSON 合法
- `gen.py pick` / `gen.py build` 端到端（样例订阅）：产出合法 profile，端口/URL/规则路径均来自适配层

实机落地已于 2026-12-20 在目标路由完成：单命令部署 `DEPLOY OK`，路由端 `verify.sh` **26 PASS / 0 FAIL**（2026-12-21 同步新版后路由实测，含 2 项渲染路径一致性断言）、`healthcheck` doctor OK；853 劫持、fd 16384、状态页菜单、自愈 cron 与心跳均已核对。同日补修 LuCI 兼容自愈脚本（压缩视图补丁 EOF 追加），已同步路由并确认补丁生效、循环停止。落地后的回归修复与现行门禁见 `docs/02-部署与迁移.md` 第 2.0.1 节。

## 7. 版本更新记录

### v1.2.2（2026-12-22）— OOM 根因诊断与内存防线

本轮聚焦路由在大规模重建时的 OOM（内存耗尽）问题：先深度定位根因，再把结论与防护固化进项目。系统层已稳定（无 OOM、内存充裕、load 低）；节点质量问题需换订阅源解决，与内存无关。

**新增 / 变更**

- **OOM 根因深度诊断**（`docs/05-运维手册.md` 5.11 节）：实测推翻三个旧判断——出站数非主因（1313 出站 RSS 仅 70MB）、探测非并发（串行单 curl）、Go 堆未泄漏（全系统匿名页仅 30MB）；给出三层根因：sing-box 因 `oom_score` 最高（769 vs 其他 668）成为替罪羊、真正峰值来自重建窗口的 Python 大 JSON 堆与 page cache、OOM→guard 重启→watcher 重建的恶性循环；并说明"重启只是清零、不是修复"
- **三道内存防线**：配置瘦身（出站 562→89，降基线）、zram 200MB swap（峰值换页、开机自启）、GOMEMLIMIT 128MiB（插件原生 uci 选项 `momo.procd.env_go_mem_limit`，Go heap 主动 GC，升级不覆盖）；以 1313 出站压力测试验证 OOM=0、内存未跌破 120MB
- **doctor.sh 新增 4 项只读自检**（`core/doctor.sh`）：GOMEMLIMIT 注入、zram 挂载、OOM 累计计数（历史项不判 FAIL）、oom_score top；`/proc` 扫描加存在性保护消除噪声，原 8 项保留
- **两项"评估后不做"决策**（记入 5.11 节）：sing-box `oom_score_adj=-100` 会把刀转向 rpcd/nginx（后台与 WiFi 断）、重建脚本正 adj 在 SIGKILL 下触发不了回滚 trap——均不实施
- **修复历史漂移**：运行时 `/etc/momo/auto/gen.py` 第 717 行 DoH 兜底由旧 IP 形式 `1.1.1.1/dns-query` 更新为 `cloudflare-dns.com`，与源码包一致
- 版本行升至 v1.2.2；`docs/02-部署与迁移.md` 变更记录补一行

**验证**：本地离线全绿（deploy 26/26、harden 17/17、luci 8/8、hygiene CLEAN、临时路径门禁 11/11）；路由 doctor 实跑全绿；本地提交、路由三处 md5 一致。

> 节点选择原则不变：AUTO 按 urltest 优选；用户指定节点保持；指定节点失效才自动切回 AUTO。

### v1.2.1（2026-12-21）— 门禁与回归修复版

临时路径发布门禁（11/11 PASS）、装后渲染一致性断言（verify 26 PASS）、离线测试路径隔离、DNS 兜底域名形式、状态页菜单缓存自愈块修复。详见 [Release v1.2.1](https://github.com/bluecomeboy/momo-autopool/releases/tag/v1.2.1)。

### v1.2（2026-12-20）— 首个可迁移版本

订阅池聚合与质量筛选、自愈重建、状态面板、一键部署、全局 DNS 出口与防泄漏、节点优选原则。详见 [Release v1.2](https://github.com/bluecomeboy/momo-autopool/releases/tag/v1.2)。

## 8. 文档索引

- [01 架构与功能](docs/01-架构与功能.md)
- [02 部署与迁移](docs/02-部署与迁移.md)
- [03 配置参考](docs/03-配置参考.md)
- [04 兼容性](docs/04-兼容性.md)
- [05 运维手册](docs/05-运维手册.md)

## 9. 许可证与致谢

本项目以 **MIT 许可证** 发布（见 [LICENSE](LICENSE)）。项目建立在 momo 插件、
sing-box、yacd、OpenWrt/LuCI 等开源项目之上，具体致谢见 `LICENSE` 末尾的
「致谢 / Acknowledgements」章节。

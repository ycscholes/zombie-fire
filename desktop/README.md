# 向僵尸开炮日常助手（macOS）

这是一个本机中文桌面面板，复用仓库已有任务目录，通过 Tauri 启动打包的 Python sidecar。默认开启模拟运行；脚本执行结束只说明任务流程结束，不代表游戏已确认领取奖励。

## 构建

首版 `.app` 需要在 macOS 上构建。准备 Node.js 22、Rust stable、Xcode Command Line Tools（提供 `clang`）和 Python 3。首次构建会在本目录建立 `.venv`，安装已固定版本的 PyInstaller，并把 Python runtime 打入 worker sidecar；运行后的 App 不调用仓库目录、Homebrew Python 或 clang。

### 首次设置本地签名

先在 `desktop/` 目录设置一次本机签名身份：

```sh
npm run setup:signing
```

脚本在当前用户的登录钥匙串中创建或复用名为 `Zombie Fire Daily Local Code Signing` 的自签名身份。只将证书的 `codeSign` 用途信任写入用户钥匙串；私钥不可导出，并限制为 `/usr/bin/codesign` 使用。身份指纹保存在 `~/Library/Application Support/向僵尸开炮日常助手/signing/identity.sha1`。脚本不会静默轮换证书；如果证书丢失、指纹不匹配或钥匙串无法访问，会停止并说明原因。macOS 可能显示钥匙串解锁或信任授权提示，请按系统提示处理；脚本不收集钥匙串密码。

这是仅供本机的签名，不是 Developer ID 签名，也没有公证，不能作为面向其他用户分发的安装包。首次改用该稳定身份后，若 macOS 为旧 ad-hoc 版本保存的辅助功能授权不再匹配，需要从 `/Applications` 打开新版本，并在“辅助功能”中重新授权。后台输入不请求自动化权限。如果系统提示 `codesign` 使用签名私钥，请选择“始终允许”；“允许”只授权本次调用，后续签名可能再次提示。不要在聊天中提供钥匙串密码。之后每次升级都会复用同一证书及默认 designated requirement。此前旧版本机包已验证一次完整重建升级后辅助功能授权仍有效；该结果不覆盖本次后台输入版本，也不保证更换签名身份或重装系统后授权仍保留。

### 日常升级

之后在 `desktop/` 目录使用一个命令构建、签名并安装：

```sh
npm run upgrade:macos
```

升级会先检查签名身份和所有路径下的助手/worker 进程，再运行完整构建。它拒绝覆盖运行中的自动化，不会结束进程。安装包先复制并验证到 `/Applications` 同卷暂存目录，再原子替换；旧 `.app` 会保留为带时间戳的 `.backup-*` 目录，用户配置仍保存在 `~/Library/Application Support/app.codex.zombiefire.daily/`。若复制或验证失败，会尝试恢复原安装。没有自动 `sudo` 或管理员权限回退；如果当前用户无法写入 `/Applications`，命令会失败并保留旧版本。

若 `/Applications` 已经安装了旧 ad-hoc 版本，首次切换时新旧 designated requirement 不同，常规升级会安全停止。请先手动将那一份旧包移动到 `/Applications` 中其他名称作为备份，再运行升级；不要删掉用户配置目录。当前没有旧安装时可以直接运行上面的命令。

需要核对两个构建时，可比较 app、worker 和输入 helper 的 designated requirement：

```sh
bash ./scripts/compare-macos-requirements.sh \
  "/path/to/旧版/向僵尸开炮日常助手.app" \
  "/path/to/新版/向僵尸开炮日常助手.app"
```

比较要求两边都通过 strict 签名验证，并拒绝仅绑定 `cdhash` 的 requirement。

自动安装步骤的失败保护测试可运行：

```sh
npm run test:macos-upgrade
```

该测试使用临时目录和替身签名校验，覆盖正在运行、requirement 改变、权限失败、暂存后校验失败及旧包回滚；不访问钥匙串、不执行真实构建或安装。

### 仅构建交付包

需要只生成本地 release 包而不安装时：

```sh
cd desktop
npm run build:app
```

此命令要求先设置本地签名身份，会从 `scripts/zombie_background_input.m` 构建并打包后台输入 helper、worker sidecar、Web 界面与 `.app`，但不会更改 `/Applications`。更新任务目录、参数或输入流程后，日常使用建议运行 `npm run upgrade:macos`。

唯一交付包位于 `desktop/release/向僵尸开炮日常助手.app`。Tauri 的 `target` 目录只作构建暂存；签名验证成功后会清理其中的 `.app`，避免留下第二份容易混淆的应用。签名覆盖 worker、点击 helper 与整个 `.app`，并通过 strict 验证。应用的权限提示不会替您开启系统设置开关；系统事件授权通过只读查询检查，不代表辅助功能已授权。商城「特惠礼包」的免费金币检查会截取商品卡片并识别文字。截图或识别不可用时，该项跳过。请先保持“模拟运行”，确认游戏窗口和起始页面，再切换实时执行。

输入 helper 通过运行时能力握手确认 `zombie-background-input/v1` 的目标窗口操作。事件定位依赖 macOS 私有 `CGEventSetWindowLocation` SPI；若当前系统没有该符号或能力不完整，任务会停止，不会回退到抢前台或全局 HID 点击。macOS 更新可能改变此 SPI，届时需要重新验证 helper。

开发预览也使用相同的独立 worker：

```sh
cd desktop
npm ci
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements-build.txt
.venv/bin/python scripts/build-helper.py
npm run build:worker
npm run tauri -- dev
```

## 安全自检

构建 sidecar 后可以运行：

```sh
npm run self-test
# 也可以指定签名后的 .app 内 worker 做同一项安全模拟自检
npm run self-test -- "/absolute/path/向僵尸开炮日常助手.app/Contents/MacOS/zombie-fire-worker"
```

自检会在临时工作目录且清除 helper 环境覆盖后，检查冻结 worker 内置 helper 的能力握手与只读窗口枚举，再检查任务目录并以单条“日历礼包”命令运行模拟流程；它不会发送鼠标输入，也不会启动完整每日任务。该离线检查证明 helper 被打包且可运行，不证明游戏消费了后台输入；本次后台版本的目标游戏响应仍须单独验收。

## 使用

- “每日任务”按游戏底部 Tab → 模块 → 任务三级展示，叶子始终按 `DAILY_TASK_IDS` 的业务顺序排列；可增删、启用或停用，并可从指定任务起跑。页面保留执行控制和起点，不单独维护任务参数。
- “单条命令”会按 worker 提供的参数目录生成选择器、数字输入和开关；输入方式默认为“后台窗口输入（不抢前台）”，历史 backend 配置会迁移到该模式，且不再提供前台/全局输入选项。入口页面会跟随 `--from-task` 选择变化。与日常阶段重叠的参数只保存一份，单条命令和每日阶段会读取同一值。
- App 参数表单默认领取状态为“可领取”、动画状态为“已勾选”，任务领取数为 3；普通/广告巡逻次数、军团扫荡次数、基地挑战次数和等待值沿用每日复合命令的现有默认值。它们是表单默认配置，不代表当前游戏页面状态；直接 CLI 的 gate 参数仍需显式提供，否则相应任务安全跳过。
- 通行证命令要求分别确认绿色免费“一键领取”和当天直免“签到”状态；留空会安全跳过对应点击并标记部分完成。周日下拉只沿作战计划左侧空边缘拖动一次，坐标为截图布局推断，尚未实机验证。
- 业务等待按当前命令展示，综合每日命令可查看全部等待组。每日任务列表可独立滚动，并在界面刷新时保留滚动位置。
- 每日任务包含邮件后的两局精英战斗和征途礼物前的一次兽巢围猎。对应独立命令、输入前检查和续跑入口见[脚本说明](../scripts/README.md#首页精英战斗)。
- 固定点击与拖动坐标由 `~/Library/Application Support/app.codex.zombiefire.daily/coordinates.json` 管理；首次启动会从随包默认文件创建它。按稳定动作 ID 修改 `x`/`y` 后，下次任务运行即读取新坐标，不需要重新构建或安装。坐标以游戏窗口左上角为原点，基准大小为 508×949；只有首次安装包含外置坐标加载逻辑的版本时才需要升级一次。
  - macOS 可用 `open -t "$HOME/Library/Application Support/app.codex.zombiefire.daily/coordinates.json"` 打开文件；动作 ID 可从 `actions` 键名查找，保存后用 `python3 -m json.tool "$HOME/Library/Application Support/app.codex.zombiefire.daily/coordinates.json" >/dev/null` 检查 JSON 格式。
- 任务业务等待由 `~/Library/Application Support/app.codex.zombiefire.daily/business_waits.json` 管理；首次启动会从随包默认值创建。按 `waits` 下的任务组和稳定等待 ID 修改后，下一次 worker 运行就会读取，无需重新构建或安装。任务组包括 `base`、`home`、`journey`、`patrol`、`legion`、`legion_journey_gifts`、`armed`、`mimic`、`mechanical_shock` 和 `battle_pass`；这里集中管理任务模块的 `BUSINESS_WAITS`、广告/领奖等等待表，以及原先散落在任务代码中的页面暂停。
  - macOS 可用 `open -t "$HOME/Library/Application Support/app.codex.zombiefire.daily/business_waits.json"` 打开文件。例如只覆盖巡逻广告等待：`{"schema_version":1,"waits":{"patrol":{"patrol_ad_start":35.0}}}`；未列出的值沿用默认值。配置接受 0 到 300 秒的有限数值；未知任务组、等待 ID、错误版本、非法类型或越界值会使 worker 在任务输入前停止。可用 `python3 -m json.tool "$HOME/Library/Application Support/app.codex.zombiefire.daily/business_waits.json" >/dev/null` 检查 JSON 格式。只有首次安装包含外置等待加载逻辑的版本时需要升级一次。
- 首页左侧入口映射：第 1 位是 `armed_descent_entry` `(77,169)`，按用户指定；第 4 位是 `mimic_card_library_entry` `(77,292)`，依据现有 `y=169、211、333` 间距估算，未实机验证。用户确认当前左侧没有机械震荡；`mechanical_shock_entry` 保留原坐标、不分配位置编号并禁用自动点击，桌面每日计划中也暂时停用该任务，等待新的槽位信息。
- App 参数表单默认领取状态为“可领取”、动画状态为“已勾选”，任务领取数为 3；普通/广告巡逻次数、军团扫荡次数、基地挑战次数和等待值沿用每日复合命令的现有默认值。它们是表单默认配置，不代表当前游戏页面状态。独立 CLI 的 `mechanical-shock` 默认使用 `checked`/`3`/`available`，`armed-descent` 默认使用 `checked`/`available`/`3`；这些固定假设可由参数覆盖，不代表页面观察。`daily-rewards` 及其他 CLI gate 仍需显式提供，否则相应任务安全跳过。
- 独立 `battle-pass-daily` 命令默认假设绿色免费“一键领取”和当天直免“签到”均可领取，可通过参数覆盖；默认值不代表页面观察。App 每日组合任务复用单条命令中的领奖设置，牌海列阵未设置时使用“可领取”默认值，保存“已领取”则跳过对应领奖；独立 CLI 留空仍跳过并标记部分完成。周日下拉只沿作战计划左侧空边缘拖动一次，坐标为截图布局推断，尚未实机验证。
- 领奖弹窗的展开和关闭采用固定时序。旧的领奖刷新和广告关闭等待仍可留在已有配置中，相关字段已从表单移除。
- 实时运行期间可使用界面停止按钮，或按 `⌃⌥⌘K` 请求停止。停止会先等待当前鼠标操作完成；进程未在宽限期内结束时，App 才会强制清理该次启动的进程组。
- 窗口默认不置顶，避免遮挡游戏和游戏内点击位置。需要时可点击右上角“置顶窗口”。
- 首页显示辅助功能状态。“检查权限”只读检查；“请求辅助功能授权”只会请求辅助功能并在需要时打开对应设置页。实时任务启动前会再次检查该权限；未授权或读取异常时任务不会启动。系统不会替用户开启开关。
- 中断后不会自动续跑。App 保存当前任务边界；重新开始时会从失败/停止任务开头重试，或在任务边界中断后选择下一项。
- 配置、进度和最近日志保存在 Tauri 用户数据目录（macOS：`~/Library/Application Support/app.codex.zombiefire.daily/`）。损坏配置可在界面中恢复；恢复前原始文件会复制为带时间戳的备份。

Windows 实时窗口识别和输入后端尚未实现。当前源码保留了可移植的界面与调度边界；未来 Windows 构建需补齐平台输入实现，并继续明确拒绝未支持的实时执行。


2026-11-03 点击验收：当前微信导航点击及业务 CLI 往返成功，helper 采样期间前台和鼠标位置保持不变；不代表完整每日流程已通过。拖动/滚动研究暂缓，见 [TODO](../TODO.md)。依赖拖动/滚动的步骤仍未验收，不应据此宣称完整后台运行。

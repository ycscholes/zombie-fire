# 后台输入 PoC 设计

> **历史 click PoC 设计：** 本文的“点击门已解除/全局接入”描述保留当时范围。当前完整目标还要求真实拖动、用户并发使用及各入口验收；执行以[2026-10-28 分阶段方案](../plans/2026-10-28-background-input-validation.md)为准，旧 click 证据不能解除这些门槛。

## 当前状态（2026-10-19）

- 窗口局部 click PoC 已在 Chrome 前台/off-Space 与 Calculator 前台/on-Space 两种状态下各自通过一次；两次点击都打开巡逻面板，三阶段前台 PID 和光标采样保持稳定。结构化输出已存入 [第一次 live 证据](../../evidence/background-input/windowlocal-live.json)、[第二次独立复验](../../evidence/background-input/windowlocal-independent.json)；关闭面板的对应记录也一并保存。
- 全局 core 路由现已接入共享 Python 输入/session、CLI 与 click/drag/scroll native helper；本轮新增离线时间戳/NonCoalesced 诊断和显式 PSN drag 候选，没有改变生产 click/drag/scroll。
- click 的可见业务结果已通过两次独立验证；生产 drag/scroll、raw HID drag、scroll-window 与 PSN drag 候选均未造成列表位移，生产 drag 与 raw HID drag 的前台对照也未造成位移。安装版 `.app` live worker 验收仍未完成。
- 本轮后台输入测试 36/36 通过，native helper clang 编译通过；离线 PID↔PSN 往返与事件差分已运行。GetProcessForPID/GetProcessPID 与 CGEventPostToPSN 在当前 SDK 标记为 deprecated，仍只作为显式诊断候选。
- 本文前面关于“不改全局”的描述是失败候选阶段的历史判断；第四候选两轮通过后，门槛已解除并进入全局接入。

## 目标

先验证 WeChat/WeApp 中「向僵尸开炮」窗口能否在不移动光标、不改变前台应用的情况下收到一次鼠标点击。验证成功后才评估把输入后端推广到 CLI、desktop worker、UI、sidecar 和打包应用。

## PoC 边界

- 独立命令 `python3 scripts/zombie_background_probe.py inspect` 只读枚举 WeChat/WeApp 的 AX 窗口，并用 PID、标题和矩形匹配唯一 CGWindow ID。
- `python3 scripts/zombie_background_probe.py click-patrol` 只用于首页可见时单次点击巡逻入口 `patrol_truck`；它复核 PID、window ID 和几何，拒绝歧义、不可见、最小化或前台仍为游戏的状态。
- `python3 scripts/zombie_background_probe.py check-nsevent` 只构造带 `windowNumber` 的公开 AppKit 鼠标事件，转换成 `CGEvent` 后读回 `NSEvent.windowNumber`，不投递输入。可选 `click-patrol-nsevent` 仅在往返字段保留时按 PID 投递一次。
- 按下与释放各调用一次 `CGEventPostToPid`，按下保持 80ms；写入 target PID 与 mouse window fields 91/92。全程不发全局 `CGEventPost`、不移动光标、不调用 activate/AXRaise，也不重试或回退到现有前台后端。
- helper 在按下前、按住中、释放后采样前台 PID 和光标。变化标为证据不稳定；用户同时操作造成的变化不能归因于 helper。
- 命令输出只证明事件已投递尝试和观测值；是否打开巡逻面板必须由协调者通过实际界面截图确认。

## 验收门

协调者先将另一个应用置于前台，再执行单次 `click-patrol`。只有游戏巡逻面板出现、前台 PID 在三个采样点保持为另一应用且光标稳定时，才记为 PoC 成功。若窗口不能唯一定位、事件不生效或观测变化，则保留 PoC 与证据，不改全局输入链路。

## 首轮实测

2026-10-19 首轮历史记录：只读探针唯一定位 WeChat PID `80645`、window ID `137684`、bounds `(49,39,508,949)`。Chrome PID `46174` 位于前台时，单次后台请求向游戏 PID 投递按下/释放；三次采样都保持 Chrome 前台，光标均为 `(756,918.5)`。点击点为 `(131,777)`。该次截图仍显示首页，巡逻面板未打开，业务验证失败。最初的前台 CLI 对照因锁屏未确认；解锁后重复前台 CLI `patrol_truck` 点击 `(83,771)` 确实打开巡逻面板，CUA 在游戏前台点击 `(844,474)` 又关闭面板，确认坐标、权限和游戏状态有效。这个结论只适用于首轮 PID-only 候选；之后的独立候选另行实测。

2026-10-19 离线构造自测：`python3 scripts/zombie_background_probe.py self-test-nsevent` 以合成 windowNumber `424242` 和坐标 `(123,456)` 创建按下/释放事件，没有枚举窗口、读取前台或光标，也没有投递输入。`NSEvent` 转为 `CGEvent` 并读回后，两个事件都保留 windowNumber 与坐标，类型分别为左键按下 `1`、左键释放 `2`，clickState 均为 `1`；输出 `passed: true`、`posted: false`。这只验证本机 AppKit 到 CGEvent 的构造字段，不证明 `CGEventPostToPid` 的路由或游戏响应。

上述判断记录了前几轮失败候选：前台对照因锁屏中断，后来解锁后确认了坐标；PID-only 与第二候选 NSEvent 投递没有打开巡逻面板。它们不代表后续第四候选的状态，也不能作为生产后端。

## 后续候选记录

2026-10-19 补充诊断确认 off-Space WeChat 窗口仍可唯一定位：Chrome 前台时，游戏 PID `80645` 的 `AXWindows` 为空，但 `focused_window` / `main_window` 返回标题「向僵尸开炮」、bounds `(1,33,508,949)`；CGWindow `139122` 与之匹配，`onscreen=false`，AX 明确 `minimized=false`。因此发现逻辑仅在“唯一 PID / bundle / 标题 / 几何 / CGWindowID 匹配且 AX 确认未最小化”时接受该窗口，`onscreen=false` 只作诊断，不触发激活或切换 Space。

第三候选 `click-patrol-synthetic-activation` 已做真实业务验证：Calculator PID `24157` 在前台，游戏窗口 `139122`；`CGEventPostToPid` 依次发送公开 AppKit `ApplicationActivated` 通知、mouseMoved、NSEvent down/up，三阶段采样中的前台与光标保持稳定，但截图里的游戏仍在首页，巡逻面板未打开。该候选未通过业务门。

第四候选 `click-patrol-windowlocal` 严格按只读检查过的 `andelf/axcli` `src/input.rs:142-219` 事件构造配方单独实现：公开 NSEvent factory 创建带 `windowNumber` 的左键按下/释放事件；使用 `CGEventSetLocation` 写全局点，精确 `dlsym(RTLD_DEFAULT, "CGEventSetWindowLocation")` 查找窗口局部位置 setter 并写 `(x-bounds.x, y-bounds.y)`；设置字段 91/92、subtype `3`、button `0`，目标非前台时带 Command flag；最后仅 `CGEventPostToPid`。没有真实激活、合成激活、全局 HID 投递、后备输入路径或自动重试。若精确 SPI 符号不存在，命令以结构化失败返回且不发送事件。

`self-test-windowlocal` 的离线构造结果：系统解析到了 `CGEventSetWindowLocation`；假 windowNumber `424242` 在 down/up 往返后保留；类型为 CG 左键 down/up `1/2`，字段 91/92 为 `424242`，subtype `3`、button `0`、clickState `1`，Command flags 为 `1048576`，CG 全局点为 `(123,456)`；没有窗口查询、前台/光标采样或输入投递。由于测试使用不存在的虚构窗口，`NSEvent.locationInWindow` 实际读回 `(123,526)`，不匹配用虚构 bounds 推算的 `(23,256)`；此字段只作为诊断，不用于离线 pass/fail。它不能证明 SPI 在真实游戏窗口上的局部坐标或游戏响应。当时仍等待真实单击与页面截图；随后第四候选通过了两轮业务验证。

第四候选第一次真实点击已通过业务门。结构化证据 [windowlocal-live.json](../../evidence/background-input/windowlocal-live.json) 记录目标 WeChat PID `80645`、window ID `139122`、bounds `(1,33,508,949)`，窗口 `onscreen=false` 且 AX 确认未最小化。Chrome PID `46174` 在 before、mouse-down hold、after 三次采样中都保持前台，光标均为 `(338.16015625,391.1328125)`。按下和释放都通过 `CGEventPostToPid(80645)`，window fields 91/92 和 NSEvent windowNumber 均为 `139122`，subtype `3`、button `0`、Command flag `1048576`；global 点 `(83,771)`，计算出的 local 点 `(82,738)`。协调者紧随其后的 CUA 截图确认 Patrol 面板已打开，本轮没有领取奖励。这才是游戏确实处理点击的证据；`NSEvent.locationInWindow` 读回 `(83,211)` 与 global/local 点字段不同，保留为诊断，不替代实际业务截图。

为排除此前 synthetic-activation 候选对 WeChat 内部 active 状态的残留影响，协调者完成了第二轮独立检查：先用 `nativewinner` 关闭 Patrol，再真实激活 WeChat 游戏并切到 Calculator PID `24157` 使游戏自然失活；没有发送任何 synthetic activation。第二次 `click-patrol-windowlocal` 再次打开 Patrol；[独立复验记录](../../evidence/background-input/windowlocal-independent.json) 显示 Calculator 前台和光标三次采样稳定，目标游戏 window `139122` 此时 `onscreen=true`。两次真实页面响应、两种窗口空间状态与稳定观测满足 click PoC 门，获准开始全局接入。对应的面板关闭采样保存在 `windowlocal-close.json` 和 `windowlocal-independent-close.json`。

## Drag/scroll 构造差分与后续候选（2026-10-19）

完全离线的 `event-diff-self-test` 使用虚构 PID/windowNumber `424242`，对相同 global 路径构造 NSEvent 和 `CGEventCreateMouseEvent(HIDSystemState)` 的 moved/down/drag/up 事件，逐事件输出字段 0–130 全值、非零项、差异项、类型、global/local 坐标、读回 windowNumber、`CGEventGetTimestamp`、NSEvent timestamp 与 NonCoalesced flag。它不枚举窗口、不访问 AX/NSWorkspace、不采样屏幕、不投递事件。结果见 [event-diff-self-test.json](../../evidence/background-input/event-diff-self-test.json)。两种构造的 event type、global 坐标、field55 类型镜像和 field108 按键位图一致；NSEvent 独有的目标路由差异是 field40/51/91/92。field7 subtype 为 NSEvent=3、raw HID=0；NSEvent 的 CG 时间戳非零，除以 (10^9) 后与 NSEvent timestamp 一致；raw HID 的 field58、`CGEventGetTimestamp` 和 NSEvent 回读 timestamp 都为 0。两类事件的 NonCoalesced 标记均未设置。mouseMoved 的 pressure 也有差异。raw 候选据此只补 field40/51/91/92，保留 raw 默认 subtype0、field55/108、source state、时间戳和 click state。

协调者已运行多次显式 drag 对照：`drag-delta-probe`、`drag-source-probe`、`drag-raw-probe` 和生产 NSEvent drag 都没有造成列表位移；raw 与生产事件在 WeChat 前台的 forward 对照同样没有位移。`drag-raw-probe` 仍只复制差分确认缺失的目标 PID/窗口路由字段，保留 raw subtype0/type/button/source 字段；证据包括 [drag-raw-probe.json](../../evidence/background-input/drag-raw-probe.json)、[active raw 对照](../../evidence/background-input/drag-raw-forward-active-probe.json) 和 [active NSEvent 对照](../../evidence/background-input/drag-nsevent-forward-active.json)。这些观察只表示这些具体配方没有可见业务响应。

离线差分也显示 scroll wheel 由 raw CGEvent 构造时缺 field51，而 `ScrollVariant` 原有路线只设置 91/92。显式 `scroll-window-probe` 在 HID source scroll 路由上增加 windowNumber field51，保留 target PID、91/92、mouseMoved priming、全局与 SPI local 坐标；仍仅 PostToPid，不进入生产动作。协调者在 forward 方向试过后仍未观察到列表位移，证据见 [scroll-window-forward-probe.json](../../evidence/background-input/scroll-window-forward-probe.json)。

### PSN 定向 drag 候选

公开进程 API 的离线往返检查 `psn-self-test` 用当前进程 `getpid()` 取得 `ProcessSerialNumber`，再用 `GetProcessPID` 读回同一 PID；结果 `passed=true`、两个 OSStatus 都为 `0`，且未枚举窗口、采样桌面或投递事件。证据见 [psn-self-test.json](../../evidence/background-input/psn-self-test.json)。API 已在 macOS 10.9 起标记 deprecated，所以此方式仅用于独立验证。

`drag-psn-probe` 是独立候选，先严格验证已绑定窗口，再通过 `GetProcessForPID` 和 `GetProcessPID` 核实 PSN 映射回同一目标 PID；事件由 `CGEventSourceCreate(kCGEventSourceStatePrivate)` 提供 private source，再构造 raw move/down/drag/up，使用已有的目标 PID、windowNumber、91/92 与窗口局部坐标，全部通过 `CGEventPostToPSN` 发送。PSN 不匹配、source 创建或事件构造失败时在投递前退出；无 PostToPid/global HID/真实激活回退。协调者的 forward live 记录见 [drag-psn-forward-probe.json](../../evidence/background-input/drag-psn-forward-probe.json)：事件路由成功调用且三阶段 Calculator/光标稳定，CUA 复核列表仍在顶部，没有观察到位移；该候选没有通过业务验证。

为观察事件最终是否路由到 WeChat，新增只读命令 `python3 scripts/zombie_background_input.py observe-target-input pid window_id bounds_x bounds_y bounds_width bounds_height`。它先调用严格 `ValidateTarget`，再仅对目标 PID 创建 `CGEventTapCreateForPid`，选项 `kCGEventTapOptionListenOnly`，mask 限定 mouseMoved、left down/dragged/up 与 scroll wheel；不捕获键盘、不调用权限 prompt、不创建全局 tap。CFRunLoop 最多运行 8 秒，最多记录 128 项；记录包含 type、global location、NSEvent window/local 与字段 0–130、CG/NSEvent timestamp。callback 原样返回输入事件。target/tap 失败时结构化退出，不改输入路径。命令需和另一个终端里的单次候选或已知控制动作并行运行；目前只有编译和静态测试通过，尚无 observer live 记录。

## PoC 通过后启动的全局接入与当前实现状态

click 通过后已进入全局接入阶段。共享 core/native helper 与 CLI 路由已实现；桌面 worker、UI 和资源打包由并行工作接入，最终 build/install 验收待主协调者在解锁后完成。click 的可见业务结果已验证；drag、scroll 仍需各自做一次真实页面验证。

- **统一目标窗口与输入 session**：将 PoC 的 WeChat/WeApp 进程枚举、AXWindows/focused/main fallback、最小化检查、CGWindowID 唯一映射收敛进一个生产 helper。session 绑定 PID、bundle、window ID、geometry 和校准状态；把 `input_preflight`、`prepare_command_bounds`、`get_bounds`、`ensure_unchanged_game_window` 及 `desktop_worker._preflight_live` 的窗口来源改为该身份检查。去除启动 focus/AXRaise/frontmost 设置；`daily.py`、`patrol.py` 也不再单独读取 `front_window_snapshot`。不通过 focus 或调窗来补救 Space/几何问题。
- **统一 click/drag/scroll 原语**：把已验证的 NSEvent + PID + window-local 配方收敛到单一可复用 Objective-C helper，支持点击、拖动与滚动。每种动作显式投递到已绑定 PID/window，复用同一 bounds 坐标换算、观测和 fail-closed 规则。删除旧 `CGEventPost(kCGHIDEventTap)`、Quartz/cliclick/System Events 等全局 HID 分支；失败时停止，不重试到另一输入路由。PoC 中合成激活和失败变体只留设计记录，不复制进生产。
- **旧 backend 值兼容**：继续接受已保存的 `auto`、`cgclick`、`quartz`、`cliclick`、`system-events` 字符串，在运行时将它们规范化为唯一的 window-PID 后端；这些旧值不得再选择或回退到旧实现。桌面 UI 增加清晰的 canonical 选项，并为旧配置保留加载/展示路径，确保 daily/single-command 共享同一个实际 backend 参数。
- **CLI、worker 和打包一致性**：CLI startup 不再 focus；worker live preflight 使用相同 target/session；点击、拖动、滚动所有调用链都拿到 target。将 native helper 的 `.m` 源码和构建产物贯通 `build-helper.py`、`build-worker.sh`、PyInstaller frozen resources、Tauri `resources`/sidecar env、签名和已安装 `.app` 验证；不让冻结 App 静默构建或退回旧 C helper。
- **按阶段验收**：先用模拟/静态测试证明任何命令路径都不含全局 HID post/真实激活、窗口歧义 fail-closed、旧 backend 值只映射到唯一后端、单次投递没有自动重试；再做 helper/worker/catalog/UI/build/install 检查。对另一个应用保持前台分别验证一次 click、drag、scroll，记录业务页面响应、前台 PID 和光标；最后对安装 `.app` 走一条 live worker 命令。只有这些层次都确认后，才替换现有默认路由。

## 全局接入边界与当前状态

本节记录全局迁移的完整边界，当前 core 已替换其中的前台窗口查找、focus、click/drag/scroll 旧路由和每日任务恢复路径；桌面 worker、UI、sidecar 与 bundle 接入代码已到位，worker/build/install 检查待主协调者完成。必须保持 PID/window 身份和 session 校验贯穿所有输入，不能只替换 click primitive；失败时不得回退到全局 HID。

## 证据限制

本机 macOS SDK 头文件确认 `CGEventPostToPid` API 存在，并公开了两个 mouse window 字段；公开 CoreGraphics 字段枚举没有 windowNumber/目标窗口 51/52 常量。头文件说明真实设备输入会先由 WindowServer 标注再路由；`CGEventPostToPid` 声明没有承诺执行该 hit-test。SDK 声明不保证 WeChat 对 91/92 的解释，也不保证游戏在非前台时处理鼠标事件。AppKit 构造器是另一条公开事件构造路径，但跨进程投递的业务效果仍须真实界面验证。

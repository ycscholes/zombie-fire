# 后台输入验证计划

> **历史记录：** 自 2026-10-28 起，执行顺序、失败分支及迁移门槛以[新版分阶段实施方案](2026-10-28-background-input-validation.md)为准。下文保留实验历史；“接入已完成”或旧构建通过不代表当前候选已通过实机、并发或发布验收。

## 当前状态（2026-10-20）

- click PoC 两轮可见响应通过，但 drag/scroll 尚未通过；生产 drag、scroll、delta/source/raw drag、scroll-window、PSN、HID-mirror、Annotated Session 与 active raw/NSEvent drag 对照均未造成列表位移，CUA drag/scroll 对照也未让列表移动。独立 `kCGSessionEventTap` 候选真实发送一个 `mouseMoved` 后，30ms 内光标发生大幅变化，探针在 down 前停止；该候选未通过安全门，不进入生产。另一次 `ax_sources` 汇合到同一 focused/main/AXWindows 候选的后台拖动仍未滚动列表；调用 focus helper 后前台采样依旧是 Douyin，所以没有真正的 WeChat 前台 drag 对照。用户选择保留当前安装版并继续研究；worktree 的全局接入代码和 release build 仍未安装/替换当前 `.app`。
- 主协调者已完成完整 `npm run build:app`：干净 release 包只含新输入 helper，稳定本地签名与 strict 验证通过；app、worker、helper 的 designated requirement 与已安装旧版一致。release 内 worker 从临时目录运行冻结自检通过。证据见 [Python 测试](../../evidence/background-input/python-tests.log)、[签名对比](../../evidence/background-input/signature-check.log)、[release 自检](../../evidence/background-input/release-selftest.log)。尚未替换 `/Applications` 中旧版。
- click PoC 门已通过：窗口局部配方在 Chrome/off-Space 与 Calculator/on-Space 两种独立状态下都实际打开 Patrol，证据见 [第一次点击](../../evidence/background-input/windowlocal-live.json)、[第二次独立复验](../../evidence/background-input/windowlocal-independent.json) 和两份关闭采样。
- 全局 core/native helper、CLI 和 worker/UI 接入代码已完成；全量离线 Python 测试 205/205 通过，native helper clang 编译通过。该结果只证明离线检查通过，不证明 drag/scroll 或安装版 live 行为。
- live drag/scroll 和安装版 `.app` 验收未完成；主协调者负责剩余 live 验证。不能把离线测试或点击 PoC 扩大解释为 drag/scroll 已验收。
- （2026-10-20 新 live 证据）target-only `--focus-only` record 返回 status 0，NSWorkspace/system-wide AX 的用户前台 app/window/element identity 前后不变，游戏 `AXFocusedWindow` 仍为目标，但游戏 focused UI element 返回 `-25212`。随后同一 screen-space SkyLight drag 完成 15 次 post，目标只读 tap 捕获 15 条，Codex 前台和左右键状态保持不变，光标前后仅约 `0.23px` 差异；CUA 仍见列表在顶部。focus record 已调用且全局焦点保护通过，但它没有使拖动产生可见业务响应。证据见 [focus-only](../../evidence/background-input/2026-10-20-focus-only-live.json)、[prepared drag](../../evidence/background-input/2026-10-20-focus-prepared-drag.json)、[target tap](../../evidence/background-input/2026-10-20-observe-focus-prepared-drag.json)。
- 最新 SkyLight `SLEventPostToPid` full-mirror 拖动已完整投递并被目标 tap 捕获，但前台 Codex、光标和左键状态稳定时游戏列表仍未移动；transport 本身不足以解释拖动失败。来源核对后新增独立 `--screen-location` 候选：trycua 把 `CGEventSetWindowLocation` 参数用作 screen-space 点，本地既有候选传 local-space。screen-space 首两次运行都在 holding 期间观察到小幅光标变化并于 drag 前安全停止。随后受控完整运行完成 15 次投递，18 次采样中 Codex PID `55417`、光标 `(750.996,-156.867)` 和左右键状态稳定，协调者 CUA 仍见列表在顶部；本轮没有 target tap，因此只确认完整调用和未见业务响应，无法确认目标收件。该坐标候选未通过业务门，不进入生产或全局迁移。
- 固定版本 trycua 的 `prepare_background_pixel_click` 提供 target-only app focus record：只向目标 WeChat PSN 发送 248 字节 Carbon record，不向当前前台 app 发 defocus，也不调用 `SLPSSetFrontProcessWithOptions`。此私有 SPI 候选已单独实测，post status 0 且用户系统焦点身份前后不变；但目标 focused UI element 为 `-25212`，紧随其后的完整 screen-space drag 虽被目标 tap 捕获，游戏列表仍未移动。它没有解释 drag 失败。
- 独立 `scripts/zombie_key_focus_probe.m --inspect-focus` 记录 NSWorkspace 前台 PID、system-wide AX focused application、全局 focused element 的 PID/role/window，以及目标 app 的 AX focused window/element/window ID；不读取 AX 内容。只读 focus snapshot 支持在 focus-only mode 前后比较身份，但游戏 focused UI element 不可读。相关 live 与 drag JSON 见[证据目录](../../evidence/background-input/README.md)。
- 状态更正（2026-10-20）：上方“focus-only 尚未运行/锁屏等待”是较早检查点，之后已由协调者实测。post 调用与全局焦点身份保护通过，但 `AXFocusedUIElement=-25212` 仍不能证明目标成为 key window；紧随其后的 drag 完成投递并被目标 tap 捕获，CUA 列表仍在顶部。当前结果是 focus-only 对 drag 无可见帮助，不能描述成待解锁。
- 下列第 1–9 项记录 PoC 阶段的历史步骤，第 10–15 项记录通过后的接入方案；第 16–25 项按当前验证结果与待验边界更新。

1. （历史）新增独立 `inspect` 与 `click-patrol` PoC；初始阶段只新增 PoC，未触碰现有输入链路。
2. （历史）运行唯一窗口、错误窗口拒绝和无全局事件路由测试，并用 `inspect` 记录只读基线。
3. （历史）协调者将非游戏应用置于前台运行单击 PoC，保存采样及游戏界面验证。
4. （首轮历史结论）三次采样保持 Chrome PID `46174` 前台和光标 `(756,918.5)`，但游戏仍停在首页，巡逻面板没有打开；之后的窗口局部候选另行通过两轮验证。
5. 初次前台 CLI 对照因锁屏未获截图确认；解锁后协调者重新用 CLI 点击 `(83,771)`，巡逻面板打开，再用 CUA 点击 `(844,474)` 关闭，前台业务坐标基准已确认。
6. 新增 `self-test-nsevent` 离线模式并在锁屏期间运行：合成窗口号 `424242`、坐标 `(123,456)` 往返成功；CG/NSEvent 按下/释放类型为 `1/2`，clickState 均为 `1`，输出 `passed: true`、`posted: false`。聚焦测试 10/10、Python 编译与 clang 编译通过。此结果只确认本机事件构造字段，不代表窗口路由或游戏响应。
7. 增加 off-Space AX 窗口诊断后确认：Chrome 前台时 `AXWindows=[]`，但 focused/main fallback 唯一找到未最小化的游戏窗口 `139122`，其 CG `onscreen=false`。保持 identity/minimized 严格匹配，不激活或移动 Space。
8. 第三候选 `click-patrol-synthetic-activation` 已真实投递并采样，前台 Calculator PID `24157` 和光标稳定，但游戏截图仍停在首页；候选失败，不推广。
9. 第四候选 `click-patrol-windowlocal` 已用精确符号 `dlsym` + 已核对的 `CGEventSetWindowLocation` 路由实现，若符号缺失即拒绝且不回退。离线自测解析到符号并保留 windowNumber、全局坐标、91/92、subtype/button/clickState/Command flag；虚构 windowNumber 的 `locationInWindow` 读数与预期不符，仅保留为诊断字段，不用于通过判定。聚焦测试 24/24、完整脚本测试 144/144、clang 编译及离线自测通过。
10. 第四候选首次真实点击已成功：[windowlocal-live.json](../../evidence/background-input/windowlocal-live.json) 记录 WeChat PID `80645`/window `139122`、Chrome PID `46174` 前台和光标三阶段稳定、PID down/up 路由及 window-local 字段；协调者的紧随 CUA 截图确认 Patrol 面板打开，本轮没有领奖。
11. 第二轮独立复验通过：协调者用 `nativewinner` 关闭面板、真实激活 WeChat、再切到 Calculator PID `24157` 使游戏自然失活；不发送 synthetic activation 后，`click-patrol-windowlocal` 再次打开 Patrol。[独立复验记录](../../evidence/background-input/windowlocal-independent.json) 显示 Calculator 前台/光标三阶段稳定，目标窗口 `139122` onscreen。click PoC 门通过，获准开始全局接入。
12. （已实现）将 PoC 目标发现/session 收敛为统一生产身份（PID、bundle、windowID、geometry、minimized 状态），替换 `input_preflight`、`prepare_command_bounds`、`get_bounds`、`ensure_unchanged_game_window` 与 worker preflight，移除 CLI startup focus 及每日任务对 `front_window_snapshot` 的依赖。
13. （代码已实现，live 待验）统一 native helper 提供 click、drag、scroll 三种 PID/window-local 操作；旧全局 HID/Quartz/cliclick/System Events 路径已退役且没有 fallback/retry。drag、scroll 仍需真实页面响应验证。
14. （代码已实现）旧 backend 字符串 `auto`、`cgclick`、`quartz`、`cliclick`、`system-events` 全部规范到唯一 background 后端；桌面 UI 保留兼容加载并展示 canonical 后端，共享 daily/single-command 的运行参数。
15. （接入代码已完成，build/install 待验）helper 已纳入 worker 资源和 frozen sidecar 协议；仍需主协调者完成最终 desktop build、安装 `.app` 检查与 live worker 验证，且运行时不得退回旧 helper。
16. （离线检查通过，live/build 待验）当前全量离线 Python 测试 205/205 通过；全局静态防回归、legacy backend、target/session/preflight、worker/UI/sidecar 测试和构建检查已进行。此结果不代表 drag/scroll 的可见效果；安装 `.app` 与 live worker 检查仍须另行验收。
17. click PoC 通过后，全局 background 路由已在 worktree 启用；在 drag、scroll、最终 build/install 与 worker live 验收前，不报告完整 App 验收。若任一动作失败，停用该操作的业务执行并保留证据，不回退到全局 HID。
18. （drag/scroll 诊断记录）离线 `event-diff-self-test` 同时记录 raw HID 与 NSEvent 字段差异、CG/NSEvent timestamp 和 NonCoalesced flag，证据为 [event-diff-self-test.json](../../evidence/background-input/event-diff-self-test.json)：raw HID field58/两种 timestamp 读数为0，NSEvent 时间戳非零且两套读数一致，两类事件均未设置 NonCoalesced。生产、delta/source/raw、PSN、HID-mirror、Annotated Session 与 active 对照拖动均未造成列表位移；scroll-window forward 也未造成位移。PSN 的映射离线自测见 [psn-self-test.json](../../evidence/background-input/psn-self-test.json)，live 路由与前台/光标证据见 [drag-psn-forward-probe.json](../../evidence/background-input/drag-psn-forward-probe.json)。只读 `observe-target-input` 以 `CGEventTapCreateForPid` + ListenOnly 仅观察目标 PID 上五类鼠标事件，最多8秒/128条，字段日志、严格身份校验及失败闭合边界已有针对性测试。
19. （当前新增证据）[Annotated Session 拖动记录](../../evidence/background-input/drag-annotated-probe.json) 有 15 次投递；16 次采样中 Calculator 前台、物理光标及 HID/combined 左键状态保持稳定，协调者确认游戏列表仍在顶部。对应的[目标进程 tap](../../evidence/background-input/target-observe-annotated.json) 虽创建成功并监听 8 秒，但 `events` 为空，所以不能断言这轮事件进入了 WeChat 进程。协调者另报告 CUA drag 与 scroll 对照也没有让列表移动；该对照未测物理光标或按键状态。旧 HID 对同一列表曾滚动成功。剩余证据只支持少数方向：目标进程是否实际处理这轮投递仍未确定；或者游戏手势需要 WindowServer 维护的指针/按键捕获状态，PID/Annotated 路由没有复现。
20. （单次真实候选已淘汰）独立 [session probe](../../../scripts/zombie_session_probe.m) 保留 strict target/owner 与物理按键初态 gate。协调者在 Calculator 前台运行后，唯一 `mouseMoved` post 令物理光标从 `(1193.980, -552.637)` 变为 `(431.539, 832.078)`；前台 PID 仍为 Codex。探针立即在 down 前停止，`button_down_posted=false`，无 up 需要补发；对应的 [session 记录](../../evidence/background-input/drag-session-probe.json) 和 [目标进程只读 tap](../../evidence/background-input/target-observe-session.json) 已保存，后者 8 秒内无事件。该候选违反光标稳定安全门且没有业务结果，不进入生产 helper、CLI 或打包；不再重复 session/global 输入试验。
21. （焦点候选未解释 drag 失败）早先 [WeChat 前台 HID-mirror 记录](../../evidence/background-input/drag-hid-mirror-open-foreground.json) 只证明 frontmost PID 为 WeChat，目标 `ax_sources` 只有 `ax_windows`。后续 [focused-window 对照](../../evidence/background-input/drag-hid-mirror-focused-window.json) 的候选来源同时为 `ax_windows`、`focused_window`、`main_window`，指向同一 window `139332`，但 frontmost 是 Douyin 且 CUA 仍见列表在顶部；这说明 app 的 AX focused/main 候选一致仍不足以让后台 drag 起效，不能等同于系统级 key window。调用既有 focus helper 后的 [raised-game 记录](../../evidence/background-input/drag-hid-mirror-raised-game.json) 三次样本仍为 Douyin，也不是 WeChat 真正前台对照。没有采集 NSWindow key 状态；此前前台 PID `80645` 的拖动测试仍缺实际焦点身份记录。
22. （只读架构资料评估）Apple 将 Spaces 描述为组织窗口的额外桌面，未说明其为独立登录 session/输入隔离；Fast User Switching 可让多个账户同时登录，但资料未承诺非当前用户图形会话的鼠标输入隔离。Virtualization 的 guest OS 与 `VZVirtualMachineView` 转发的键鼠设备提供最明确的架构边界，但官方资料仍未证明无需宿主 view 交互即可给后台 guest 输入，且微信/游戏兼容性未知。独立 WindowServer 缺少受支持的用户级隔离说明。链接与边界见 [证据 README](../../evidence/background-input/README.md)；此资料评估不授权安装或系统设置变更。
23. （SkyLight route 与坐标 setter 证据）完整 `SLEventPostToPid` raw HID mirror 已被目标 tap 捕获，前台、光标与左键采样稳定，但游戏列表仍在顶部。[第二轮](../../evidence/background-input/2026-10-20-skylight-drag-second.json) 完整 15 post 后无可见位移。trycua 固定版本将 `CGEventSetWindowLocation` 参数定义为 screen-space；独立 `--screen-location` 受控运行完成 15 post，18 次采样中 Codex、光标与左键状态稳定，但 CUA 列表仍在顶部，且未运行 target tap。该候选没有可见业务响应，不通过动作业务门，也不触发全局迁移。早先两次在 holding 期间因光标差异于 drag 前安全停止的记录保留作背景。[受控记录](../../evidence/background-input/2026-10-20-skylight-screen-controlled.json)。
24. （focus-only 候选已实测；拖动仍失败）target-only 248-byte focus record 已在用户全局焦点快照完整、HID/combined 左键未按下时只发一次；status 0、post 调用为真，前后用户焦点身份不变，但目标 focused UI element 为 `-25212`。紧随其后的相同 screen-space SkyLight drag 完成 15 post、目标 tap 观察到 15 个事件，列表仍在顶部。因此 focus record 本身不足以解释 drag 失败。
25. （完整参考序列已独立实现，游戏实测待验）`zombie_cua_recipe_probe.m` 复现固定 trycua 的 phase/subtype、primer 和 SkyLight 原始字段写入序列。协调者复核的离线自测证实 field 58 与 CGEvent timestamp 在本机为同一值，纠正此前“独立时间戳”的假设；live 整组共享第一条投递前的当前 uptime 纳秒值。primer 动态选择并核验在全部活动显示器之外，避免负坐标副屏上的 `(-1,-1)`。5 项聚焦测试和离线 17 事件/13 释放事件计划通过、零投递；正式 helper/CLI/worker/打包未接入。等待其他应用前台下的单次受控游戏实测；详情见[证据 README](../../evidence/background-input/README.md)。

## 本 worktree 基线

此 worktree 是从原 checkout 的未提交快照复制而来。实现前记录的 `git diff HEAD --binary | shasum -a 256` 为 `26a095537658eb54ea3664b439c43bd20bb63df61ea4bcf168008ae316541aa0`。保留该快照中的原有改动；本阶段新增和修改的 scope 为后台输入 PoC、共享 core/native helper、相关任务与 CLI、测试、证据及本计划/设计文档，并保留桌面接入 agent 独立负责的文件边界。
# 2026-10-20 完整候选最终实测补记

当前微信窗口的完整 trycua 参考拖动候选已完成一次有效对照：17 次单路线 PID 投递、目标 tap 捕获 16 个事件，Codex 前台与光标全程保持，物理/combined 左键未按下，但截图确认历练列表没有滚动。完整证据见 `docs/evidence/background-input/2026-10-20-cua-full-*-bounded.json`。修改后的独立探针聚焦测试 6/6、离线自测通过；没有接入生产或更新安装版。后台点击已证明有效，完整后台拖动/滚动仍未通过，因此整体目标未完成，全局迁移继续禁止。后续研究须提出新的可验证机制，不能继续把事件送达或光标稳定当作游戏成功。

## 2026-10-21 非注入研究与内部 runtime 对照

用户确定保持当前微信签名和会话，只继续非注入研究。AX 命中、父子进程路径、WindowServer owner/bounds 和 AXWindow 宿主回指联合确认当前游戏内嵌运行时 `13398/141259`，外层为 `80645/141260`。普通与导航 AX 子树均为空，内部 AXScrollArea 无可调用动作。独立 runtime 拖动候选随后完成一次 17 事件投递；35 次采样中 Codex 前台、光标和物理按键状态均稳定，但实际游戏列表仍在顶部。16 项聚焦测试通过，实测记录与边界见[研究记录](../../evidence/background-input/2026-10-20-new-control-research.md)。候选不接入正式 helper/CLI/worker，不更新安装版；完整后台方案仍未完成。

用户回复可测后按当前新窗口重绑定为宿主 `80645/144319`、runtime `10019/144318`。离开当前桌面时的 AX hit 安全门曾在 0 post 停止，只读 runtime 引用补查也未找到可用替代。随后在 WorkBuddy 前台、游戏可见时完成一次原生 `NSEvent/CGEventPostToPid` 对照：15 事件投递完成、30 次保护采样通过，但 CUA 列表仍未滚动。[原始记录](../../evidence/background-input/2026-10-21-runtime-native-onscreen-live.json)。该原生候选业务失败，同屏配合请求已无需继续等待；不追加无机制依据的字段变体，不迁移生产，不改签名、会话或 AX 模式。

## 用户提供 Codex 核心序列后的新有界候选

对照真实 Sky 捕获，现有 15/17 事件序列均遗漏起点零位移 dragged，且 dragged clickState=1，与真实核心 `down/start-drag/mid-drag/end-drag/up` 的 `1/0/0/0/1` 不同。此前“候选耗尽”的结论需修正。新候选只复现已有真实记录支持的事件形状，不假定其必然解决微信兼容问题。

1. 由 gpt-6-luna xhigh 在独立 recipe probe 增加 `runtime-sky-observed`，共享严格 runtime 绑定、采样和释放循环；不改正式 helper/CLI/worker。
2. 计划保留真实记录的 3 个前置事件和 5 个核心事件。primer 点动态核验在所有显示器外；核心起点 dragged 保留，clickState/pressure/eventNumber 关系、PID/window/owner 路由及坐标输出均离线核对。每次投递前更新时间戳，30ms 间隔和 up 后 300ms 为本次人为控制值，不冒充真实 Sky 的投递间隔。
3. 先完成构造、零距离不折叠、窗口路由、释放点与旧分支不回归的聚焦测试；默认离线零投递。协调者重新编译并审查后，才按当前画面及显式 PID/window 准备一次实测。
4. 有效游戏位移与前台/光标/按键保护缺一不可。失败或身份不明即停止，不重签、不重启、不注入、不切换 AX 模式、不自动回退；未通过则不全局迁移。

该候选已完成：13 项测试通过，8 事件 runtime 实测全部投递、17 次保护采样通过，但发送前后列表均在顶部，业务失败。[证据](../../evidence/background-input/2026-10-21-sky-observed-onscreen-attempt2.json)。当前未测试的缺口不能继续描述为“起点 dragged/clickState 差异”；下一步仅静态核对真实 Sky 焦点处理与既有 focus-only 探针之间是否有可证实的机制差别，不再要求用户为同一候选重复配合。

## 当前新版 Sky 进程通知方向

新版本 `26.1015.1001540` 的有界静态控制流证实，enforceActiveState 可构造 processNotification Returned，再按 PID 发送；它不同于已失败的 SLPS record。deactivateFocusEnforcer 使用 AppKitDefined/ApplicationDeactivated，未证明调用 Removed factory。详见[静态证据](../../evidence/background-input/2026-10-21-sky-focus-static.md)。只读分析不能证明当前微信执行同一路径或窗口恢复。

1. 三类通知离线构造、NSEvent/CGEvent 往返与字段读回已完成：0 警告、5 项测试通过、0 投递。
2. 由 gpt-6-luna xhigh 准备独立显式 runtime-focus-notifications 门，严格复用宿主/runtime 身份；先完整捕获外部前台和全局 AX 引用，预构造 Returned/Deactivated，两者之间仅等待50ms并采样，不发送鼠标。
3. 用户手动激活目标或身份失效时不得发失活通知；cleanup 跳过必须显式报告，不标 passed。任何保护变化停止，不主动恢复全局焦点/光标、不追加路径。先离线验证状态机、拒绝门和 cleanup，再由协调者审查决定是否形成一轮实机保护对照。
4. 只有进一步完整拖动在真实列表产生位移且全局保护成立，才可进入正式迁移。通知构造、投递、焦点门通过均不能替代业务验收。

最终验收还必须覆盖用户同时使用其他应用：短时 PoC 中固定前台/光标只是为了区分探针副作用，不能把“用户全程不能移动鼠标”写成正式后台运行要求。单命令业务成功后，需要验证用户在其他应用移动鼠标、输入或切换窗口时，自动化仍不会替其移动光标或抢走键盘焦点，并按用户手动进入游戏的优先级安全暂停；再完成全局入口同步和打包验证。

## 应用激活通知的具体分支与目标层

10月23日重新静态核对当前同一 hash，确认 enforceActiveState 在应用尚未相信自己激活的分支直接调用构造13/1（ApplicationActivated）的 helper。它与21/Returned分支并非固定串联。[地址证据](../../evidence/background-input/2026-10-23-sky-application-activation-static.md)。因此补充真实13/1构造和独立激活→失活保护对照，不把尚未实际投递的21→13/2探针视作完整激活复现。

由 gpt-6-luna xhigh 对既有保护 runner 最小参数化，新增显式 host-app-activation / runtime-app-activation，均仅13/1→13/2、不含鼠标和21通知。首选宿主层，因为实际 Sky 鼠标捕获与成功 click 的目标均是外层微信；仍完整校验宿主/runtime双身份和外部全局AX。先真实factory往返、共享退出/cleanup/接收层fixture及CLI拒绝测试；root审查后才在当前游戏窗口准备一次宿主保护实测。通过保护后还须完整拖动业务与并发使用验收，才讨论全局迁移。

上述宿主保护对照已完成有效post：[两通知记录](../../evidence/background-input/2026-10-23-host-app-activation-live.json) 目标为当前 `80645/152401`，runtime `10019/152400`，bounds `(7,33,508,949)`；完整global AX与5次前台/光标/按键样本保持，cleanup区间通过。新的Codex `22141` 提供了完整AX基线；不要求继续按旧Codex无值问题切换浏览器。通知对照不含鼠标，不是游戏拖动成功。

当前由同一luna xhigh实现 `host-activated-sky-drag` 独立显式命令。要求实际使用的全部通知、8mouse及安全up在任何post前准备好；共用原mouse loop，明确宿主owner/connection与runtime双绑定。激活后和每个mouse post前后均检查原global AX与前台/光标/按键；持有中止先对应位置up，finally再评估安全失活。通知/鼠标/总post及退出状态分别记录，只有完整10事件且所有保护/cleanup成立才是投递计划成功；真实列表位移仍由即时截图验收。此mode不接生产，也不自动重试或换路。

该候选已完成唯一实测，10post及26保护点通过，但历练列表未移动；正常结果报告异常已离线修复、33项测试通过，未重跑同一输入。详见[实测记录](../../evidence/background-input/2026-10-23-host-activated-sky-drag-result.md)。目标仍未完成。

随后有界静态分析确认激活helper还存在AXActivationPoint条件分支，生成窗口关联13/1及激活点down/up。详见[新分支证据](../../evidence/background-input/2026-10-23-sky-window-activation-static.md)。先由luna xhigh最小扩展既有AX探针，仅对严格验证的host/runtime window读取typed CGPoint、有限值和bounds有效性；root离线审查后才只读检查当前窗口。不存在有效点或点位涉及业务控件时，不猜点、不发送。全局迁移仍由真实单命令位移与用户并发使用验收共同决定。

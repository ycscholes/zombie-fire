# 后台输入 PoC 证据

## 2026-10-29 补记

[全局按键与就绪观测](2026-10-29-held-state-investigation.md)：当前微信Framework已静态确认mouse builder会读全局pressedMouseButtons；左键down有补flag分支，dragged没有。这为点击有效/拖动无效提供具体机制假设，仍需因果对照。一次外部实体按住实验因窗口变化且tap未记录事件而无有效结论，未重复解释成失败或成功。新增监听ready信号通过真实零输入8秒检查及[91项聚焦测试](2026-10-29-focused-91-tests.log)。当前等待用户“就绪按住可测”回复后完成一次有监听就绪保证的对照，不迁移、不安装。

## 当前执行状态（2026-10-28）

[恢复验证记录](2026-10-28-resumed-validation.md)：测试临时构建和实际post时序记录已完成；CUA/通知40项、后台输入50项测试通过。新窗口激活点候选在一次光标变化中止后，静置对照完成10post且全局保护/cleanup通过，但未取得业务成功截图，随后窗口空白并退出小程序runtime；用户报告微信异常并手动重新登录，要求该问题只记录、不阻塞研究。未实施候选退役拦截。

新版Sky1001631已正确绑定游戏窗口。原生后台drag、前台drag、前台scroll及手动有效内侧区域的反向drag均未产生可见列表位移；目标tap确实捕获原生鼠标事件。手动左键向上拖动则明确滚到列表下部。已补tap callback入口单调时间，不能把CGEvent内建timestamp差当实际post间隔。当前转向微信输入处理的只读研究，不迁移全局入口，不改安装版。

以下内容为各阶段历史记录，其中“当前锁屏/尚未实测”等状态以本节为准。

**最新完整候选实测仍未推动列表**：[宿主激活→八鼠标事件→失活](2026-10-23-host-activated-sky-drag-result.md) 共10次post完成，26个保护检查点放行，cleanup验证通过，但即时前后截图列表位置相同。报告生成异常已离线修复，33项回归通过，原始实测失败记录保留；不重复同一输入、不全局迁移。下一步静态核对事件tap与焦点保护回调。

**后续静态核对找到新的条件分支**：[窗口激活点分支](2026-10-23-sky-window-activation-static.md) 可构造窗口关联13/1及AXActivationPoint的down/up，上一轮无窗口通知未覆盖它。已完成属性的只读诊断和独立mode离线集成，尚未证明业务可用。

后续集成状态：独立 `host-window-activated-sky-drag` 已通过38项离线回归；[核心局部坐标依据](2026-10-23-sky-core-window-coordinates-static.md)已核对，新mode不翻转Y。当前Mac锁屏，尚未执行该mode；等待手动解锁后重新验证当前窗口和页面。正式程序和安装版保持不变。

此前的[宿主13/1→13/2通知保护对照](2026-10-23-host-app-activation-live.json) 按 `80645/152401`、runtime `10019/152400` 完成两次post；5次样本中Codex `22141` 前台、光标/双左键/完整global AX引用均保持，cleanup区间验证通过。它不含鼠标。详见[静态与通知证据](2026-10-23-sky-application-activation-static.md)。

10月23日新增明确差异：Sky 的条件分支直接调用 AppKit ApplicationActivated（13/1），与 Returned（21/-32768）分支不同。[调用点、目标层与候选边界](2026-10-23-sky-application-activation-static.md)。独立 `host-app-activation` / `runtime-app-activation` 仅测试13/1→13/2，30项离线测试通过；宿主通知及完整候选的后续有效实测见上文。

早期进程通知研究：[证据与边界](2026-10-21-sky-focus-static.md)。三类通知可离线构造并保留 NSEvent subtype；当时配对通知保护探针通过25项测试，但因窗口匹配失败未发送。该阶段状态已由上文10月23日实测更新。

**最新有效实测：真实 Sky 八事件形状仍未推动列表。** 用户提供方案后二次核对真实捕获，新增起点零位移 dragged、dragged clickState=0 的独立候选；13 项聚焦测试通过。用户配合切回 Codex 后，[八事件原生 runtime 对照](2026-10-21-sky-observed-onscreen-attempt2.json) 向当前 `10019/146549` 投递 8 个事件，17 次采样均为 Codex `59961` 前台、光标 `(564.93359375,748.8515625)` 不变、HID/combined 左键 false。窗口 owner connection 动态核验为 `4395099`。对照[发送前](2026-10-21-sky-observed-before.png)与[发送后](2026-10-21-sky-observed-after.png)截图，历练仍在深渊挑战/深渊同行顶部，未滚动。没有启动战斗或领奖。本次通过输入保护但业务失败，不把投递成功解释成游戏消费或完整后台可用；保留安装版，未迁移正式任务。

最新边界与结果（2026-10-21）：用户要求保持当前微信签名和会话，仅继续非注入研究；不重签、不重启、不再 attach。只读 AX 命中与 WindowServer owner 查询发现，当前游戏画面内部属于 WeChatAppEx PID `13398` / window `141259`，外层微信为 PID `80645` / window `141260`。内部角色 `AXScrollArea` 未暴露动作或子节点。核对坐标和宿主回指后，[直接 runtime 拖动](2026-10-21-runtime-direct-drag-live.json) 完成 17 次投递、35 次前台/光标/物理按键保护采样均通过，但实际截图仍在列表顶部，业务失败。保留已安装版本，完整后台拖动和全局迁移仍未验收。详见[最新研究记录](2026-10-20-new-control-research.md)。

后续只读核查发现 runtime 自己的 AXEnhancedUserInterface=false（宿主为 true）、AXContents=0；未写入模式。独立 AppKit NSEvent/CGEventPostToPid 原生 runtime 对照已编译并通过 18 项聚焦测试，[离线自测](2026-10-21-runtime-native-offline.json) 为 15 计划事件/13 个释放事件、0 投递。候选准备完成时微信仍在前台，故当时未实测；请求用户保留游戏页面并切回 Codex，未主动切换其焦点，也未更新安装版。

用户回复可测后的新窗口为外层 `80645/144319`、runtime `10019/144318`、bounds `(5,33,508,949)`；后台导航已到历练顶部。随后切到 Chrome 的其他桌面，使原生候选的 AX hit 身份校验安全停止（[0 投递记录](2026-10-21-runtime-native-live.json)）。11 项测试通过的只读引用补查也未取得可用跨桌面引用。当时请求一次游戏可见的后台对照，没有放宽绑定安全门或切换用户焦点；后续有效实测结果见下一段。

**原生对照最终实测**：后续自然出现 WorkBuddy 前台、游戏可见的有效条件，协调者复核历练顶部后运行了一次 [AppKit/PID 同屏候选](2026-10-21-runtime-native-onscreen-live.json)。15 次投递至当前 runtime `10019/144318` 全部完成，30 次采样中前台、光标、物理按键状态保持；但 CUA 列表仍未滚动，业务失败。原生对照已完成，不再等待用户为同一候选切换桌面；完整后台方案仍未通过，保留安装版，未全局切换。

这些 JSON 是窗口局部点击 PoC 的原始结构化输出。两轮都在其他应用保持前台、真实光标稳定时向 WeChat PID `80645` / window `139122` 投递单次点击。协调者对每次点击后的 CUA 游戏截图都确认 Patrol 面板打开；没有领取奖励。

- [第一次成功点击](windowlocal-live.json)：Chrome 前台，游戏窗口在其他 Space（`onscreen=false`）。
- [第一次关闭面板采样](windowlocal-close.json)：协调者用 nativewinner 关闭面板后的检查记录。
- [第二次独立成功点击](windowlocal-independent.json)：先真实激活游戏再切到 Calculator，游戏窗口自然失活且在当前 Space（`onscreen=true`）；未发送 synthetic activation。
- [第二次关闭面板采样](windowlocal-independent-close.json)：独立复验后关闭面板的检查记录。

JSON 中 `business_result` 保留 helper 输出时的原文“需由界面截图确认”；上述实际页面响应由协调者紧随每次输入取得的 CUA 截图确认。结构化投递记录单独不能证明游戏业务响应。

## 拖动与滚动诊断

- [Annotated Session 拖动候选](drag-annotated-probe.json) 对 WeChat PID `80645` / window `139332` 记录了 15 次 post（move、down、12 次 drag、up）。16 次采样中 Calculator 始终前台，光标坐标不变，HID 与 combined-session 左键状态均为 `false`；协调者随后用 CUA 截图确认历练列表仍在顶部，未发生可见滚动。
- [对应的目标进程只读 tap](target-observe-annotated.json) 成功创建并监听 8 秒，但记录到 `events: []`。因此本轮不能确认这 15 次 Annotated Session post 是否进入了 WeChat 的目标事件流；post 计数不等于目标应用收到事件。
- 作为独立对照，协调者报告 Codex CUA 在同一游戏列表尝试 `drag([860,1600],[860,600])` 和向下滚动，截图均显示列表仍在顶部。该 CUA 对照没有记录物理光标或按键状态，不能据此推断其输入是否改变了全局状态。
- 此前 PID 定向 drag、raw/HID-mirror、PSN、Annotated Session，以及多轮生产 drag/scroll 均未造成列表位移；旧 HID 的真实拖动曾成功滚动同一列表。现有证据仍无法区分目标事件是否被游戏窗口内部接收、是否建立了游戏所需的拖动捕获状态，或该游戏列表是否只响应 WindowServer 管理的物理指针/按键状态。没有证据支持继续尝试零散事件字段变体。

## Session tap 单次候选：安全门未通过

[独立 session probe 源码](../../../scripts/zombie_session_probe.m) 使用 `CGEventPost(kCGSessionEventTap, ...)`，保留严格 PID/window/owner 检查与 raw HID-mirror 字段；启动前检查 HID 与 combined-session 左键均未按下。真实试验只执行一次初始 `mouseMoved`：在 30ms 后，Codex 仍为前台，但全局光标从 `(1193.980, -552.637)` 跳到 `(431.539, 832.078)`。探针因此在 down 前停止，`button_down_posted=false`，不需要补发 up；[投递记录](drag-session-probe.json) 的目标进程只读 tap 在 8 秒内没有记录到事件（[observer 记录](target-observe-session.json)）。

这次候选未通过“物理光标不变”的安全门，也没有产生游戏拖动或业务效果证据。Session 路由不进入生产 helper、CLI 或打包入口，不重试，也不继续做 session/global 输入实验。

Apple 将 `kCGSessionEventTap` 定义为 HID/remote-control 事件进入 login session 的位置，将 [`kCGAnnotatedSessionEventTap`](https://developer.apple.com/documentation/coregraphics/cgeventtaplocation/cgannotatedsessioneventtap?language=objc) 定义为 session events 已被标注、流向应用的位置；[`CGEventPost`](https://developer.apple.com/documentation/coregraphics/cgevent/post%28tap%3A%29?language=objc) 从指定位置前插入事件并让它经过后续 taps。API 文档没有保证从 session 插入的事件不会改变物理光标或前台；本次观测表明该风险在当前 macOS/运行环境中实际发生。

## 前台 PID 与游戏窗口焦点的证据边界

[前台 HID-mirror 拖动记录](drag-hid-mirror-open-foreground.json) 的三阶段 `frontmost_pid` 都是 WeChat `80645`，但 `target.ax_sources` 只有 `ax_windows`；那份记录没有保存当时 `kAXFocusedWindowAttribute` 或 `kAXMainWindowAttribute` 的实际 window ID。`target-observe-hid-mirror.json` 中 `ax_sources` 含三种来源只表示收集过这些窗口候选，不能回填成该次测试的焦点证据。

后续只读对照 [drag-hid-mirror-focused-window.json](drag-hid-mirror-focused-window.json) 中，唯一游戏窗口的 `ax_sources` 同时包含 `ax_windows`、`focused_window`、`main_window`，说明三种发现来源汇合到同一候选窗口 ID `139332`；但 frontmost 仍是 Douyin PID `1817`，且协调者的 CUA 截图显示列表仍在顶部。它表明目标应用报告的 focused/main AX 候选相同仍不足以使该后台拖动产生可见滚动，也不能证明游戏窗口当时是系统级 key window。随后 [drag-hid-mirror-raised-game.json](drag-hid-mirror-raised-game.json) 虽调用既有 focus helper，但三次采样的前台仍为 Douyin；它不是 WeChat 真正前台的对照，不用于判定前台/Key-window 假设。两份记录均未采集 AX 状态以外的 NSWindow key-window 状态。要辨别系统级 key-window 条件，仍需一轮独立、只读的 key/main/focused 身份记录；不得为测量而 activate/raise。

## SkyLight PID route 拖动与窗口位置参数（2026-10-20）

- [第一次 SkyLight 拖动记录](2026-10-20-skylight-drag.json) 对 WeChat PID `80645` / window `141260` 通过 `SLEventPostToPid` 投递；目标 tap [捕获到 11 个事件](2026-10-20-observe-skylight.json)。探针在第 8 个 drag 样本发现小幅光标变化后停止并发送唯一 up。不能把该变化归因于探针；该轮没有可见列表位移。
- [第二轮完整控制](2026-10-20-skylight-drag-second.json) 完成 15 次调用，目标 tap [捕获全部 15 个事件](2026-10-20-observe-skylight-second.json)。18 个样本中的前台一直是 Codex PID `55417`，光标保持在 `(-72.96875,-178.75390625)`，HID 与 combined-session 左键均为 `false`；协调者的 CUA 复核仍见列表在顶部。SkyLight 与 PID-only/public PID 的差别单独不足以解释拖动失败。
- 读固定版本 [trycua/cua `skylight.rs`](https://github.com/trycua/cua/blob/41648bc84e65d21223db86e01075740e74480f06/libs/cua-driver/rust/crates/platform-macos/src/input/skylight.rs#L656-L664) 和 [`mouse.rs`](https://github.com/trycua/cua/blob/41648bc84e65d21223db86e01075740e74480f06/libs/cua-driver/rust/crates/platform-macos/src/input/mouse.rs#L936-L1010) 后发现一个有来源的差异：上游把 `CGEventSetWindowLocation` 的输入定义为全局 screen point，并称 WindowServer 在路由时推导窗口局部点；其 drag 代码对 move/down/drag/up 都传全局点。本地此前的 raw mirror 候选在创建时传的是 `(globalX-boundsX, globalY-boundsY)`。事件 tap 的 `NSEvent.locationInWindow` 是接收侧桥接值，不能据此证明 setter 参数正确。
- 协调者在 Calculator/Chrome 前台下对 screen-space 选项做了两次试验，记录见 [第一次](2026-10-20-skylight-screen-drag.json)、[第二次](2026-10-20-skylight-screen-drag-second.json) 及对应 target observer。两次都只完成 `mouseMoved`、`down` 和唯一安全 `up`，并在 holding 阶段的光标采样出现约 `0.6px` 与 `1.8px` 变化后停止；前台仍是 Chrome。没有发送 drag 事件，也没有可判定的游戏列表响应。不能把光标变化归因于 helper，也不能把未完成的手势当作此坐标候选的业务失败或通过。该选项仍只存在于独立研究 probe，不进入生产 helper/CLI/worker/打包。
- 随后的受控运行 [screen-space 完整拖动](2026-10-20-skylight-screen-controlled.json) 完成 15 次投递；18 次采样中 Codex PID `55417`、光标 `(750.996,-156.867)` 及 HID/combined 左键状态均稳定。协调者用 CUA 复核列表仍在顶部；本轮没有目标进程 tap，因此只确认了投递调用与物理状态，没有目标接收证据。screen-space 变体未达到可见业务效果门，不推广到 production；点击 PoC 已通过不改变这个 drag 结论，也不构成 drag/scroll 的全局迁移授权。

## trycua 的 key-window 记录：来源边界

固定提交 `41648bc84e65d21223db86e01075740e74480f06` 中，[`prepare_background_pixel_click`](https://github.com/trycua/cua/blob/41648bc84e65d21223db86e01075740e74480f06/libs/cua-driver/rust/crates/platform-macos/src/input/mouse.rs#L517-L527) 调用 `activate_without_raise_with(pid,wid,false)`：实现构造 248-byte `0x0d` focus record，目标 window ID 放在 `0x3c..0x3f`，将 `0x8a` 设为 focus 值 `1`，只发往目标 PSN；`false` 跳过发给当前前台进程的 defocus record，随后等待 50ms。这个流程不是调用 `NSRunningApplication.activate` 或 raise，但该函数返回只表示 SPI 查找与 post 调用成功，没有重新读取 WeChat 的 AX focus、系统级 `AXFocusedApplication`、`NSWorkspace.frontmostApplication` 或窗口 key 状态。来源注释的“无激活/raise”意图不能替代本机 WeChat 的状态实测。

该 focus record 通过私有 `SLPSPostEventRecordTo(const void *psn, const uint8_t *bytes)` 投入目标 Carbon 事件队列；上游声明返回 `OSStatus`，record 长 `0xF8` 字节。构造代码见 [`focus_record`](https://github.com/trycua/cua/blob/41648bc84e65d21223db86e01075740e74480f06/libs/cua-driver/rust/crates/platform-macos/src/input/skylight.rs#L1080-L1088) 与 [`activate_without_raise_with`](https://github.com/trycua/cua/blob/41648bc84e65d21223db86e01075740e74480f06/libs/cua-driver/rust/crates/platform-macos/src/input/skylight.rs#L966-L1007)：`[4]=0xF8`、`[8]=0x0D`、`[0x3C..0x40]=windowID little-endian`、`[0x8A]=1` 表示 focus。公开 API 没有这个 record ABI 的保证；源码依据足以定义一个可辨认的单变量候选，但不把它当成稳定/受支持 API。

[`post_window_key_records`](https://github.com/trycua/cua/blob/41648bc84e65d21223db86e01075740e74480f06/libs/cua-driver/rust/crates/platform-macos/src/input/skylight.rs#L251-L277) 是更重的 app-internal key-window 序列：可选地把当前 app key window 设为 defocus，等待 120ms，再 focus 目标并等待 120ms，然后向目标 PSN 发两个 make-key records。`make_key_window_record` 的布局是 `[4]=0xF8`、`[8]=event_kind(1/2)`、`[0x3A]=0x10`、`[0x3C..0x40]=windowID little-endian`、`[0x20..0x30]=0xFF`，见[固定源码](https://github.com/trycua/cua/blob/41648bc84e65d21223db86e01075740e74480f06/libs/cua-driver/rust/crates/platform-macos/src/input/skylight.rs#L1185-L1192)。它不同于针对像素输入的 `prepare_background_pixel_click`。更重的 [`WindowKeyScope::enter_exact_window_key`](https://github.com/trycua/cua/blob/41648bc84e65d21223db86e01075740e74480f06/libs/cua-driver/rust/crates/platform-macos/src/input/skylight.rs#L292-L324) 会在目标 app 的 AXFocusedWindow/UI element 上做确认，并在 scope 退出时恢复其 app-internal key window；其焦点回退还会通过 AX set 写入，故不适合作为第一个单变量候选。

Apple 的公开 [`AXUIElementCreateSystemWide`](https://developer.apple.com/documentation/applicationservices/1462095-axuielementcreatesystemwide) + [`kAXFocusedApplicationAttribute`](https://developer.apple.com/documentation/applicationservices/kaxfocusedapplicationattribute) 读取路径，可以取到当前接受键盘输入的 application 元素；[`AXUIElementGetPid`](https://developer.apple.com/documentation/applicationservices/1462075-axuielementgetpid) 可取得它的 PID。只读诊断可在发 record 前后同时保存该 PID、`NSWorkspace.frontmostApplication` PID、目标 app 的 `AXFocusedWindow` 与 focused element 所属 window。若任一读取失败，或 system-wide focused app/frontmost app 与基线变化，就必须在 mouse down 前停止；不发 defocus-to-front、不调用 `SLPSSetFrontProcessWithOptions`，也不尝试恢复焦点。官方文档说明系统级属性用于定位当前接受键盘输入的应用，但并不证明上游私有 record 在 WeChat 上保持该属性不变。

本轮已将候选拆成独立 `--focus-only` 阶段：只向已验证目标 PSN 发送一次 focus record，等待 50ms 后重读用户全局焦点与目标 `AXFocusedWindow`。运行前验证游戏窗口 identity/geometry/minimized、SLS owner PID→目标 PID、PSN 往返、NSWorkspace 与 system-wide AX 前台一致、目标 `AXFocusedWindow == target windowID`，并要求 HID/combined 左键未按下；post 前再次采样。该模式不发鼠标事件、不向前台 app 发 defocus、不恢复焦点。

协调者在 2026-10-20 实际运行后，`post_called=true`、`post_status=0`、`passed=true`；用户全局 AX app/window/element 与 NSWorkspace 前台身份前后保持相同，目标 `AXFocusedWindow` 仍匹配 window `141260`。但目标 `AXFocusedUIElement` 仍不可读（`-25212`），所以结果只证明 record post 调用与全局焦点保护条件通过，不证明游戏窗口成为系统 key window。随后沿用相同 screen-space SkyLight drag，完成 15 次投递，目标只读 tap 捕获 15 个事件；Codex 仍为前台，HID/combined 左键为 `false`，光标样本只出现约 `0.23px` 的前后差异，协调者截图确认列表仍在顶部。记录见 [focus-only live](2026-10-20-focus-only-live.json)、[focus-prepared drag](2026-10-20-focus-prepared-drag.json) 与[目标事件观察](2026-10-20-observe-focus-prepared-drag.json)。因此单独 target-only focus record 不足以让这次后台拖动产生可见效果；drag/scroll 不迁移到生产。

固定版本 trycua 的完整 `background_drag_plan` 已作为独立研究候选实现，并完成一次有效游戏实测，但未推动列表。它保留 subtype-3 move/primer、phase-3/subtype-0 实际手势、SkyLight 原始字段 setter、screen-space window location 和单一 PID 投递。

2026-10-20 的最终有界对照绑定当前微信 PID `80645`、window `141260`、bounds `(2,33,508,949)`，截图确认历练列表顶部后执行 `(432,833)→(432,333)`。前置 focus-only 的 post status 为 0、保护检查通过；完整候选投递 17 个事件，目标 listen-only tap 捕获 16 个事件（不把捕获数当成完整消费证明）。全过程采样的前台均为 Codex `55417`，光标精确保持 `(1067.3671875,950.2109375)`，HID/combined 左键均未按下；结束后的全局 AX 焦点仍与 Codex 前台匹配。然而执行后 Computer Use 截图显示列表仍在顶部，因此业务验收失败。见 [完整投递](2026-10-20-cua-full-live-bounded.json)、[目标观察](2026-10-20-cua-full-observer-bounded.json)、[前置焦点](2026-10-20-cua-full-focus-bounded.json)、[结束焦点](2026-10-20-cua-full-after-focus-bounded.json)。没有领奖、启动战斗或迁移生产。

准备过程中另一应用前台会使目标 `onscreen=false`，也出现过窗口身份瞬态不可确认、用户切回微信及锁屏；这些均在鼠标投递前停止。独立候选现允许唯一绑定且未最小化的离屏窗口，并在 target JSON 记录可见性，其余身份、owner、几何、另一应用前台、按钮、光标和显示器保护保留。修改后的 6 项聚焦测试与离线自测通过，离线零投递；最终实际投递时目标恰为 `onscreen=true`，所以这次没有证明离屏手势有效。

此前“field 58 与事件时间戳独立”的假设已被本机离线读数否定：[离线自测](2026-10-20-cua-recipe-offline.json) 显示，原始 SkyLight setter 写入 42424242 后，field 58 与 `CGEventGetTimestamp` 都为 42424242；另一个公开时间戳 setter 对照也得到相同结果。候选因此将整组共享值设为第一条投递前采样的当前 uptime 纳秒值，不把它称为已证实的独立 gesture ID，也不逐事件重写该值。

另一项明确调整是 primer 点：只读枚举全部活动显示器 bounds，动态选择并核验位于所有屏幕和目标窗口之外的坐标，不能照搬可能落在副屏的 `(-1,-1)`。独立探针的 5 项聚焦测试与离线自测通过，离线计划为 17 个事件和 13 个预构造手势释放事件、零投递。正式 helper/CLI/worker/打包没有接入此候选；仍须通过游戏响应和前台/光标/物理按键保护实测。

## 只读系统焦点检查器

### 完整候选失败后的来源复核（2026-10-20）

重新逐项核对固定源码 `mouse.rs` 的 `background_drag_plan`、HID source、raw fields 与本地探针，未发现可解释失败的遗漏；现有差异仍为已记录的安全 primer 点和共享当前 uptime timestamp。另读取上游 [PR #5309](https://github.com/trycua/cua/pull/5309)：其可见效果验证覆盖原生 slider/canvas 和 Chrome pointer-event widget，同时明确某些原生控件与系统拖放会失败，未验证微信。后续 Electron 拒绝背景拖动的修复也说明事件送达不等于控件接受；不能据此推断微信必然具有同一根因。该 PR 还提到 Codex Sky 通过过另一种原生拖放基准，这并没有公开本任务可直接采用的实现。trycua 是第三方参考，不能把它等同于 Codex 内部实现。

本轮来源复核没有产生新的可执行微信输入机制，因此没有追加盲目字段变体或再次操作游戏。当前仍缺一个能在当前微信窗口推动列表、同时保持用户光标与焦点的机制；完整目标继续未完成。

随后再次检查当前进程：微信主进程仍为 `80645`，子进程包括 WeChatAppEx、Renderer 与 WeApp，没有研究探针或 daily worker 正在运行。主进程监听 `127.0.0.1:14013/14016/14019/14022/14023`，对各端口仅请求一次只读 `/json/version` 均为空响应；本轮列出的 WeChatAppEx/Renderer/WeApp 子进程没有 TCP listen 端口。因此当前没有发现可直接复用的标准 CDP 入口，但不能把这些检查推导成微信内部绝不存在控制协议。未启用调试、修改微信配置或向进程注入代码。在当前窗口、保留现有版本的约束下，已验证的原生手势路线失败，现有工具没有新的可调用入口；需要新的目标内控制机制或上游输入能力才能解除阻塞。

独立源码 [zombie_key_focus_probe.m](../../../scripts/zombie_key_focus_probe.m) 提供 `--inspect-focus` 和需显式调用的 `--focus-only`。只读模式观察 `NSWorkspace` 前台 PID、system-wide AX focused application PID、全局 focused element 所属 PID/role/window，以及目标 app 的 AX focused window/element/window ID；它不读取 AX value/text/title，属性不可读时保留逐字段错误并继续输出可得信息。焦点变更模式要求传入本轮确认的游戏 PID、window ID 与 bounds，例如 `/tmp/zombie_key_focus_probe --focus-only <pid> <window_id> <x> <y> <width> <height>`；它只执行上文描述的单次 target-only focus record，不包含 mouse/drag/post-to-PID route。协调者已单次运行实时模式，记录见 [focus-only live](2026-10-20-focus-only-live.json)；本代理没有运行实时输入。

本回合 `clang -fobjc-arc -O2 -Wall -Wextra ...` 编译通过，`--self-test` 通过（确认 focus record 字节布局正确，且没有目标发现、屏幕采样、全局 AX 查询、输入投递或焦点变更），聚焦 Python 测试 6/6 通过。协调者后来运行了 live `--focus-only`，结果与之后 drag 的业务验证分别记录，不把离线 self-test 当成 live 成功。

只读焦点检查和 live 结果都显示：system-wide AX 与 NSWorkspace 指向 Codex PID `55417`/window `135101`；游戏 window `141260` 的 `AXFocusedWindow` 匹配目标，但 focused UI element 不可读（`-25212`）。live focus record 后全局 focus identities 未变；随后的 drag 仍无可见列表响应。

## 隔离架构可行性（资料评估，不是实测）

- **Spaces：** Apple 将 Spaces 描述为整理应用窗口的额外桌面，并说明每个 Space 只显示其中的窗口。[Apple Spaces 指南](https://support.apple.com/guide/mac-help/work-in-multiple-spaces-mh14112/mac) 没有说明它是独立登录 session 或输入隔离边界；据此推断，仅换 Space 不足以证明输入隔离。
- **Fast User Switching：** Apple 支持多个用户同时保持登录并快速切换。[Apple 用户切换指南](https://support.apple.com/en-nz/guide/mac-help/mchlp2439/mac) 与 Core Graphics 的“login session”术语说明了可能的隔离边界，但官方资料没有保证非当前用户的图形会话能在当前控制台持续接收鼠标，或其事件/光标与当前用户隔离；可行性仍未确认。
- **虚拟机：** Apple Virtualization 文档描述独立 guest，并说明 [`VZVirtualMachineView`](https://developer.apple.com/documentation/virtualization/vzvirtualmachineview?changes=_4&language=objc) 在配置键盘与 pointing device 后将键鼠事件转发到 guest。[Apple macOS VM 示例](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon?changes=_4%2C_4) 因 guest OS 是独立环境，这是资料中最清晰的架构边界；但这些资料没有证明 guest 可以在不与宿主 VM view 交互或不影响宿主指针的情况下获得输入，游戏/微信兼容性也未验证。协调者只读检查报告当前主机为 Apple silicon、48 GiB RAM、约 528 GiB 可用磁盘空间，但没有安装 VM 应用或 `tart`/`prlctl`/`qemu` 工具；这是容量盘点，不是 VM 创建、性能或游戏兼容性验证。
- **独立 WindowServer：** 已查资料没有提供受支持的用户级“分离 WindowServer”控制或证明它可提供所需输入隔离；此方向仍未证实，不应尝试操纵 WindowServer。

评估只用于后续决定是否值得另开隔离架构可行性门，不授权安装、改系统设置或更换当前安装版。

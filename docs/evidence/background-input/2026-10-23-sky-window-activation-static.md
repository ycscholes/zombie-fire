# Sky 窗口激活分支与事件 tap 后续核对

只读分析当前本地 SkyComputerUseService；未运行、附加或调用其私有服务。上一轮宿主无窗口13/1加拖动实测失败，不能据此称已复现所有激活路径。

## 具体新差异

`enforceActiveState` 调用的 `0x10074a7bc` 并非只有无窗口的13/1构造。它在 `0x10074a830` 取得 `UIElementAttribute.activationPoint`，`0x10074a86c` 读取窗口属性；有效值分支取得窗口标识和 frame，在 `0x10074aaa0` 调用 `0x100739668`，随后 `0x10074aacc` 将返回的事件数组发往宿主PID。缺失该属性等条件才回到无窗口13/1路径。

`0x100739668` 用窗口号构造 AppKitDefined/subtype1（`0x1007396e8`至`0x100739700`）；非零窗口号分支 flags 为 `0xc0000`，windowNumber 为传入窗口。若 frame/point 等条件允许，还构造激活点的 mouseDown、mouseUp，eventNumber分别1、2，clickCount1、pressure1；鼠标flags清零，subtype3，并设置字段91/92为窗口号。该分支将屏幕点减去 frame.minX/minY 后传入 `setWindowLocation`（`0x1007398d4`、`0x100739a18`）。不要将此局部坐标规则直接推广到其他鼠标构造器。

事件组合顺序的静态依据：初始单元素数组保存13/1，双元素临时数组按down/up保存；`0x100739a4c` 调用 `0x1007766e8`。后者从目标数组原count算出追加位置（`0x100776738`至`0x100776754`），将传入数组追加至末尾。因此该有效分支返回13/1→down→up；仍非实机捕获，条件是否适用于当前微信需要只读属性确认。

这不同于已失败候选：上一轮构造无窗口13/1，未读取或点击 `AXActivationPoint`。当前仅准备最小只读诊断，读取明确验证窗口的该CGPoint及窗口内有效性。没有新发送模式。即使存在有效点，也必须即时视觉确认不会点击挑战、领奖等业务控件，才能评估后续实验。

## 当前微信的只读属性结果

Root重新编译无告警，13项AX探针测试通过。重新发现的窗口已变为宿主 `80645/152660`，bounds `(18,33,508,949)`；不沿用此前152401。其 [AXActivationPoint](2026-10-23-activation-point-host-live.json) 成功返回真实CGPoint `(-1,983)`，有限但不在窗口内。该点与2026-10-20真实Sky捕获的前置down/up点一致，为激活点路径的关联提供了具体线索；不是新业务成功证明。

[runtime只读绑定](2026-10-23-activation-point-runtime-live.json) 为 `917/152659`，路径/父子关系/SLS bounds验证通过；其命中节点的AXWindow回指外层 `80645/152660`，故未按runtime window读取激活点。没有AX写入或输入。

“窗口外”只是一项诊断结果，并不等于Sky会拒绝该分支。后续工厂只做离线字段复现；若要实机使用这个点，必须重新读取并证明位于全部当前显示器外，与业务区域无交集。不能把旧点硬编码或直接套用窗口内点击安全门。当前未实现新的execute模式。

## 离线工厂验收

由luna xhigh实现的真实AppKit工厂已复现窗口分支，[零投递记录](2026-10-23-window-activation-offline.json)。Root独立运行CUA recipe与通知两组测试共35项通过，通知测试内部编译无告警。fixture窗口号48879、frame `(18,33,508,949)`、点 `(-1,983)`；三个事件顺序13/1→down→up。13/1的CG field51为48879、flags786432；鼠标field51/91/92为48879、field52为0、raw3为0/raw7为3、flags0；CG全局坐标仍为`(-1,983)`，窗口坐标setter参数`(-19,950)`。NSEvent往返位置实测为`(-1,-1)`，不能把它当成私有窗口坐标getter的证明。零窗口、缺失/非有限点仅在离线对照构造无窗口通知，不产生mouse。

目前准备独立 `host-window-activated-sky-drag`，先离线集成：move→窗口13/1→激活点down/up→核心五事件→finally13/2，总10post计划。实际Point必须从强绑定host AXWindow读取，并限定在全部活动显示器和游戏窗之外；不允许在live里走无窗口fallback。first move使用明确的激活前保护阶段，后续mouse要求已激活；全部actualevent第一post前准备完成，计数/held/finally清理继续共享。未新增生产入口、未对该候选实机投递。

新mode已完成离线集成，Root独立编译并运行38项CUA/通知测试通过，CUA编译仍仅有4条既有弃用告警；[离线记录](2026-10-23-host-window-activated-sky-drag-offline.json)零投递。坐标依据进一步补全：[核心move/down/drag/up及安全up的AX路径局部坐标证据](2026-10-23-sky-core-window-coordinates-static.md)，新mode采用false、不翻转Y，旧mode保持历史屏幕stamp行为。

准备实测时，最新只读inspect显示前台为 `loginwindow` PID598、windows为空，未执行新的execute命令。已请求用户手动解锁并让当前微信历练与Codex同屏；在收到回复后仍须重新发现window/runtime ID与即时截图，不沿用此前152660/917。

等待期间补查并修复报告末尾覆盖问题：未知ActivationPoint不再显示默认零点，实际live与fixture共享报告helper返回known=false/null。Root重新编译与31项CUA测试通过，离线记录已刷新；仅改变报告准确性，未改变安全门或发送计划。

[有界反汇编片段](2026-10-23-sky-window-activation-disassembly.txt)，包含坐标变换和追加实现的相关区间。

## tap 的证据边界

系统通知回调入口 `0x100759f98` 跳往 `0x100755a18`，读取目标字段40，比较 KeyFocusTaken/Returned/Changed/NewFront 等通知；存在返回nil的丢弃路径。viewBridge回调 `0x100759f64` 跳往 `0x100758ae8`，读取源字段41，特定状态下也丢弃事件。它们维护保护状态，不能仅凭存在tap就断言能修复微信拖动。

`safelyEnforceActiveState` 还为外部前台路径安装临时tap，并调用 disableUpdate/reenableUpdate。临时转发回调 `0x100753580`→`0x10074e624` 在源字段41不是服务自身且目标字段40匹配时，将事件按PID转投先前应用并丢弃原事件。`processInfo` selector已通过只读文件映射解析，不能把这一段误判为应用激活API。完整恢复语义与并发用户输入行为尚未证明；目前不复刻系统事件过滤/转发。

## 原生 Computer Use 定位限制的本轮核验

当前 `cua.getApp('com.tencent.xinWeChat')` 可正常返回只读AX，但对象展示的是微信主窗口，没有游戏窗。继续只读尝试 `getApp({windowId:152660})` 明确返回“macOS getApp requires an app name, path, or bundle ID”。因此没有通过该对象发送拖动，也没有为了原生对照将游戏切到前台。此限制仅针对当前公开CUA定位接口，不构成后台方案普遍不可行的证据。

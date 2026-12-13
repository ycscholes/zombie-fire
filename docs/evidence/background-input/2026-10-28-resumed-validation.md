# 2026-10-28 恢复验证记录

执行依据：[分阶段方案](../../superpowers/plans/2026-10-28-background-input-validation.md)。本轮只使用当前微信会话，不改签名、重启或注入。

## 工具与环境准备

阶段 A 由 gpt-6-luna xhigh 实现测试临时构建和实际 post/guard 时序记录；root 负责审查和实测。当前代码的诊断模式仍要求外部前台/光标稳定，不计作并发验收。

首次只读绑定宿主91416/168938、runtime91448/168937，bounds21,33,508,949，画面为战斗首页。单次后台点击基地成功，三阶段Chrome前台、光标和按键采样稳定，[记录](2026-10-28-base-navigation.json)。随后进入历练的点击在身份验证阶段拒绝，[记录](2026-10-28-hall-navigation-refused.json)，未发送该次点击，不重试旧身份。

用户回复“历练同屏可测”后，重新发现宿主91416/169023、runtime83778/169022、bounds17,33,508,949；[只读关联检查](2026-10-28-runtime-readonly.json)通过。截图确认历练列表顶部。真实AXActivationPoint读数(-1,983)，仍需live内部检查全部活动显示器与布局稳定性。固定端点432,833→432,333在当前列表右侧空白边缘，避开挑战按钮；此结论只适用于本次截图和窗口布局。

## 当前 Sky 版本的静态刷新

本机 SkyComputerUseService 已变为 CFBundleVersion1001631，SHA256 `47ad8bdd901e4e55de649c319e8590eda3308f5f69c11d75486e13bd90bedeb7`；旧1001540的地址不当作新版地址使用。

只读lldb反汇编，不附加、不运行服务：

- `notifyAppActivated` 0x10075d7e8 调用0x100739754；后者仍构造非零window的flags0xc0000/type13/subtype1，以及激活点down/up、fields91/92和局部坐标setter。静态新地址见[激活片段](2026-10-28-sky1001631-activation-disassembly.txt)。
- 激活分支0x10074a8a8读取activationPoint，0x10074ab8c调用上述工厂，0x10074abb8执行SynthesizedEvent.send(to:)。不将这一静态分支视为当前微信一定执行的路径。
- 核心mouseEvent0x10075dbb4仍在bounds存在时取得CGglobal，减去frame最小坐标；0x10075dd78按flip参数决定是否反转Y，0x10075dda8调用setWindowLocation，见[坐标片段](2026-10-28-sky1001631-coordinate-disassembly.txt)。
- 新版AX目标工厂0x10070f364公共组装尾0x10070fbe8仍将target偏移0x80写零；moveMouse0x10075e13c仍使用平移后坐标，0x10075e2ec按flip分支、0x10075e31c调用setter，见[目标和move片段](2026-10-28-sky1001631-target-disassembly.txt)及[符号](2026-10-28-sky1001631-target-symbols.txt)。此轮未重新追踪全部调用方、系统tap或运行中私有对象，不声称完整复现新版。

这些证据未提出新的发送变体，仍先验收既有最新候选。

## 阶段 A 验收与阶段 B 前置状态

实现只修改CUA探针及其测试。测试在TemporaryDirectory编译当前源码，所有调用使用本次产物；结束清理临时目录。新增真实post开始/结束、相邻post开始间隔、上一post结束后的间隔和guard耗时；配置delay单列。通知固定50ms的元数据遗漏经一轮review修复，三个既有usleep保持原样。root独立编译和40项测试通过，任务审查与修复复审均无阻断；4条既有ProcessManager弃用告警。[源码和binary哈希](2026-10-28-source-binary-sha256.txt)、[零投递离线自测](2026-10-28-cua-recipe-offline.json)。

阶段B尚未投递。用户已准备当前历练列表，window169023/runtime169022可关联；但当前Codex6751前台时，全局AX focused application/element均返回无值，严格门不成立。用户回复“外部窗口可测”后即时检查及约27秒只读等待期间仍为Codex前台，未发送新候选。现改为“先回复、后点外部窗口”的协调顺序；不自动激活其他应用，不降低AX门。

上述为准备检查点，后续实测如下。

## 窗口激活点候选的实际结果

TextEdit88430提供完整全局AX基线。首次运行[实际JSON](2026-10-28-host-window-activated-live.json)只发move，cursor从(947.11328125,384.484375)变为(948.02734375,384.0234375)，触发0.5点门；通知/down/drag/up均未发送。这是保护中止，不判业务失败，不把小幅变化归因于探针或用户。

用户明确“静置可测”后做一次控制，[静置记录](2026-10-28-host-window-activated-stationary-live.json)完成move→窗口13/1→ActivationPoint down/up→核心五事件→13/2，共10post（8mouse/2通知），TextEdit/AX/cursor(951.2890625,374.734375)/双左键保护与cleanup通过。实际核心相邻post约110.9–162.7ms，前置完整guard约24–30ms；配置30ms不等于实际间隔。

紧随[窗口截图](2026-10-28-host-window-activated-stationary-after-blank.png)为空白，之后inspect窗口为空。微信宿主91416仍存活，runtime83778退出；[只读系统日志](2026-10-28-runtime-exit-log.txt)于23:20:53记exitStatus0，未发现新增系统崩溃报告。用户报告微信异常并已手动重新登录，随后明确“先忽略微信的异常问题，重新登录即可解决”。因此只记录关联和用户反馈，不宣称确定的检测机制，不自动修改签名或会话，也不把异常当成禁止继续研究的额外门。拟议的CLI退役拦截在修改任何代码前已撤销。

本候选没有业务成功证据，不进入阶段D/E。新会话重新发现窗口169142、runtime90591，旧身份不复用。

## 当前原生 Computer Use 对照

新版公开`cua.getApp('com.tencent.xinWeChat')`当前返回游戏窗“向僵尸开炮”，不再选中微信主窗口；每次以AX标题与截图确认。截图1016×1898，对应508×949点，坐标由原生服务映射，不手工重复缩放。

1. 后台原生drag `[856,1600]→[856,600]`：host91416/window169142/bounds4,33,508,949，Codex前台。目标[listen-only tap](2026-10-28-native-cua-target-observer.json)捕获完整8鼠标事件，实际global432,833→432,333；即时CUA截图列表仍在顶部，后续[OS截图](2026-10-28-native-background-later-blank.png)再次为空白且runtime消失。只有前后采样，不能作全程光标保持证明。
2. 用户安排游戏前台后重新绑定window169186/bounds6,33,508,949。相同原生drag实际global434,833→434,333，目标[tap](2026-10-28-native-foreground-target-observer.json)捕获move+核心五事件。前后[before](2026-10-28-native-foreground-before-inspect.json)/[after](2026-10-28-native-foreground-after-inspect.json)均微信前台且cursor(288.3203125,61.82421875)不变；[后图](2026-10-28-native-foreground-after.png)列表位置相同。
3. 同一原生绑定、游戏前台执行`scroll([500,1100], 'down', 1)`，CUA截图仍在顶部；未另行捕获该轮wheel事件，不能称已证明其具体事件投递。
4. 手动有效区域确认后，在下部列表原生反向drag `[788,600]→[788,1600]`，实际global400,333→400,833，列表仍停在下部。新的[目标tap](2026-10-28-native-inner-foreground-observer.json)捕获完整8鼠标事件且callback入口核心down→up约3.250917ms。该数字是观察回调跨度，包含调度/观察开销，不是发送API调用间隔或游戏处理时间。

首次报告的“原生约0.28ms”仅是事件内建timestamp差，已在对话中立即校正。不能据它取消保护或调整时序。新增`observer_callback_entry_monotonic_ns`与`cg_timestamp_raw`明确分列，listen-only仍原样返回事件，不捕键盘；独立50测试通过，root关联90测试通过，一次仅补元数据说明的修复经50测试与审查通过。

## 手动参考与当前研究方向

用户确认使用实体鼠标按住左键拖动。首次[手动采样](2026-10-28-manual-drag-host-observer.json)记录完整down/76drag/up，callback跨度约715.244ms；方向为屏幕上部向下，列表已在顶部，故其[后图](2026-10-28-manual-first-after.png)不是成功位移参考。该tap在1.6秒达到128条上限（含其后move），没有扩展监听范围。

第二次[明确向上采样](2026-10-28-manual-up-host-observer.json)有128条drag，轨迹从约400,772向上；监听启动时down已发生、达到条数上限时尚未up，因此不能把它称为完整手势记录。[后图](2026-10-28-manual-up-after.png)明确出现终末危机/跨服战场争霸/雾境迷宫/元素试炼，形成真实向上滚动参考。手动接收进程/窗口与原生一致，支持排除简单选错宿主窗口假设；不证明runtime内部的处理路径相同。

下一步只读检查微信真实输入处理、全局拖动状态及宿主/runtime转发接口，不再凭字段或时序差猜测新变体；全局迁移继续以真实单命令与并发验收为门槛。当前用户同意异常只记录；原有非注入、保持当前签名与会话边界继续有效，本轮不执行硬件来源伪造或系统保护变更。

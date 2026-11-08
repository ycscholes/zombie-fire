# 全局按键状态与就绪观测

本记录接续[10月28日验证](2026-10-28-resumed-validation.md)，使用当前微信窗口。目标仍为自由使用其他应用时自动化能真实完成任务，不接受以用户持续按住鼠标替代最终能力。

## 当前微信的静态机制

[目标Framework静态报告](2026-10-29-wechat-input-static.md)及root独立复核的[modifiers](2026-10-29-wechat-modifiers-disassembly.txt)、[builder公共尾](2026-10-29-wechat-builder-tail-disassembly.txt)、[调用片段](2026-10-29-wechat-pressed-buttons-disassembly.txt)确认：`0x729eedc` 调用转换helper `0x729eb70`，后者读取 AppKit `NSEvent.pressedMouseButtons`。若全局左键bit为0，它仅为event.type=1补左键flag0x40；type=6拖动不补。返回flag在`0x729ef10`写入构造结果。selector和AppKit class槽已用otool/dyld_info独立核对，Framework SHA256见静态报告。

上游语义参考固定于[Chromium a3374d1](https://github.com/chromium/chromium/blob/a3374d188bd2bc5208be3d9c8a7f1426702e0510/components/input/web_input_event_builders_mac.mm)：ModifiersFromEvent读取全局按键状态，mouseDragged类型与button属性不能替代该modifier。该文件与本轮取得的main版本SHA256一致，为`5fe442d3ba40038903829f5443e06d18f28dbc1e9c95487d4c267302ae10e38b`。微信本地的LeftMouseDown fallback由二进制自身确认，不把上游main当作微信精确版本。

这提供点击有效/拖动失效的一种强机制解释，不等于已观测当前游戏renderer实际收到的flags，也未证明唯一根因。不通过修改不明字段或系统全局按键状态来宣称完成目标。

## 第一次按住状态对照无有效结论

用户在TextEdit88430前台按住实体左键，[基线](2026-10-29-held-state-baseline.json)显示HID/combined均true、完整AX一致，cursor817.95703125,467.5625。随后请求一次正常授权的原生后台drag；[目标tap](2026-10-29-native-held-state-observer.json)虽创建成功，但events为空，后续CUA截图切换为微信“正在进入”页面，窗口已更换为169360。

没有目标事件和列表结果，不能认定“按住也无效”、不能认定“已证实全局按键根因”，也不能用该次工具返回证明实际post。原观察器只在8秒后返回JSON，先前固定等待1秒并不能证明tap已经就绪；当前不能排除初始化时序、窗口变化或其他路径的影响。

## 监听就绪信号

由gpt-6-luna xhigh最小修改既有target observer：成功创建tap/source、注册source并初始化启用后，向stderr输出单行`zombie-observer-ready`并flush，再进入原8秒loop。最终stdout仍为独立JSON，新增ready/finished单调时刻及语义说明。仅对指定PID监听五类鼠标事件，128条上限、原样返回event、无键盘及无global tap、无权限写；callback被禁用时不重启。

51项后台输入测试及相关两组40项合计[91测试通过](2026-10-29-focused-91-tests.log)，任务审查spec/quality通过。root直接运行已验证构建的`.generated/zombie_background_input`，在命令仍运行时收到stderr ready行；[8秒零输入观测](2026-10-29-observer-ready-check.json)记录ready2916644975488000、finished2916652979677458、events为空、tap未禁用、input_post_called=false。此处没有任何配套UI动作，零事件是预期的就绪检查。

Python包装器仍一次性capture stderr，未为研究改动通用调用行为。后续协调者只在直接native诊断进程明确输出ready后安排动作；不凭exec返回session或固定睡眠判定监听已建立。[当前source/helper哈希](2026-10-29-source-observer-sha256.txt)。

## 当前会话的替代入口检查

- miniprogram automator连接工具的`list_sessions`返回空；未launch开发者工具或新建替代会话。
- 当时唯一WeChatAppEx98528没有`--remote-debugging-port/pipe/address`参数和TCP监听。宿主91416实际监听loopback14013/14016/14019/14022/14023；按[CDP官方标准发现接口](https://chromedevtools.github.io/devtools-protocol/index.html)对各端口仅发送一次`GET /json/version`，全部empty reply/HTTP000，无可用CDP元数据。请求限定loopback、不走代理、不跟随重定向、最多2秒，没有发送调试命令或启用功能。这只说明未发现标准发现入口，不排除未暴露或需授权的其他接口。
- 先确认AppEx98528仍运行且LaunchServices已注册后，通过公开CUA `getApp('com.tencent.flue.WeChatAppEx')`只读绑定，返回timeoutReached；前后仍为同一runtime和宿主，未发现新增实例，未通过该绑定发送输入。随后host公开绑定可正常返回游戏窗。

## 下一步与验收边界

已请求用户做一次有ready保证的按住对照，用于区分全局按键依赖；该测试只是诊断，成功也不能交付为最终后台方案。动作前重新匹配当前窗口并确认当前画面；只有目标tap记录到实际动作及当时button状态，并有真实列表响应，才接受对照结论。若仍取不到有效对照，不反复重发相同操作。

正式迁移、并发策略及安装验收仍未启动。当前微信签名和会话不由程序更改；用户已明确把异常登录问题只作为记录，继续研究。

## 就绪后的按住对照与窗口坐标读取

收到用户“就绪按住可测”后，重新核验TextEdit88430前台、HID/combined左键均true，当前游戏91416/169360、bounds(2,33,508,949)，CUA截图为历练列表。直接native observer输出ready2919553679086500后才调用一次CUA向上drag；finished2919561682862416，events为空，列表未移动。结果见2026-10-29-held-ready-control.json。此时监听就绪已得到确认，但仍无目标事件，不能判断全局按键假设。停止重复同类用户按住对照。

新增只读诊断：使用Apple WebKit公开源码Tools/TestRunnerShared/spi/CoreGraphicsTestSPI.h所声明的CGPoint CGEventGetWindowLocation(CGEventRef) ABI，精确解析本机符号。仅对本进程新建的两个raw事件验证(-12.5,34.25)、(56.75,-78.5)读回且全局(432,333)不变；失败时保持null，不回退为NSEvent值。目标tap只使用预验证的函数指针，并保留原NSEvent往返字段，尚不假定坐标原点或缩放语义。未改变任何输入投递。

实现和测试由gpt-6-luna xhigh完成，独立审查通过。root最初误写不存在的test_zombie_focus_probe模块导致一次测试加载错误，纠正为test_zombie_focus_notification_probe后，三个相关模块共91项通过，见2026-10-29-window-getter-tests.log；自建事件结果见2026-10-29-window-getter-offline.json。这里仅证明本机离线getter可用，尚无真实事件窗口坐标证据。

最新只读状态为91416/169423、bounds(30,33,508,949)，Chrome前台，当前游戏截图仍为历练列表。后续仅需一次实体鼠标悬停采样，无须再按住其他应用；所有新监听仍重新核验身份。全局迁移和安装未启动。

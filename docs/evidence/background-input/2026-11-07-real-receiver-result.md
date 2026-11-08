# 真实接收端实验与微信只读复核

日期：2026-11-07（Asia/Shanghai）。当前代理直接执行，worktree为codex/background-input；无subagent、提交、安装或微信输入。原版和独立点击包未改。

## 结论

取得了此前独立按键模型没有提供的真实框架证据：定向事件能驱动系统NSSlider，而同样的相对轨迹/节奏进入真实WKWebView后，DOM在按住移动期间报告buttons=0。本地网页列表按buttons左键状态执行拖动，因此没有移动。无监听也复现，不能把该对照的状态问题仅归因于监听延迟。

这不是当前微信renderer的实测根因证明。WKWebView和微信的Chromium转换链不同，自有窗口不可key/main且document.hasFocus=false；微信此前前台测试条件不同。当前没有找到可在现有限制下接入本次微信实例的外部输入接口，未进入新一轮游戏测试或全局迁移。

## 最终固定六组结果

权威原始记录目录：`2026-11-07-real-receiver-v4/`。六组使用同一临时编译二进制；每组新接收进程、一次51事件手势，无自动重试。

| 目标 | 监听 | post数 | NSWindow分发记录 | tap数 | 实际结果 |
|---|---|---:|---:|---:|---|
| NSSlider | 无 | 51 | 46 | 0 | 控件值0.5→1，39次真实action |
| NSSlider | 轻量 | 51 | 45 | 51 | 控件值0.5→1，39次真实action |
| NSSlider | 完整 | 51 | 46 | 51 | 控件值0.5→1，39次真实action |
| WKWebView | 无 | 51 | 50 | 0 | DOM按钮状态0，scrollTop=0 |
| WKWebView | 轻量 | 51 | 50 | 51 | DOM按钮状态0，scrollTop=0 |
| WKWebView | 完整 | 51 | 50 | 51 | DOM按钮状态0，scrollTop=0 |

网页每组100条DOM记录：pointerdown/mousedown各1、pointermove/mousemove各48、pointerup/mouseup各1。isTrusted全true，button为左键时buttons仍0；全程真实NSEvent.pressedMouseButtons样本0。首点页面坐标(250,500)，终点pointer约(256.65625,455.40234375)，证明命中实际网页并完成位移轨迹。没有用JS派发事件、替换查询或修改内部WebKit。

本地HTML的滚动逻辑显式检查buttons&1，列表不动是该接收器契约的结果；不能把这一自有逻辑当成微信游戏的源码。关键新增证据是框架交给真实DOM的buttons值。

NSWindow记录少于post数不能单独叫作投递丢包：原生tracking和事件合并可能改变记录数量，未逐项证明具体原因。down/up均实际记录，网页也收齐down/up。发送事实、窗口分发、tap和网页层各自保留，不混称51次游戏处理。

## 时序与不干扰参考

- 六组发送timing_qualified=true、neutral_reference=true，正常up，无安全补up，无全局post。
- 最大发送deadline偏差各组0.000083—0.000584毫秒。AppKit入口相对post的最大延迟约22.93—30.62毫秒，tap入口与AppKit入口是不同测点。详见`2026-11-07-real-receiver-analysis.json`。
- 完整/轻量tap在接收进程内运行，与此前微信外部观察器的进程位置不同。这里每条件仅一次手势，不是性能基准，不能对监听延迟下统计性结论；无监听仍buttons0足以排除“必须有监听才会发生”这一解释。
- 所有接收端0.1秒环境采样均为Chrome40493前台；光标只观察到(535.80078125,-571.37109375)，首尾样本一致。样本间的光标瞬态和主动并发用户操作未验收。
- 自有面板不可key/main、不激活，正常窗口层orderBack；没有恢复前台/光标操作。身份验证包含父进程、相同映像、启动时间、nonce、窗口号、owner和几何；CLI不接受微信PID。新事件只复制已知公开鼠标属性，不复制旧序列化来源。

## 准备阶段问题与保留记录

初始`2026-11-07-real-receiver/`六组及`...-v2/`一组均0post，不作手势结果。修复误用游戏专用标题选择器；新增nonce标题选择器只用于自有程序，没有削弱游戏校验。

`2026-11-07-receiver-identity-check/`是纯只读检查，揭示新窗口几何仍在变化。自有面板关闭出现动画，连续4次几何一致才发布ready。测试程序按实际尺寸仅平移重建轨迹，不缩放；原游戏归一化器的同尺寸限制不变。

`...-v3/native-none`是较早有效的原生正例，51post、滑块0.5→1；随后light组首个事件前保护快照过期，0post。加入“首个事件前等待新鲜快照，最多1秒”，10毫秒新鲜度限制及发送期保护保持。v4重新用同一版本完成六组比较，前述正例不替代最终表格。

## 当前微信只读结果

- 当前安装Framework SHA256仍为`1c369e3dd2fbc43736bd6b50d7c3ff6c42c813acb5ed2e526bc5b3a88b6f3bcc`，与旧静态报告完全一致。
- 本次LLDB仅target create本地文件和反汇编，没有attach/launch/run。复核`0x729eb70`按键modifier helper及`0x729eedc`公共尾，见`2026-11-07-wechat-conversion-file-disassembly.txt`。旧方法表/selector槽证据见[静态报告](2026-10-29-wechat-input-static.md)。
- 该代码读取NSEvent.pressedMouseButtons；全局左键为0时仅type1补左键flag，type6不补。当前真实游戏事件是否命中该分支、最后renderer收到什么仍未知。
- 当前18个安装内进程未见remote-debugging/inspect/automation参数；现有miniprogram-automator list_sessions返回sessions=[]。未新建会话/开发者工具、未调用内部IPC、未重扫旧端口。见static-refresh及automation-sessions JSON。
- 原生控件正例加上真实WebKit状态缺口，使研究重点更明确；没有新增合法的当前实例输入入口，不能据此交付微信后台拖动。

参考API：[Apple orderBack](https://developer.apple.com/documentation/appkit/nswindow/orderback(_:))、[非持久WebKit数据存储](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent())；合成按键状态机制参考[WebKit官方实现](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/Automation/mac/WebAutomationSessionMac.mm)，不把该进程内实现当成当前微信可外部调用的API。

## 验证与交付边界

- 新增5项Python测试包含实际原生harness：同一轨迹重建、越界、损坏ready/零post、不同尺寸自有窗口、兄弟进程映像/父PID、nonce标题、延迟查询初始化保护和报告分层/悬停误判。相关RED→GREEN已观察。
- 完整Python发现命令首次352项中1项失败：旧test_zombie_click仍期待直接CGEventPostToPid文本。只更新两条断言到既有PostFreshEventToPid；实际刷新效果已有原生拦截回归，未回退生产实现。再次全量352项通过（20.358秒）。日志保留initial/green两版。
- 编译成功；当前自有源无新增warning，导入既有源码产生4条ProcessManager弃用和3条unused-function提示。未修改这些既有研究函数。
- 实机完成后修正报告器对普通悬停buttons0的误判，未重跑UI。v4原始数据均在真实down/up之间buttons0，结论不受修正影响；最终analysis明确记录此差别，原始结果不覆盖。
- 本轮没有修改任务/worker/App资源或安装，未执行微信单命令、领奖、挑战、滚动或拖动。Rust/UI未变，因此没有重建或重复其验收。

后续仅在出现可连接当前实例、能独立表达buttons/touch且符合非注入限制的接口证据后继续。当前不要求用户再录制或保持前台，不重复事件字段排列。原版和独立点击包保留，完整后台目标未完成。

结束后只读核验仍为当前微信窗口182093、PID91416、owner4598195、bounds(2,33,508,949)，Chrome前台。该检查不代表完成了游戏业务验收。

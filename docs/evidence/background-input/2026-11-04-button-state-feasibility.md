# 按键状态来源与后台拖动可行性

2026-11-04。当前worktree研究记录；生产helper和独立点击包未改，没有向游戏投递输入。

## 检查边界

自建临时进程加载AppKit，使用Objective-C runtime取得NSEvent类方法IMP，仅只读本进程映射代码、导入跳板和函数指针。没有调试/附加/注入微信，没有调用私有状态修改API。系统库在dyld shared cache中，磁盘AppKit路径不存在不代表未加载；dladdr确认实际映像。

复现源：2026-11-04-appkit-button-own-process.m。编译clang -fobjc-arc -O0 <源文件> -framework AppKit -o /tmp/zombie-appkit-button-inspect，执行输出另存。该诊断只适用于本次arm64系统实现，输出不是跨版本ABI保证。临时诊断包含当前实现的固定偏移，不能纳入生产事件代码。主机版本见button-host-version.txt。

## 本机读取链

- +[NSEvent pressedMouseButtons]在0x192b13348，循环按钮0..31；每轮w0=1、x1=按钮号，调用跳板0x193af04d0。
- 跳板ADRP/ADD/LDR/BRAA的只读指针槽解析后为0x194dc37b4，dladdr确认SLSInputButtonState。不是公开CGEventSourceButtonState本身。
- SLSInputButtonState先调用CGSScoreboard，检查参数w20==1，再读scoreboard+8所指状态，按钮字节偏移0x194，返回bit0。
- 公开CGEventSourceButtonState调用CGSEventSourceForID；当sourceID=0时后者同样调用CGSScoreboard并返回scoreboard+8，再读取相同按钮字节0x194。
- SDK中CombinedSessionState=0，HIDSystemState=1，Private=-1。注意SLSInputButtonState的第一个参数1不能直接当成公开sourceID=HID；两套参数语义不同。上述代码追踪说明当前pressedMouseButtons读取的是与combined查询相同的数据。
- 这个方法的路径没有按当前NSEvent.sourceStateID、目标PID或目标窗口选择私有状态。改变发出的CGEvent sourceID不会让这条查询自动改读私有表。此为本次方法路径的结论，不声称穷尽系统所有私有接口。

原始地址/字节/符号解析：appkit-button-own-process.txt；解码：appkit-button-disassembly.txt。地址仅本机本次映射有效。

## 对照官方实现

Apple文档说明pressedMouseButtons反映设备和合成事件的当前状态，独立于哪些事件已从事件流送达。因此不能把单个drag事件类型当作查询必然为按下的证明。

https://developer.apple.com/documentation/appkit/nsevent/pressedmousebuttons

WebKit的WebAutomationSessionMac.mm在sendSynthesizedEventsToPage中明确维护m_mouseButtonsCurrentlyDown，临时替换pressedMouseButtons实现并在退出时恢复，以处理合成NSEvent状态问题。它同时操作自有window/webView；这不是可从外部调用当前微信的公开API，也不是当前微信已经采用该实现的证据。

https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/Automation/mac/WebAutomationSessionMac.mm

来源快照及SHA见button-sources.json。本机读取结果与源码对照共同支持状态域障碍；仍未观测游戏renderer最终flags，不将其写成已证明唯一根因。

## 实施判断

1. 真实游戏CG窗口坐标已与合成器吻合，停止坐标/翻转猜测。
2. 不通过全局HID/会话按下事件来补状态：这种状态与用户实体鼠标共享，尚无证据能满足用户自由操作其他应用的目标。
3. 不把WebKit进程内替换方案迁入当前微信：这与已确定的非注入、保留签名和会话范围不符。
4. 需要新的可独立验证的上游输入入口，能在目标运行时内部传递buttons/touch状态，而非依赖共享系统按键。现有CDP端口和本地公开接口研究未找到可用入口；若没有新增入口证据，不再重放字段/焦点候选。

当前判断：普通PostToPid拖动路线尚未证明能满足完整目标，现有证据显示共享按键状态是具体障碍；不是证明所有非注入方案数学上不可能。独立后台点击成果保留，完整后台拖动继续作为未解决项，不安装替换原版。

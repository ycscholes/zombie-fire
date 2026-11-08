# Codex原生drag直接对照

用户要求务必参考Codex实际实现，不能以未找到入口代替调查。本轮调用公开CUA原生App.drag，不调用自建CGEvent候选。

当前磁盘Computer Use build1001641、SHA256 e798d6a292fb5d93536ae9f6954e9809f0833bcf38d1ff50624f1e2268723dea；上次静态分析1001631已过时。新nm/swift-demangle定位click=0x10075e258、mouseEvent=0x10075f340、send(to:)=0x10075edec、postToPid=0x100262bbc。只读LLDB target create/disassemble，无run/attach；代码输出见sky1001641-core-disassembly.txt。不以磁盘版本号推定所有运行中映像已更新。

CUA getApp当前绑定到游戏窗口“向僵尸开炮”，截图1016x1898，列表为寰球救援/远征/征途/终末危机/跨服战场。一次原生drag([850,1490],[850,990])，在右侧卡片空白，未点挑战。

observer ready3427836630993541，finished3427844636047250；全部8个事件callback在时窗内。窗口175838、PID91416。序列move→激活点(-1,983)down/up→核心down/drag起点/drag中点/drag终点/up。核心global(430,779)→(430,529)，CG local(425,745)→(425,495)。所有8事件combined左键false。核心相邻回调间隔约0.0305~0.0643ms；回调间隔不是实际派发/处理时间。

调用后getAXState不变；前后CUA截图列表位置未变，原生drag本次未推动列表。这不能证明任何Codex拖动都失败，也不能证明所有非注入方式不可能；但不能再以“Codex已在同一列表成功”为前提。当前原生API同样触发了这项兼容问题。

before inspect前台Finder/cursor(842.1796875,626.15234375)，after微信/cursor(1108.75390625,516)。操作间用户可能活动，不能归因于工具，也不能称已通过不抢焦点/鼠标验收。

已参考的实际实现有了当前有效tap证据；后续必须寻找能在本列表真实改变结果的机制，不能重复字段相同的候选。既有pressedMouseButtons路径仍是强假设，尚未读取renderer最终输入flags，不声称唯一根因。当前证据没有得到完整后台拖动实现，独立点击包和原安装均不改。

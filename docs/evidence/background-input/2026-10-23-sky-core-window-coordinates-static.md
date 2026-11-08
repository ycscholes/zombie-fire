# 核心鼠标事件的窗口坐标

本轮继续只读检查同一hash的当前Sky服务，发现此前“observed核心构造器使用屏幕stamp即可复现Sky”的说法过强。捕获CG全局location并不能证明私有窗口location也相同；现有历史实测结果保留，但不能称完整原生构造复现。

`SynthesizedEvent.mouseEvent`（`0x10075dac8`）先写CG全局location、按钮和subtype，再对非nil窗口写字段91/92。若windowBounds存在，则 `0x10075dc20` 读回全局点，用frame.minX/minY的负平移生成局部点；`0x10075dc88`读取传入的windowUsesFlippedCoordinates，false分支直接使用局部点，true分支将Y改为height-localY，最终 `0x10075dcbc` 调用setWindowLocation。因此局部/翻转规则同样适用于核心事件，不能只更改激活点down/up。

具体布尔值的静态来源：`MouseEventTarget.windowUsesFlippedCoordinates.getter` 在 `0x10070ef14` 读结构offset0x80；`target(forMouseEventAt:axWindowAtPoint:axElementAtPoint:)`（`0x10070f278`）的成功组装公共尾在 `0x10070fafc` 将该offset写零。普通AX窗口路径 `0x10070f800` 也跳往公共尾；withWindows入口于 `0x10070f110` 调用同一factory。sendClick在 `0x100706050` 读取该字段并于 `0x100706060`传给合成helper。

此证据支持所跟踪AX目标构造路径使用false，即新候选的move/core事件与所有core安全up使用`global-frame.origin`，CG全局location保持不变。不推广成所有调用方、窗口框架或平台的唯一规则，也不冒充运行中私有对象的内存采样。

moveMouse单独构造器也已核对：`0x10075e184`检查frame是否存在，`0x10075e198`起读全局点并做同样负平移，`0x10075e200`按bool选择Y翻转，`0x10075e230`调用setWindowLocation。此追加片段也已保存，move的规则并非从核心down/drag/up类推。

[有界反汇编证据](2026-10-23-sky-core-window-coordinates-disassembly.txt)。新候选离线集成已据此调整要求；旧模式维持历史行为用于证据可追溯。不开放任意flip开关，不在实机轮流试两种坐标。

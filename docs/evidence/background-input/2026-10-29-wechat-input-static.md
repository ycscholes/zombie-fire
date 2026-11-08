# 微信输入处理只读静态报告

日期：2026-10-29（Asia/Shanghai）

## 范围与目标

仅静态检查 `/Applications/微信.app/Contents/MacOS/WeChatAppEx.app/Contents/Frameworks/WeChatAppEx Framework.framework/Versions/C/WeChatAppEx Framework` 的 arm64 slice。文件为 universal Mach-O；本次未分析 x86_64 slice。SHA-256：`1c369e3dd2fbc43736bd6b50d7c3ff6c42c813acb5ed2e526bc5b3a88b6f3bcc`。

使用 `nm`、`strings -arch arm64`、`otool`、`dyld_info` 和 LLDB 静态反汇编。没有启动或连接微信、发输入、连私有 IPC、改应用或系统状态。

## 结论

目标 Framework 的鼠标事件构造代码会读取 AppKit 的全局 `+[NSEvent pressedMouseButtons]`。其 modifiers helper 在全局左键位未置位时，只对左键按下事件补 `kLeftButtonDown`；左键拖动事件没有该 fallback。构造器随后把 helper 返回的 flags 写入 Web mouse event 结果。这为“事件送达，但拖动未保持按下状态”提供了具体、可复核的机制，与已提供的点击有效、拖动无列表位移及 native 期间 global button state 为 false 的观察一致。

这是强机制证据，尚未证明它就是游戏列表不滚动的最终根因：没有观测本次游戏实例里每个拖动 NSEvent 的 type、`pressedMouseButtons` 返回值以及最终交给 renderer 的 event flags 的同一事件关联。

## 具体读取链

### 1. AppKit class 和 selector refs

- `dyld_info -fixups` 将 `__DATA,__objc_classrefs` 槽 `0xb6e3b60` 绑定到 AppKit `_OBJC_CLASS_$_NSEvent`。
- `__DATA,__objc_selrefs` 槽 `0xb6e5d18` 指向 `__TEXT,__objc_methname` 地址 `0xae897d2`，字符串为 `pressedMouseButtons`。
- 对照槽 `0xb6e4320` 指向 selector `type`（`0xae80aab`）；`0xb6e5300` 指向 `modifierFlags`（`0xae84388`）。

### 2. Modifiers helper：`0x729eb70`

只读反汇编 `/tmp/zombie-wechat-modifiers-disassembly.txt` 显示：

- `0x729eb8c–0x729eb90` 对传入 NSEvent 调 `modifierFlags` 并转换键盘 modifier bits。
- `0x729eba4–0x729ebb0` 以 NSEvent class ref 和 `pressedMouseButtons` selector 调 `objc_msgSend`；返回 mask 保存在 `w20`。
- 若返回 mask bit 0 为 1，`0x729ebd4` 设置 `0x40`，即左键按下 modifier。
- 若 bit 0 为 0，代码改读 `event.type`；只有 type `1` 时才在 `0x729ebd4` 设置 `0x40`。上游 Chromium 源码将 type 1 对应 `NSEventTypeLeftMouseDown`。type `6` 的 `NSEventTypeLeftMouseDragged` 不满足此 fallback。
- 对右键同样有 global bit 1 检查；global bit 未置位时，仅 type `3` 分支补 `0x100`。

因此，当拖动 NSEvent 的全局 left-button mask 为 false 时，这个 helper 会省略 `kLeftButtonDown`；事件的 drag 类型本身不会触发左键 fallback。

### 3. Web mouse event 构造和写回

- `otool -ov` 的 `RenderWidgetHostViewCocoa` Objective-C 方法表将 `mouseEvent:` 映射到 IMP `0x4e0fef4`。
- 在该方法内，`0x4e10184` 调 helper `0x729ec20`，参数寄存器和返回缓冲区对应 NSEvent、view、pointer 参数及构造结果。
- `0x729ec20` 的公共构造尾在 `0x729eedc` 调 `0x729eb70`；返回 flags 在 `0x729ef10` 写到构造结果偏移 `0x34`。
- Framework 未保留可用的 `WebMouseEventBuilder::Build` 本地函数符号名；上述 builder 身份由 `RenderWidgetHostViewCocoa::mouseEvent:` 方法表、调用 ABI、返回对象写回和目标代码与 Chromium 上游的结构对应得出。不要把 LLDB 显示的近邻 `node::...` 或 `___lldb_unnamed_symbol_...` 名字当作实际函数名。

官方 Chromium 当前源码可作语义对照：`ModifiersFromEvent` 读取 `[NSEvent pressedMouseButtons]` 并设按钮 modifier（`web_input_event_builders_mac.mm` 约 87–119 行）；`WebMouseEventBuilder::Build` 把 `LeftMouseDragged` 变为 `kMouseMove`、button=`kLeft`，构造时再调用 `ModifiersFromEvent`（约 347–430 行）；`RenderWidgetHostViewCocoa` 调用该 builder（`render_widget_host_view_cocoa.mm` 约 1258–1259 行）。来源为本次保存的 `/tmp/zombie-chromium-input-builders.mm` 和 `/tmp/zombie-chromium-render-widget.mm`。上游 `main` 不是这份微信二进制的版本标识；关键读取与调用回写链已由目标 Framework 自身反汇编确认。

## Tracking mode 与 host/runtime 接口

- Framework 导入 AppKit `_NSEventTrackingRunLoopMode`，fixup 槽为 `0xafa2f70`。代码在 `0x320be90–0x320bea8` 读取它并与当前 mode 对象比较。这证明 Framework 有检查 tracking run loop mode 的代码；未找到它与上述 `mouseEvent:`→builder→modifiers 调用链的连接，因此不能说它是此次 drag gate。
- `RenderWidgetHostViewCocoa` 元数据含 `_host`、`_hostHelper`，类型涉及 `remote_cocoa::mojom::RenderWidgetHostNSViewHost`；另有 `FlueCrApplication` 的 `NativeEventProcessorObserver` 协议。这些是内部 Cocoa/Chromium host-runtime 结构，不是本次发现的外部受支持输入 API。
- 在限定的 Framework 内，未发现微信公开、受支持的 host→runtime 输入入口。字符串中的 Chromium DevTools/Mojo 输入词条单独不构成接口已暴露或受支持的证据；也不能据此排除 Framework 之外的其他官方集成面。

## 下一项可验证机制

若以后需要继续确认实际游戏根因，最有区分力的是在同一事件链上只读关联：NSEvent type、`pressedMouseButtons & 1`、构造结果 modifiers bit `0x40`、以及 renderer 收到的 event。重点比较已有真实手动与 native 事件样本中的 `LeftMouseDragged`；无需再调整坐标或推测新的字段变体。当前报告不包含新的 live 输入试验。

# 当前 Sky 的进程焦点通知：静态证据

## 边界

仅使用本机文件、nm/Swift demangle 和 LLDB `target create` / 有指令数上限的 `disassemble`。没有 run、attach、私有 IPC、注入、AX 写入或实机输入。当前文件为 `SkyComputerUseService`，版本 `26.1015.1001540`、SHA-256 `ef4f4dc20e64ee29027bf178f553c0c39b9cfa517a4cd39734510259f23c058a`。旧八事件捕获来自另一版本/哈希，不能据此回推旧版运行路径。

## 已核实的静态控制流

实现代理读取后，协调者独立复核以下 LLDB 片段：

- `sendClick` 的异步续体在 `0x100705b9c` 引用 `syntheticallyActivateIfNeededForSendingClick(...focusEnforcer...)` 的异步函数指针。此处仅凭函数指针引用不证明每次实际进入该分支。
- 该 helper 的续体在 `0x1007056bc` 取得 `safelyEnforceActiveState` 异步函数指针，并于 `0x100705700` 分支到 `0x10074ab10`。实现代理另在 `0x10074ac90` 确认它调用 `enforceActiveState`（`0x10074a264`）。
- `enforceActiveState` 的 `0x10074a59c–0x10074a620` 分支读取可选的 `NSEventType.processNotification` 和 `NSEventSubtype.kCPSNotifyKeyFocusReturned`，构造事件并检查非空；`0x10074a68c` 调用 `SynthesizedEvent.send(to:)`。该分支是比“符号存在”更强的静态证据，但尚无当前游戏实际进入该分支的运行记录。
- `SynthesizedEvent.send`（`0x10075d574`）的 `0x10075d634–0x10075d648` 和 `0x10075d690–0x10075d6a4` 循环对事件更新时间戳，再调用 `CGEventAPI.postToPid`；不是全局 CGEventPost 路由。

## 通知常量

协调者独立读取静态初始化指令：

| 常量 | 初始化函数 | 原始值 |
| --- | --- | --- |
| NSEventType.processNotification | `0x100738854`，6 条指令 | `0x15` / 21 |
| NSEventSubtype.kCPSNotifyKeyFocusReturned | `0x1007389dc`，6 条指令 | 16 位 `0x8000`，按有符号 subtype 为 -32768 |
| NSEventSubtype.kCPSNotifyKeyFocusTaken | `0x1007389a4`，6 条指令 | 16 位 `0x4000` / 16384 |

这是当前文件的私有常量，不声称是跨版本公开 API 合约。既有 `zombie_key_focus_probe.m` 的 focus-only 发送 248 字节 SLPS record（type 字节 `0x0D`、window 字段、focus marker），没有复现上述进程通知，因此旧 focus-only 失败不能直接否定新路径。

## 尚未证明

`notifyWindowKeyFocusRemoved`（`0x10075d818–0x10075d848`）调用以 Taken 为 subtype 的通用构造 helper（`0x10075d848–0x10075d9ec`），只返回事件。协调者独立核验了它引用 Taken 的指令及 Taken 初始化值。

实现代理完整读取 `deactivateFocusEnforcer`（`0x10074eb3c–0x10074ee48`）：未直接调用 Removed factory，而是在状态分支中构造 type 13/subtype 2，其余参数为零，按对象 PID 字段调用 `SynthesizedEvent.send(to:)`。本机 SDK `NSEvent.h` 明确将 type 13 命名为 AppKitDefined，subtype 2 为 ApplicationDeactivated。它与 type 21/Taken 不同，不能混作同一通知或声称已证实成对还原。该函数仍含未解析间接调用和 Objective-C selector；静态检查没有证明全局副作用绝不存在。

目前不能据此认定通知会让微信游戏建立鼠标捕获、改变真实 key-window 状态或使后台拖动有效。未据这些静态结果执行新输入或迁移生产。下一步仅离线构造 Returned、Taken 和 AppKitDefined/Deactivated，检查 NSEvent→CGEvent 转换及读回；未知 CLI 拒绝，没有 live 入口。先解决事件能否正确构造这一前置问题，再讨论需有完整保护和撤销策略的实机候选。

复核命令形状：`lldb --no-lldbinit --batch -o 'target create "<binary>"' -o 'disassemble --start-address <address> --count <bounded-count>'`。不要使用已实测忽略范围的 llvm-objdump Mach-O 整包反汇编模式代替有界读取。

## 离线构造实证

`zombie_focus_notification_probe.m` 由 gpt-6-luna xhigh 编写，协调者审查后独立编译（`-Wall -Wextra`，0 警告）、运行 5 项聚焦测试通过。[构造报告](2026-10-21-sky-focus-notification-offline.json) 为 3 个事件、0 投递；默认与 `--self-test` 只构造，其他参数 exit 2 拒绝，无 live 入口。

Returned、Taken、Deactivated 三种 NSEvent→CGEvent→NSEvent 往返均保留类型及 subtype，CGEventType 分别为 21/21/13。`kCGMouseEventSubtype`（field 7）三者均为 0，不能把鼠标事件 subtype 字段当作进程通知 subtype 映射。工厂位置为窗口坐标 `(0,0)`，CGEvent 位置在本次环境读回 `(0,982)`，两者独立报告；flags、window number、data1/data2 及 PID/窗口路由字段读回 0。假纳秒时间戳 setter 只为离线读回验证，不是投递时间或业务证明。

下一实现仅准备严格显式绑定 runtime 的 Returned→Deactivated 通知保护探针，不包含鼠标事件。必须在任何 post 前取得完整全局 AX 焦点引用和外部前台基线，预构造 cleanup；目标仍在后台且身份有效才发 Deactivated，用户手动激活或身份变化则跳过并标明无法验证 cleanup。它不是完整 SkyFocusEnforcer，也不能证明窗口成为 key 或恢复。协调者审查和离线测试完成前不实机执行；无全局恢复/光标恢复/AX 写入或正式任务接入。

## 配对通知保护探针已准备，尚未投递

`zombie_cua_recipe_probe.m` 新增显式 `--execute runtime-focus-notifications currentWeChat <host_pid> <host_window> <bx> <by> <bw> <bh> <runtime_pid> <runtime_window>`，复用严格 runtime 解析，不包含鼠标事件。gpt-6-luna xhigh 编写并按协调者审查修复：

- 保留完整 global AX app/window/element/window 原引用，前置与 Returned 后检查 CFEqual、NSWorkspace、光标和两种左键状态；缺少引用或身份不明则零投递。
- 继续研究的保护门与撤销门分开。用户移动鼠标或切换外部应用导致保护变化，仍在目标身份稳定、NSWorkspace 与 global AX 均排除宿主/runtime 时发送 Deactivated；用户手动进入目标、AX 未知或目标身份变更则跳过并报告不能验证。
- cleanup 前延迟出现的保护变化也必须标 research_stopped；已 post 状态在投递后先于任何报告分配立即记录，避免异常漏掉 cleanup 或重复投递。
- 新模式仅在完整配对、保护无变化且 cleanup 区间验证完成时 exit 0；零投递拒绝为 2，部分投递/保护变化/cleanup 未验证为 1。这些退出码不代表游戏业务成功或 key-window 恢复。

协调者重新审查并独立编译：仅 4 条既有弃用 API 警告。recipe 与通知构造共 **25 项离线测试通过**，[最终离线报告](2026-10-21-focus-pair-offline.json) 零投递。未接正式 helper/CLI/worker 或安装包。

23:26 的实时截图仍在历练顶部；紧随其后的 AX 身份检查拒绝，独立 inspect 在 Chrome 前台返回 `windows:[]`，无法继续匹配当前游戏窗。没有启动配对通知 live 入口，也没有发送任一通知。已请求用户让当前微信游戏与 Codex 同屏、点回 Codex后继续；这是新机制的保护对照准备，不是重测已失败的八事件拖动。

## 用户回复通知可测后的安全门结果

23:47 用户回复“通知可测”后，当前宿主 `80645/146550`、bounds `(3,33,508,949)` 与 runtime `10019/146549` 重新只读匹配，实时截图确认历练顶部。运行[显式配对探针](2026-10-21-focus-notification-pair-live.json) 时，宿主/runtime 绑定通过，Codex `59961` 为前台、光标稳定、双左键 false；但 system-wide AXFocusedApplication 与 AXFocusedUIElement 均返回 `-25212`（无值），完整 baseline 不成立，故 **exit_status=2、post_count=0、actual_route=none**。没有发送 Returned，也无需 cleanup；不是通知机制已实测失败。

[独立只读焦点复核](2026-10-21-focus-pair-codex-ax-readonly.json) 同样在 Codex 前台读到上述两个属性无值。没有放松全局 AX 门、写 AX 模式或更改权限。已请求用户先回复后点到同屏普通浏览器/文本窗口，让外部应用保持前台约10秒，寻找可取得完整基线的对照；此前外部 PID `83378` 的只读检查曾提供完整 app/window/element 引用，但不能沿用旧引用作为本轮 baseline。

## 10月22日：Preview 的焦点窗口引用缺失

用户回复“其他应用可测”后，只读轮询先观察 Codex，随后确认 Preview `53116` 为前台且游戏仍可见。[外部焦点只读记录](2026-10-22-preview-global-focus-readonly.json) 中 global focused application 与 focused element PID 均匹配 Preview，app focusedWindow `148593` 可读，但 AXOutline 元素的 AXWindow 属性为 `-25212`，不能取得完整 baseline。因此没有执行新通知投递。

为避免反复要求更换应用，下一步只准备独立只读父链诊断：最多16层 AXParent，同 PID、无循环，只有 role 为 AXWindow 且 CFEqual 当前 appFocusedWindow 才取得等强度引用证据。该诊断不修改 live 保护门；跨 PID、无父节点、循环、超限或引用不符全部拒绝。不读取标题/值/文本，不构造鼠标或发送通知。先由协调者运行只读诊断判断有无可用引用，再决定是否将严格父链证据纳入 baseline。

只读父链入口已由 gpt-6-luna xhigh 完成，recipe/通知共27项离线测试通过；未修改 live baseline。协调者审查后运行[第一次](2026-10-22-global-focus-parent-live.json)和[复查](2026-10-22-global-focus-parent-readonly2.json)，focused app/element 都返回 `-25204`、nodes 为空。紧接着[独立旧探针](2026-10-22-chrome-global-focus-independent.json) 在 Chrome `46174` 前台取得完整 AXWebArea/app/window/elementWindow，窗口 `132272`、引用相等且错误码0。独立 inspect 此时还发现游戏离开当前桌面（onscreen=false）。

两种诊断存在初始化顺序差异：旧 helper 先 Sample/NSWorkspace，再查询 AX；新只读入口直接查询 AX。当前先补相同的只读前台采样及 PID 一致性复核，测试这一差异，不把新入口的失败直接归因于系统权限或前台应用，不修改权限、AX 模式或输入安全门。尚未取得 Preview 的实际父链读数，也没有新增通知投递。

### 独立诊断初始化差异已复核

只加入 Sample 的[复测](2026-10-22-global-focus-parent-initialized.json)仍返回 `-25204`，因此该改动本身没有解决读取问题。再完整对照旧 InspectFocus：它在 Sample 后、system-wide AX 创建前调用 `CGWindowListCopyWindowInfo`。新增诊断对齐此步骤，只记录列表非空并立即释放、不读取/输出条目；[再次复测](2026-10-22-global-focus-parent-cg-initialized.json)在 Chrome `46174` 前台取得 app/element/window 同 PID、AXWindow CFEqual appFocusedWindow、accepted=true、parent_query_count=0。该结果支持当前环境的 WindowServer 初始化差异；不是 Preview 父链成功证明，也不证明通知效果。

协调者重新运行 recipe/通知测试 **28/28通过**，[离线报告](2026-10-22-focus-pair-offline.json)零投递。未改动 live baseline 父链规则，因尚未取得 Preview 的实际父链证据，不将其假设为已支持。紧接着独立 inspect 观察 Mac 前台为 `loginwindow`、windows 为空，故未执行通知配对。已请求用户手动解锁、让当前微信历练与普通 Chrome 同桌面、回复后点回 Chrome 保持前台；没有自动解锁、切桌面、重启微信或新发通知。

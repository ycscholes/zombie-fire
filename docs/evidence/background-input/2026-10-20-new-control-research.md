# 当前微信窗口的新控制机制调研

日期：2026-10-20。仅阅读公开文档/源码目录和本机只读元数据，没有安装、运行外部调试器，没有注入、重签名、关闭 SIP 或修改微信配置。

## 结论

最值得进一步评估的是 WMPF 运行时调试桥：它把微信私有远程调试协议转换为 CDP，之后可以评估画布触控或运行时触摸回调。它绕过桌面鼠标事件链，是与此前原生 PID 投递不同的候选，但尚未证明能控制当前向僵尸开炮游戏，也未证明当前版本兼容。

本机 `WeChatAppEx.app/Contents/Info.plist` 的 `CFBundleVersion` 实测为 **269602**。当前微信保留官方签名及 hardened runtime。evi0s/WMPFDebugger 在本次读取的 main tree `832b2bb0399d81eda8bad2cea776b68444505287` 中，macOS 配置只有 `frida/config/darwin/addresses.269136.json`。未找到 269602 的直接适配证明，不能使用旧版本偏移试注入。

## 候选比较

| 路线 | 已有证据 | 当前缺口 |
| --- | --- | --- |
| [evi0s/WMPFDebugger](https://github.com/evi0s/WMPFDebugger) | 官方仓库明确描述 Frida hook、协议转换及 macOS arm64 支持 | 269602 适配、小游戏触控兼容性、附加权限 |
| [chain00x/WMPFDebugger-arm](https://github.com/chain00x/WMPFDebugger-arm) | macOS ARM 分支，提供按版本查找偏移的说明 | 本次 tree `a9047d5e0f575a1e04f6978a057047ca5fd3a9dc` 未提供可直接证明 269602 支持的配置；不是免注入方案 |
| [wechat-dev-mcp 小游戏指南](https://github.com/jiawei686/wechat-dev-mcp/blob/main/docs/MINIGAME_GUIDE.md) | 描述 `Input.dispatchTouchEvent` 和触摸回调路径 | 基于开发者工具/已连接运行时，不能直接连接现有第三方游戏；触摸回调是合成路径，效果须另验 |
| [miniapp-cdp-mcp](https://github.com/zhizhuodemao/miniapp-cdp-mcp) | 可对接 PC 微信 CDP 运行时 | 前提仍是先用注入工具暴露 CDP，不会自行解决入口问题 |
| [wx-farm-control](https://github.com/244522645/wx-farm-control) | 展示 WMPF/CDP + 游戏执行上下文的自动化架构 | 另一款游戏的实现，不是 macOS 当前版本/当前游戏兼容证据 |
| [OpenAI driver reference](https://developers.openai.com/api/docs/guides/tools-computer-use-sdk-drivers) | SDK 提供驱动契约，由应用实现输入动作 | 不包含已验证微信后台输入驱动；文档桌面示例采用隔离 Linux guest，不满足当前微信窗口约束 |

## 下一步应验证的内容

1. 先进行离线兼容评估：固定上游提交、检查 269602 适配证据与权限要求；不对运行进程尝试旧偏移。
2. 若有受支持的附加方法，再单独明确附加/注入的具体改动和恢复方式。上游 [FAQ](https://github.com/evi0s/WMPFDebugger/blob/main/FAQ.zh.md) 提到 macOS 附加失败时重签名或关闭 SIP；这两项都没有执行，也不是本次“查找”的隐含授权。
3. 获取入口后首先只读确认 target、游戏身份和触控能力，再做一次历练列表滑动；需同时验证页面实际变化、物理光标、前台及键盘焦点。成功后才讨论生产迁移。

现阶段只有资料可行性，不是实测通过。原安装版与生产输入链保持原样。

## 离线兼容复核

- 读取固定提交的 `src/platform/darwin.ts`：它硬编码 `/Applications/WeChat.app`，本机实际为 `/Applications/微信.app`；照搬会先在版本读取处失败。应采用显式已验证 app 路径，不应靠改名或覆盖安装版解决。
- `frida/hook.js` 不是普通 CDP 客户端：它通过 `Interceptor.attach/replace` 改变加载参数、scene 条件与 CDP 过滤行为。需要分别评估加载时机和进程附加；不能把启动一个本地代理当成已连接当前游戏。
- 只读签名检查：WeChatAppEx 官方 Apple Mac OS Application Signing、TeamIdentifier `5A4RE8SF68`、runtime flag；声明 app-sandbox/allow-jit/inherit，没有 `get-task-allow`。SIP 查询为 enabled。这些说明不能假定普通 Frida 附加可行；本轮没有实际尝试附加，也没有据此声称附加必然失败。
- 对当前 framework 执行只读 `strings -a -t x`，找到了 `AppletIndexContainer::OnLoadStart`、`SendToClientFilter`、`devtools_message_filter_applet_webview.cc` 和 `WAPCAdapterAppIndex.js`。这是后续静态适配的搜索线索，**不是**已识别的函数地址、ARM64 偏移、结构体布局或兼容性证明。framework 为 universal binary，输出存在多个架构的同名字符串，不能直接把字符串文件偏移用于 Hook。

下一可行步骤是离线识别 ARM64 函数及参数布局并审阅，随后才可能形成具体可批准的附加实验；没有当前版本适配结果之前，旧配置不得用于 live。

## 同步研究真实 Codex Computer Use

本机实际客户端位于 `/Applications/ChatGPT.app`，其捆绑 `@oai/sky` 版本为 `0.7.8`。安装的原生服务位于 `/Users/paul/.codex/computer-use/Codex Computer Use.app`，版本 `26.1013.1001501`；`SkyComputerUseService` SHA-256 为 `f21c31c0ee5df419dbd165bf76ebd65c64d864c6fec5b6c6c3a23c42ff3d2e13`。

实际可读 JS 的调用链为 `drag.js` → app policy/approval → `MacComputerUseClient.performAction` → `MacNativePipeTransport` → 原生服务。请求只携带 app 与起止坐标；原生服务处理事件构造。transport 要求可信 nodeRepl 环境；研究中没有绕过控制层或直连私有 IPC。

只读符号检查确认原生服务存在 `SynthesizedEvent.mouseEvent(...inWindow:windowBounds:windowUsesFlippedCoordinates:)`、`notifyAppActivated`、窗口 key-focus 通知和 `send(to:pid:)`，以及 `CGEventAPI.postToPid` 包装。符号存在不证明特定 drag 分支实际使用它们，不能当完整源码。

协调者随后通过正常授权 CUA `game.drag([860,1600],[860,600])` 做一次受限列表拖动，并用目标 PID listen-only tap 抓取真实事件。前后截图均为历练列表顶部，**真实 Codex 路线也未产生可见滚动**。原始记录：[real-sky-drag-observer](2026-10-20-real-sky-drag-observer.json)。窗口为本轮验证的微信 `80645/141260`、bounds `(2,33,508,949)`；capture 是 8 个事件：move、primer down/up、实际 down、start/mid/end 三个 dragged、实际 up。

| 项目 | 本轮真实 Sky 记录 |
| --- | --- |
| 实际起止 CG global | `(432,833)→(432,333)` |
| NSEvent locationInWindow 回读 | `(432,149)→(432,649)`，不能视为目标窗口 top-left 局部坐标 |
| subtype raw7 | 所有事件为 3 |
| clickState raw1 | dragged 为 0，其余为 1 |
| eventNumber raw0 | 实际 down/up 同为 151；三次 dragged 同为 152；move 为 150；primer 为 1/2 |
| CG pressure | 8 个事件均为 1，包括 mouseUp |
| timestamp | 每个事件不同；它是事件内时间戳，观察器没有记录回调到达时间，不能据此推断实际投递间隔 |
| HID/combined button 状态 | 捕获样本均为 false |

操作前后独立 inspect 的物理光标位置不同，期间存在用户活动且未做连续光标采样，故本轮不声称 Sky 保持了物理光标不变。CG raw 字段数值属于观测，不给 opaque 字段杜撰语义。来源中 raw0 被称为 phase 的写法与公开字段 eventNumber 及真实捕获存在差别；后续必须按可证明语义解释。

这次直接捕获为“参考 Codex 实现”提供了真实对照，但不能把复刻同一失败序列当成已解决微信兼容问题。

## 269602 离线候选扫描结果

新增独立只读分析器 `scripts/zombie_wmpf_static_scan.py`，由 gpt-6-luna xhigh 编写；协调者审查并复跑 5 项 fixture 测试通过。测试覆盖 fat ARM64 slice 选择、负 ADRP/ADD 解码、寄存器不匹配，以及同路径/符号链接/硬链接输出不得覆盖输入文件。扫描器不加载 Frida、不连接 IPC、不访问运行进程。

[静态报告](2026-10-20-wmpf269602-static-candidates.json) 来自当前 framework，SHA-256 `c87a1e41727f063e4db1402ecdf75aabf6282aaf980e4e8a04fad4c4d67b8a8d`，协调者另用 shasum 核验一致。ARM64 slice 文件偏移 `212566016`、大小 `193444784`；`__TEXT` vmaddr 为 0。相邻 ADRP+ADD 识别到 OnLoadStart 4 个引用、SendToClientFilter 1 个引用、调试过滤器源码路径 14 个引用。没有 LC_FUNCTION_STARTS，报告因此不伪造函数入口。

另用系统 llvm-objdump 只读读取 compact-unwind，得到 SendToClientFilter 引用 `0x92f16d4` 所在覆盖范围候选 `0x92f1078..0x92f8198`；OnLoadStart 的 4 个引用落在不同 unwind 范围中。unwind 项可能合并相同编码范围，不能把范围起点当成可注入函数入口。一次 disassemble 范围参数未被 Mach-O 模式采用，协调者停止了该次子进程；没有继续全量反汇编，也没有改动任何微信文件。

当前仍缺：确证的函数入口/参数语义、269602 结构体字段布局、保留官方签名和 SIP 的附加可行性，以及既有游戏实例能否建立调试会话。上游 `fridaServer` 源码在检查版本配置前就 attach，不能直接运行它来做无副作用预检。以上静态候选不是可直接使用的 Hook 配置，更不是列表滑动通过证明。

## 待用户确认的附加能力探针

独立脚本 `scripts/zombie_wmpf_attach_probe.py` 已由 gpt-6-luna xhigh 编写，协调者审查并复跑 12 项离线测试通过。默认模式只验证显式 PID、真实可执行路径、启动时间、版本和二进制 SHA-256，不加载 Frida。协调者对当前 runtime `13398`、269602 的实际只读检查为 `preflight_ok`，见 [身份预检](2026-10-20-wmpf-attach-readonly-preflight.json)；`frida_import_attempted/attach_attempted` 均为 false。首次检查发现 C locale 导致中文路径被 ps 转义，已改用 UTF-8，并继续保留严格路径校验。

待确认动作：在隔离 Python 环境安装 PyPI 的 Frida，重新核验当前 PID 后，仅以 `--attach-once` 调用一次 local-device attach，取得 session 后立即在 finally 分离；不加载自定义 Hook，不连接 CDP，不读取游戏数据，不重启微信，不自动提权、重签或关闭 SIP。Frida [官方模式说明](https://frida.re/docs/modes/) 明确指出其 injected 模式会把代理共享库载入目标软件，因此此动作会改变运行中进程的状态，不能称为只读；运行时可能承载多个小程序，并非单个窗口边界。实际附加尚未执行，Frida 尚未安装。

该探针没有内部 attach 超时或强制清理保证；若调用异常、分离失败或进程状态变化，结果必须如实报告，不重试、不声称已恢复。即使 attach/detach 通过，也仅证明附加能力，不证明 CDP、触控或列表滑动可用。

## 已授权的单次附加结果

用户明确批准一次受限附加验证后，在 worktree 的 `.generated/frida-attach-venv` 安装 Frida **17.24.3**。pip 使用系统既有的 Aliyun PyPI 镜像；安装后对缓存 wheel 计算 SHA-256，与 PyPI 官方该版本元数据一致：`frida-17.24.3-cp37-abi3-macosx_11_0_arm64.whl`，46,643,033 字节，`767ebb154a896683b75e011e1134a08e8ec31ff6e8968dea8d15a18b37a25cac`。

重新核验 runtime PID `13398`、启动时间、路径、版本与摘要一致后，仅调用一次 `device.attach(13398)`。约一秒内返回失败：`unable to access process with pid 13398 from the current user account`。没有取得 session，因此没有可调用 detach 的会话；没有重试。原始记录：[单次附加](wmpf-attach-once-live.json)。报告的 `frida_agent_may_be_loaded=true` 是“已经尝试 attach”的保守标记，不是已加载代理的证据，也不证明进程内存完全未变。

后续只读检查确认 runtime 仍为同一 PID、官方签名/runtime flag 保留、SIP enabled；`DevToolsSecurity -status` 返回 developer mode disabled。这个错误不能单独区分具体的 task-port/调试授权/签名保护原因；未据此断言启用 Developer mode 即可解决。没有提权、修改 Developer Tools 授权、重签、关闭 SIP 或重启微信。CUA 画面复核被当前 Mac 锁屏阻止，因此未确认游戏画面健康；未尝试解锁或发送任何游戏输入。

结论：现有账号及当前保护配置下，本次运行时附加失败，WMPF 路线尚未形成可用控制通道。任何扩大调试访问或签名/系统保护变更都超出本次授权，不自动执行。完整后台拖动与全局迁移仍未通过。

### 官方附加权限边界复核

重新读取当前目标签名 entitlements，仅有 app-sandbox、allow-jit、inherit，没有 `com.apple.security.get-task-allow`。Apple [Debugging tool entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.debugger) 说明 debugger entitlement 并不能取得缺少目标调试授权、受保护进程的 task port。因此不能把打开 Developer mode、普通调试授权或再次解锁重试当成已证实的修复。

Frida [macOS 示例](https://frida.re/docs/examples/macos/) 和[故障排查](https://frida.re/docs/troubleshooting/) 也将 task-port 授权与签名/SIP 作为不同条件；其中改变系统 taskport 规则或 SIP 的建议会扩大系统调试访问，不属于已批准的单次 attach/detach。现阶段受支持附加路径缺少必要目标条件；保持当前目标及保护状态时，继续静态偏移扫描也不能解除这个访问阻塞。本轮没有再次 attach，没有变更权限或签名。

## 继续推进：离线重签完整性验证（2026-10-21）

只复制 `/Applications/微信.app` 至 worktree `.generated/wechat-signing-review.safi6H/WeChat-review.app`，没有启动副本。副本在修改前通过完整 strict/deep 签名验证，runtime 摘要与原安装一致。随后仅在副本执行上游 FAQ 所示的 runtime ad-hoc 重签命令，保留 identifier/entitlements/requirements。

实测结果：子 runtime 的签名变为 ad-hoc、TeamIdentifier 消失、runtime flag 被移除；子 app 的签名内容仍可验证，但不再满足保留的原 designated requirement。整个副本的 strict/deep 验证失败，报 `nested code is modified or invalid`，指向 WeChatAppEx.app。因此不能把上游单条命令作为可直接部署且不改变整包身份的修复。

实验后原安装仍通过 strict/deep 校验，runtime SHA-256 仍为 `70957141f4359aa4814a0c23160b5c8ef6b560337e043e0452157995ae023b70`；当前安装、进程、SIP 与系统权限均未修改。副本从未启动，也未进行新的 attach。

需要明确的后续边界：是否允许研究实际变更当前微信的签名身份并重启它。重启会关闭并重新建立当前窗口，会话及权限可用性仍须验证；若保持当前签名和当前会话不变，此重签路线不在允许范围。离线失败副本不是可交付安装包，不会直接替换当前安装。

### 等待范围答复时的只读身份核查

当前微信主 app 声明 `com.apple.application-identifier=5A4RE8SF68.com.tencent.xinWeChat`、TeamIdentifier `5A4RE8SF68` 以及同前缀的 application-group。主 app 与 runtime 的 designated requirements 均要求 Apple/腾讯签名链。Apple [App group container 文档](https://developer.apple.com/documentation/xcode/accessing-app-group-containers) 说明这种 Team-ID 前缀组会核对签名团队。因此不能简单地通过“把整包全部 ad-hoc 重签”修复 nested seal 并同时承诺原有容器/权限不受影响；原开发者签名身份无法由本地 ad-hoc 签名替代。

这不证明仅重签子 runtime 后一定无法启动，但缩小了可接受实验范围：主 app 的厂商身份和用户数据不得随意改写；任何子 runtime 实验均需可校验的原包备份、明确的会话重启许可，以及失败后恢复原包的步骤。本轮没有启动离线副本、改动当前安装、进行新 attach 或改变系统保护。

## 用户确定的后续边界（2026-10-21）

用户已答复：“保持当前签名和会话，仅继续非注入研究”。重签、重启和运行时附加路线关闭；此前一次 attach 授权已用完，不再重试，不更改 SIP、调试权限或当前微信安装。离线重签副本保持未启动状态，不作为交付包。

下一个候选仅检查当前游戏窗口的 Accessibility 能力：读取角色、有限深度的子节点、动作名称，以及辅助功能模式属性是否被声明。此次不调用动作，不写 AXManualAccessibility/AXEnhancedUserInterface，不切换焦点或发送输入。只有实际暴露出可用语义动作后，才评估后续验证；属性或动作名称本身不构成后台滚动成功。

补充只读核查：在当前 `/Applications/微信.app/Contents` 搜索 `*.sdef`、`*.scriptSuite`、`*.scriptTerminology` 和 AppleScript 命名资源，没有匹配项；Info.plist 中不存在 `NSAppleScriptEnabled`。这只说明没有发现这些标准脚本入口声明，不能证明所有私有控制入口都不存在；未发送 Apple Event 或执行 System Events 控制。

### AX 标准子树只读实测

`scripts/zombie_ax_capability_probe.m` 由 gpt-6-luna xhigh 编写，协调者审查、重新编译并复跑 5 项离线测试通过。实测唯一绑定当前微信 PID `80645`、window `141260`、bounds `(2,33,508,949)`，窗口未最小化且在屏幕上；[原始报告](2026-10-21-ax-capability-live.json)。

目标为 `AXWindow/AXStandardWindow`，`AXChildren` 数量查询成功且为 **0**；动作名称仅 `AXRaise`，没有滚动动作。读取未触及 32 节点/深度 3 限制，故并非被树预算截断。应用已声明 `AXEnhancedUserInterface`，读取值为 **true**；未声明 `AXManualAccessibility`，未尝试读取或设置未声明属性。探针没有执行任何动作，也没有写入 AX 属性。前后独立 inspect 均显示前台豆包 PID `44443`，光标 `(963.50390625,377.7109375)` 相同；这是两次采样，不是持续监控证明。

此结果不支持通过“开启增强辅助功能”解决问题，因为当前读取值已经为 true。标准 AXChildren 没有提供游戏内部的语义滚动入口；最后仅核查已声明的 `AXChildrenInNavigationOrder` 和一次绑定当前游戏的只读命中测试，避免遗漏不通过标准子树公开的元素。

### 导航树与运行时命中线索

补充探针经重新编译与 6 项聚焦测试通过后，对同一目标执行一次只读查询，见 [导航与命中记录](2026-10-21-ax-navigation-hit-live.json)。`AXChildrenInNavigationOrder` 已声明，数量查询成功且为 0。全局点 `(432,733)` 的 `AXUIElementCopyElementAtPosition` 返回成功，但元素 PID 为 **13398**、窗口 ID 为 **141259**，并非外层微信 PID `80645`、window `141260`；探针因此没有读取返回元素的树或内容，也没有执行动作。前后独立 inspect 的前台豆包 `44443` 与光标 `(539.10546875,893.89453125)` 一致。

随后只读 `ps` 确认 PID `13398` 的 PPID 为 `80645`，启动时间仍为 `Tue Oct 20 01:44:22 2026`，真实路径为当前安装的 WeChatAppEx；其 Info.plist bundle ID 为 `com.tencent.flue.WeChatAppEx`。这是当前游戏画面内可能存在独立运行时窗口的新线索，尚不能把它等同于可用输入接收者。下一步仅核验该命中元素与当前游戏窗口、runtime 路径及父子进程关系，符合后才读取受限 AX 能力；不会直接改投事件到新 PID，也不会恢复已关闭的附加路线。

首轮 runtime 归属核查在 [runtime-hit 记录](2026-10-21-ax-runtime-hit-live.json) 安全停止：命中与显式 `13398/141259` 相符，但标准 CG 窗口归属校验未得到唯一记录，返回 `runtime_window_metadata_not_unique`、`tree_read=false`。尚未读取命中元素树，不能把 AX window ID 未列入标准 CG 查询解释为已确认的可用输入窗口；下一项只读核查记录精确 CG 结果数量及 WindowServer owner lookup，输入安全门保持关闭。

### WindowServer 确认内嵌窗口归属

[只读 owner 复核](2026-10-21-ax-runtime-owner-live.json) 确认标准 CG 数组不是 NULL，但返回 0 条记录；SkyLight `SLSGetWindowOwner`、`SLSConnectionGetPID` 均成功，window `141259` 的 owner connection `1343359` 对应 runtime PID **13398**。与精确可执行路径、外层父进程 `80645`、两次一致的 AX 命中 PID/window 联合，允许此次只读检查命中元素的 AX 元数据。没有通过这种补充证据放开任何输入代码。

内部元素角色为 **AXScrollArea**，普通和导航子节点数均成功读取为 0，动作名列表为空。没有出现可直接调用的语义滚动动作。前后独立 inspect 的前台 WorkBuddy PID `81804` 与光标 `(1310.4140625,492.62890625)` 一致。这是新的窗口归属证据，不能推导“直接向 runtime 投递就一定成功”。后续先只读比较 AX 元素/所属窗口位置尺寸与 WindowServer bounds，再评估独立 runtime 输入 PoC；签名、会话和非注入边界继续保留。

[坐标只读记录](2026-10-21-ax-runtime-geometry-live.json) 进一步确认 runtime AXScrollArea 的 AXPosition `(2,33)`、AXSize `(508,949)` 与外层 bounds 相同；`SLSGetWindowBounds(141259)` 成功返回相同矩形。其 `AXWindow` 属性实际回指外层微信 `80645/141260`，因此该次严格“AXWindow 必须等于 runtime”检查未通过并未读取宿主的额外属性；回指身份本身成为内嵌关系的证据。所有坐标值保留原始来源，不仅凭数值一致就宣称任意私有 API 坐标语义通用。

据此准备独立 runtime 拖动 PoC：复用既有固定事件序列及前台/光标/物理按键保护，只将接收目标改为已验证的内部 runtime PID/window，并增加宿主回指、runtime 路径/祖先链、WindowServer owner/bounds 的复核。实际结果记录于下一节，未全局迁移。

### 直接 runtime 拖动实测：保护通过，列表未滚动

运行时代码由 gpt-6-luna xhigh 编写，仅修改独立 `zombie_cua_recipe_probe.m` 及对应测试，没有修改正式 helper/CLI/worker。协调者审查并重新编译通过；recipe 和 AX 探针共 16 项聚焦测试通过（8+8）。编译仅包含旧 helper 的 4 条弃用警告。默认无参数为离线 self-test；runtime 输入需要显式 `--execute runtime`。

一次实测命令：

```sh
/tmp/zombie_cua_recipe_probe --execute runtime currentWeChat 80645 141260 2 33 508 949 13398 141259
```

[原始投递与采样记录](2026-10-21-runtime-direct-drag-live.json) 显示首次绑定和预构造后复核均通过，17 个事件全部经 `SLEventPostToPid` 投递至 runtime `13398/141259`，固定路径 `(432,833)→(432,333)`。35 次采样的前台均为 Codex PID `55417`，光标精确保持 `(945.890625,681.1640625)`；HID/combined 左键状态均为 false，未触发安全释放或自动重试。原始报告沿用旧配方的 `field_0_phase` 键名，raw0 的公开语义仍是 eventNumber，不把它解释成已证明的拖动阶段字段。

执行前后 CUA 截图均为历练列表顶部（深渊挑战、深渊同行、寰球救援等），没有可见滚动；AX 树也未变化。没有领奖或启动战斗。此次没有运行目标 listen-only tap，因此不声称事件已被 runtime 消费；17 次投递不等于业务成功。

结论：新的内嵌 runtime 归属证据成立，但直接向该 runtime/window 复用完整后台拖动序列仍未通过业务验收，不能仅用“此前接收 PID 错误”解释全部失败。候选不接入正式路径，不重复无机制依据的字段变体；保留已安装版本、当前微信签名和会话，完整后台方案及全局迁移仍未完成。

### 运行时自己的 AX 模式与 Contents

继续区分宿主和运行时后，[只读 runtime flags/Contents 记录](2026-10-21-ax-runtime-flags-contents-live.json) 确认：runtime `13398` 的应用属性声明 `AXEnhancedUserInterface`，值为 **false**、isSettable 查询成功为 true；`AXManualAccessibility` 未声明。先前 true 值属于宿主微信 `80645`，不能代替 runtime 的状态。命中 AXScrollArea 已声明 `AXContents`，数量查询成功但为 **0**，并非遍历预算截断。该探针更新由 gpt-6-luna xhigh 编写，协调者重新编译并复跑 9 项聚焦测试通过。

未设置任何模式开关。Screenpipe 的一手 [issue #3884](https://github.com/screenpipe/screenpipe/issues/3884) 报告，在其 Chromium/Electron 测试中开启 AXEnhancedUserInterface 后，跨进程关闭会返回错误，可能需目标进程重启才能清除，还出现退出辅助客户端后的键盘重放；[issue #3789](https://github.com/screenpipe/screenpipe/issues/3789) 记录重复开启/遍历造成输入卡顿。它们不能证明当前微信一定具有同样行为，但足以否定“可设置就可保证无副作用恢复”的假设。用户当前明确保留会话且不重启，因此不把模式写入当成普通只读验证自动执行；目前没有由 AXContents 或已声明动作提供的语义滚动入口。

### 原生 AppKit/PID 对照候选

此前直接 runtime 的失败序列使用固定 trycua 原始事件与 `SLEventPostToPid`；当前候选仅补充现有生产点击所使用的 `CreateWindowMouseEvent`（AppKit NSEvent）与公开 `CGEventPostToPid` 到已确认 runtime 的对照，不逐个试探不透明字段。独立 recipe probe 复用同一严格 runtime resolver 和执行/采样循环，增加显式 `runtime-native` 模式。原生计划为 move/down/12 个 dragged/up，共 15 个事件；13 个释放事件全部预构造；每次投递及安全释放前公开设置当前单调时间戳，并核对严格递增。原始 17 事件分支保留自己的共享 field58 规则，原生分支不加载其 raw setter/post。

由 gpt-6-luna xhigh 编写，协调者重新编译并复跑 recipe 9 项、AX 9 项，共 **18 项聚焦测试通过**。没有修改正式 helper/CLI/worker 或安装包。编译仅有嵌入旧 helper 的 4 项弃用警告。真实原生对照尚未执行；前置检查时前台是微信 PID `80645`，不满足另一个应用保持前台的要求，不为测试主动切换用户焦点。

待实测命令（不得由文档自动运行）：

```sh
/tmp/zombie_cua_recipe_probe --execute runtime-native currentWeChat 80645 141260 2 33 508 949 13398 141259
```

### 用户回复可测后的当前窗口重绑定

用户回复“可测”后，协调者发现当前外层窗口已变为 `80645/144319`、bounds `(5,33,508,949)`，CUA 确认画面在首页。只用已验证的后台 click 进入基地和历练大厅，截图确认历练顶部；两次导航的前台均为 Codex `55417`、光标采样均为 `(569.53125,905.12890625)`，没有领奖或战斗。未重用旧窗口 ID。

[当前窗口命中记录](2026-10-21-native-new-window-binding.json) 在 onscreen=true 时捕获内嵌 runtime **10019/144318**，此后用户转入 Chrome 的其他桌面，[独立 inspect](2026-10-21-native-new-window-offspace.json) 记录同一外层窗口 `onscreen=false`、未最小化且仍能通过 focused/main 引用定位。

更新显式 ID 后执行一次原生候选，见 [原生候选记录](2026-10-21-runtime-native-live.json)：runtime 精确路径、父子链、WindowServer owner 和 `(5,33,508,949)` bounds 均通过；但固定起点 AX hit 返回外层微信 PID `80645`，window ID 查询错误 `-25201`，没有命中显式 runtime。执行器因 `fixed_drag_start_hit_did_not_match_explicit_runtime_identity` 在构造/投递前停止，**post_count=0、actual_route=none**。这不是原生拖动的业务失败，也不是已完成的有效对照。

下一步只读检查 runtime 自身的 focused element/window/main/window 引用及直接 runtime-app hit，寻找不依赖当前桌面坐标命中的同一窗口绑定证据；只接受显式 runtime PID/window 与宿主回指关系，不自动选择新目标，不放开原生输入安全门。

### 跨桌面 AX 引用补查：未找到可用替代

只读探针新增 `runtime-references`，由 gpt-6-luna xhigh 编写；host 绑定合并并去重 AXWindows/FocusedWindow/MainWindow，仍精确核验 window ID。协调者重新编译、复跑 **11 项 AX 聚焦测试通过**。该补充没有修改 runtime-native 输入 resolver。

[当前运行时引用记录](2026-10-21-native-runtime-references-live.json) 中宿主与 runtime 初始/复核身份均稳定，路径/祖先/WindowServer owner/bounds 通过。runtime 的 AXFocusedUIElement、AXFocusedWindow、AXMainWindow 均返回 `-25212`；AXWindows 数量成功读到 0。直接向 runtime app 做一次坐标命中返回 `AXMenuBar`，PID 为 `10019`，但 window ID 不可读 `-25201`，不符合显式窗口 `144318`。matching_reference_count=0、tree_read_count=0，未读取不匹配元素的几何或内部树，没有输入或模式写入。

因此没有取得可替代当前桌面 hit 的同等强度 AX 引用，原生拖动依然尚未形成有效实测。已请求用户将当前游戏与 Codex 放在同一桌面、游戏保持可见、回复后约 3 秒内不切桌面/全屏应用，以完成一次可见后台对照；不主动激活微信、提升窗口或切换用户桌面，不把离屏安全停止解释成原生拖动业务失败。

### 当前窗口的原生 runtime 有效对照：列表仍未滚动

后续独立 inspect 自然观察到 WorkBuddy PID `81804` 前台、当前游戏 `144319` onscreen=true 且未最小化；用户此前已经回复“可测”，因此无需为准备条件主动切换其焦点。协调者重新取得 CUA 截图，确认仍为历练顶部，立即执行一次：

```sh
/tmp/zombie_cua_recipe_probe --execute runtime-native currentWeChat 80645 144319 5 33 508 949 10019 144318
```

[原生同屏投递记录](2026-10-21-runtime-native-onscreen-live.json) 的严格宿主/runtime 绑定与复核通过；原生 NSEvent 构造的 15 个事件全部经公开 `CGEventPostToPid` 向 **10019/144318** 投递，包含 move、down、12 次 dragged、up。每个事件在发送前取得当前单调时间戳并严格递增。30 次采样的前台始终为 WorkBuddy `81804`，光标精确保持 `(602.734375,548.625)`，HID/combined 左键状态均为 false；安全释放 0、无重试、无全局 post/光标恢复/激活。

紧随其后的 CUA 截图仍为历练顶部（深渊挑战、深渊同行、寰球救援等），没有滚动，AX 树也未变。因此原生路径 **投递和保护条件通过，但业务验收失败**。本次未运行 runtime listen-only tap，不声称事件已被游戏消费，也不把返回码 0 当成游戏成功。

先前“同屏可测”配合请求已由当前实际条件和这次有效对照解决，不需用户再为同一个候选切换或重复回复。没有领奖或启动战斗。直接 runtime 的原始参考序列及原生 AppKit/PID 对照都未推动列表；不再无机制依据地追加字段或路由组合，不修改当前微信签名/会话/AX 模式，不迁移正式 CLI/worker 或安装版。完整后台方案仍未完成。

### 原生候选失败后的有界上游复核

重新搜索 WeChatAppEx/macOS 后台 drag、NSRemoteView/CGEventPostToPid、trycua 背景拖动，并核对上游当前 [macOS 能力说明](https://github.com/trycua/cua/blob/main/libs/cua-driver/rust/Skills/cua-driver/MACOS.md) 与[实测支持表](https://github.com/trycua/cua/blob/main/libs/cua-driver/docs/action-support.md)。本轮未找到在当前签名与会话条件下、已证明微信小程序后台列表拖动可用的新机制。

macOS 说明对背景 drag 明确保留控件限制：一些 Chromium/Electron 拖动依赖硬件按键状态，上游改经 app 内部 CDP/webContents 输入；无 inspector 时拒绝。支持表也将部分原生/WKWebView 背景 drag 列为明确拒绝，并非支持承诺。资料没有证明微信 runtime 提供可直接连接的 inspector，也没有授权重启、注入或强行启用调试入口；当前研究仍不能据此搭建可用 CDP 通道。

这支持继续保持“投递不等于控件接受”的判断，但不证明当前微信一定具有同一硬件状态根因。本地背景点击已成功，不能把所有 canvas/game 全部不支持 PID 的概括直接套用到本游戏。已试的宿主/内部 runtime、原始参考序列/原生 PID 路径均有失败证据；AX 当前没有可调用动作，模式变更又缺少保持会话且可靠恢复的保证。现阶段没有新的可安全实测候选，不重复现有候选、不请求相同的桌面准备。阻塞是缺少满足已确定边界的可用拖动控制通道，目标保持未完成。

### 用户提供两种 Codex Drag 解释后的复核与修正

重新核对本机 SkyComputerUseService，SHA-256 仍为 `f21c31c0ee5df419dbd165bf76ebd65c64d864c6fec5b6c6c3a23c42ff3d2e13`，与真实 Sky 抓取时相同。当前 nm/swift-demangle 确认 `ComputerUseAppController.click(...andDragTo...)`、`ApplicationUIElement.sendClick(...insideWebView...focusEnforcer...virtualCursor...)`、`SynthesizedEvent.click(...andDragTo...)`、`CGEventAPI.postToPid` 及 key-focus removed/returned 符号存在。符号只能证明这些接口存在，不能单独证明分支执行、固定事件数、focus 调用次序或浏览器 CDP fallback。

[既有真实 Sky tap](2026-10-20-real-sky-drag-observer.json) 的 8 个事件是 move、primer down/up，加 5 个核心事件：down@start、dragged@start、dragged@mid、dragged@end、up@end；核心 clickState 为 `1,0,0,0,1`，pressure 均为 1。三个 dragged 的起点/中点/终点与用户方案二吻合。这个事实来自运行记录，不是从符号表推断。只证明本次/本版本，不能宣称所有拖动恒定总共 5 个事件。起点零位移 dragged “必须用于速度基线”的原因仍未证明。

现有 `BuildNativeCuaRecipe` 为 15 事件、首次 dragged 已移动 1/12 距离，生产 NSEvent 构造器给 dragged 的 clickState=1、up pressure=0；`BuildCuaRecipe` 为 17 事件，首次 dragged 同样从 1/12 距离开始，dragged clickState=1。它们均不等于真实 Sky 的核心五事件组合。真实 Sky 工具曾对宿主 `80645/141260` 执行且未滚动，但“精确五事件组合 + 已确认内部 runtime receiver”尚未实测。

因此前述“没有新候选”的结论过宽：存在一个由本机真实事件记录支持、区别于已失败 15/17 事件序列的有界候选。下一项候选应明确复现起点 dragged、`1/0/0/0/1` clickState、原生事件时间戳/窗口路由，并严格绑定当前游戏及内部 runtime；保留全局焦点/光标/按键保护、预构造释放与零自动回退。不能只把已有序列从 12 个中间点改成 3 个，就宣称已复刻 Codex。此次仅核对与记录，未修改实现或发送游戏输入，未恢复注入/重签/重启路线。

另：工具层仍有 `drag`（本机 `@oai/sky` mac/drag.js 调用 policy `drag` 与 client.drag），内部复用 click+andDragTo 并不否认 drag 动作存在。OpenAI [公开集成示例](https://developers.openai.com/api/docs/guides/tools-computer-use-integration) 也定义独立 drag action/path；该公开 API 不能作为本机 Sky 私有实现细节的证明。
### 真实 Sky 八事件候选的离线验收与当前画面门槛

`runtime-sky-observed` 已由 gpt-6-luna xhigh 写入独立 recipe probe。协调者独立使用 `-Wall -Wextra` 编译成功；初审发现新增 eventNumber 成员导致旧配方初始化缺字段，由同一实现代理补中性 0 后重新编译，现仅剩 4 条既有废弃 API 警告。13 项聚焦测试通过，[离线报告](2026-10-21-sky-observed-offline.json) passed=true：8 个候选事件、5 个核心事件、零距离拖动仍保留、5 个预构造释放事件。测试直接对照既有真实 Sky 捕获的核心位置、类型、clickState、pressure、subtype 和 eventNumber，不把 trace 中的固定编号或人为 30ms/300ms 时序解释为通用协议。

本轮尚未发送该新候选。当前窗口从 `144319` 变为 `146550`，bounds 从 `(5,33,508,949)` 变为 `(3,33,508,949)`；旧身份的 runtime-hit 正确拒绝。CUA 观察两次超时后，改用 screenshot 技能只读截取新窗口（系统录屏权限预检已存在，未请求新权限），22:22 画面为“雾境迷宫”，不适合列表验收。已请求用户在当前微信回到历练大厅、与 Codex 同屏并点回 Codex。必须重新取得当前宿主/runtime 身份及实时列表截图后才允许一次新序列实测，不沿用旧窗口号。安装版、签名、会话和正式任务入口均未修改。

用户随后回复“可测”。22:29 的当前窗口截图确认历练顶部；只读 AX hit 重新发现并核验 runtime `10019/146549` 与宿主 `80645/146550`、bounds `(3,33,508,949)` 的关系。显式执行八事件候选后，[前台安全门记录](2026-10-21-sky-observed-live-gate.json) 显示微信仍为前台，`post_count=0`、`actual_route=none`，因此没有业务实测结果；未激活窗口、移动光标或全局投递。已请求用户保留列表可见并实际点回 Codex；不能把该零投递停止判作新序列业务失败。

### 真实 Sky 八事件 runtime 有效实测：保护通过，列表未移动

用户回复“Codex 已在前台”后，前台曾在截图与执行之间切回微信，[第一次复核](2026-10-21-sky-observed-onscreen-live.json) 仍为 0 投递。没有取消保护门。随后只读检查自然观察到 Codex PID `59961` 为前台、游戏 onscreen=true，22:32:05 取得历练顶部新截图，执行一次新八事件候选。

[有效记录](2026-10-21-sky-observed-onscreen-attempt2.json)：宿主 `80645/146550`、runtime `10019/146549`、bounds `(3,33,508,949)`，动态 owner connection `4395099`；8 个事件全部经 CGEventPostToPid 投递，类型为 `5/1/2/1/6/6/6/2`。17 次采样的前台始终 Codex `59961`，光标精确保持 `(564.93359375,748.8515625)`，HID/combined 左键均 false；无补发释放、无全局 post、无激活、无 warp、无自动重试。未运行目标 listen-only tap，不能声称游戏已经消费这些事件。

[发送前截图](2026-10-21-sky-observed-before.png)和[发送后截图](2026-10-21-sky-observed-after.png)仍显示相同的深渊挑战/深渊同行/寰球救援顶部位置，列表未移动。新候选已形成有效业务失败，不能再归因于缺少 origin dragged 或 dragged clickState 不符这两个已修正差异。保持当前签名/会话和安装版；不全局迁移。本次配合请求已经完成，不再要求用户为同一候选重复切换。

### 后续静态核对的版本边界

协调者重新只读核验 `/Users/paul/.codex/computer-use/Codex Computer Use.app/Contents/MacOS/SkyComputerUseService`：当前 SHA-256 为 `ef4f4dc20e64ee29027bf178f553c0c39b9cfa517a4cd39734510259f23c058a`，Info.plist 短版本 `26.1015.1001540`、build `1001540`；pgrep 观察服务 PID `60619` 使用该路径。文件版本已不同于旧抓取的 `26.1013.1001501` / `f21c31c0…`。后续符号和静态控制流结果必须注明来自新文件，不能把旧八事件捕获当作新版本运行轨迹，也不能仅据文件替换就声称已验证运行中每个分支的行为。没有重启服务或微信、调用私有 IPC、修改权限或输入。

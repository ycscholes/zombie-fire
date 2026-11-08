# Sky 应用激活分支：新的明确差异

当前文件版本 `26.1015.1001540`，SHA-256 `ef4f4dc20e64ee29027bf178f553c0c39b9cfa517a4cd39734510259f23c058a` 已重新核验。仅静态 LLDB 创建 target 并读取有指令数上限的片段；未 run/attach、连接私有服务、注入或操作桌面。

## 可复核的调用与事件构造

- `enforceActiveState`（`0x10074a264`）读取三项内部布尔状态。符号表中的 `applicationBelievesItIsActive` getter 位于 `0x1000e6ef8`，取 bit0；`applicationBelievesItHasFocus` getter 位于 `0x10021c824`，取 bit8；`applicationIsActive` getter 位于 `0x100749808`，取 bit16。同地址可能因优化存在其他符号别名，不能只按 LLDB 默认显示名解释。
- `0x10074a404` 读取保存的第一个状态字节，`0x10074a408` 在其为0时分支到 `0x10074a4d0`。日志分支完成后，`0x10074a724` **直接调用** `0x10074a7bc` helper，随后返回 `enforceActiveState` 的结束路径。
- 该 helper 的 `0x10074a90c` 设置 NSEvent type **13**、`0x10074a91c` 设置 subtype **1**。位置、modifier flags、timestamp、window number、context、data1/data2 为零。`0x10074a99c` 调用 `SynthesizedEvent.send(to:)`；该发送函数已单独证明更新时间戳并调用 `CGEventAPI.postToPid`。
- 本机 SDK `NSEvent.h` 将 type13 定义为 AppKitDefined，subtype1 为 ApplicationActivated，subtype2 为 ApplicationDeactivated。此前静态查得的 `deactivateFocusEnforcer` 使用13/2。

这比“相邻 helper 含类似代码”更强：已取得 `enforceActiveState` 到13/1构造 helper 的直接调用点。**该条件分支不经过原来21/Returned的路径**，不能把13/1→21/Returned虚构为每次固定串联。更不能据当前新版静态调用，回推旧版真实鼠标捕获已执行了这些通知。

`0x10074a7bc` 已是另一个函数起点，不应把一直到 `0x10074ab10` 的所有代码统称为 enforceActiveState 本体。前置 `0x100708f9c` 经 `0x10075403c` / `0x100749cd0` thunk 到 `0x1007535d4` 的回调仅调用 `swift_getAtKeyPath` 提取三布尔状态；它本身不是激活 API。

## 对现有候选的影响

已失败的八个鼠标事件 runtime 对照未显式发送13/1；尚未取得正投递的 Returned21→Deactivated13/2保护探针也没有覆盖这个分支。因此，应用“认为自己已激活”的通知是一个有直接静态机制依据、尚未验证的缺口；不是任意增加鼠标字段组合。

下一实现由 gpt-6-luna xhigh 准备独立显式 `runtime-app-activation`：仅13/1→13/2，不包含21或鼠标。复用原有严格宿主/runtime 身份与完整外部全局 AX 原引用，首次通知后采样，finally 在目标仍后台且身份有效时撤销；用户主动进入目标或 AX 未知时跳过并报告无法验证。先构造读回、离线状态机/异常退出/拒绝门测试，协调者审查后再决定当前游戏的一次保护实测。

目标层也需明确：[旧真实 Sky 捕获](2026-10-20-real-sky-drag-observer.json) 的 target_pid 为外层微信 `80645`、window `141260`，已验证的后台 click 同样使用宿主路由。AX canvas 所属 runtime 不等于已证明的 AppKit 输入入口。因此新 runner 还提供显式 `host-app-activation`，通知只投递 outerPID；首选该宿主层保护对照。runtime 模式只在调用者明确选择时使用，两者不自动切换或 fallback。无论选择哪层，完整宿主/runtime 双身份和全局 AX 保护均必须成立，结果报告 receiver_layer/PID/window，不能把一层结果解释为另一层成功。

该保护测试即便通过，仍需新的完整拖动候选产生真实列表位移，并验证用户同时操作其他应用，才满足全局迁移前提。保留安装版、微信签名与会话，不做生产入口切换。

## 实现及协调者复核

gpt-6-luna xhigh 已在四个独立研究文件中实现上述最小参数化：`zombie_cua_recipe_probe.m` 与其测试、`zombie_focus_notification_probe.m` 与其测试。旧 Returned/runtime 模式保留，新 host/runtime AppKit 模式明确选择 PID/window，报告 `receiver_layer` 与 `activated_post_called`；两种新模式只构造13/1→13/2，不添加21或鼠标，不自动 fallback。cleanup、完整全局 AX 引用、异常 post 事实记录和退出码沿用已审查的保护逻辑。

实现代理编译主探针仅有4条既有 Process Manager 弃用警告，独立工厂0警告。协调者检查 receiver selector、first-event factory、post 参数、finally cleanup 和 main 分派后独立运行 **30项聚焦测试全部通过**。[状态机离线报告](2026-10-23-app-activation-offline.json)及[四类通知实际构造读回](2026-10-23-notification-factories-offline.json)均零投递；包含Activated13/1真实往返、接收层选择、保护变化/异常/cleanup跳过与拒绝CLI。

当前实时 inspect 的前台为Chrome `46174`、窗口候选为空，因此协调者未启动显式 live，也未发送激活或失活通知。已请求用户让当前微信历练列表与普通Chrome同一桌面且游戏可见，回复后点回Chrome；候选已准备完成，游戏有效身份和前台焦点仍需本轮重新核验。安装版、正式helper/CLI/worker及微信签名/会话均未修改。

## 宿主两通知保护对照：已完成有效投递

用户回复“激活通知可测”后，重新只读匹配当前宿主 `80645/152401`、bounds `(7,33,508,949)`，内部 AX hit 指向 runtime `10019/152400`；[实时游戏截图](2026-10-23-host-app-activation-before.png)确认历练顶部。未沿用旧窗口号。执行：

```sh
/tmp/zombie_cua_recipe_probe --execute host-app-activation currentWeChat 80645 152401 7 33 508 949 10019 152400
```

[有效记录](2026-10-23-host-app-activation-live.json) 的 initial/preflight/cleanup 宿主-runtime身份通过，接收者明确为宿主 `80645/152401`；13/1与13/2两次 CGEventPostToPid 均调用，exit_status=0、cleanup_verified=true、research_stopped=false。5次样本的前台均为新的 Codex `22141`，光标精确保持 `(656.8359375,546.1640625)`，HID/combined 左键均false；完整global AX的app/window/element/window引用在通知前后保持相等。执行基线并非最初inspect看到的Chrome；新Codex进程的AX焦点本次可读，不能继续套用旧Codex `59961` 的无值结论。

[通知后截图](2026-10-23-host-app-activation-after.png)仍为历练顶部，没有领奖或战斗。该结果只证明两次通知post及样本保护条件/cleanup区间稳定，不证明目标处理了通知、成为key或恢复原状态，也不证明后台拖动可用。该配合请求已经完成，无需为同一两通知对照重复切换。

下一实现是显式 `host-activated-sky-drag`：实际使用的13/1、8鼠标事件和全部必要安全up、13/2须在任何post前构造完成；激活后通过原全局焦点保护才开始鼠标，每个post前后保持检查。鼠标停止/异常先同一有效目标对应位置up，再finally评估失活；总计数与通知/鼠标计数分开，不让通知成功掩盖拖动未执行。复用旧八事件builder与核心loop，明确宿主owner/connection，完整保留runtime绑定。先离线测试和协调者审查，未据本次通知成功全局迁移。

# 宿主激活通知与完整拖动实测

当前微信会话未重启、未改签名或注入。实测绑定宿主 `80645/152401`、runtime `10019/152400`，bounds `(7,33,508,949)`；即时截图为历练列表顶部。

独立命令 `host-activated-sky-drag` 实际按宿主 PID 投递 Activated、8 个观测型鼠标事件、Deactivated，共 10 次。26 个 global AX/身份/前台/光标/按键检查点均放行；30 次顶层采样的前台均为 Codex 22141，光标均为 `(595.70703125,300.953125)`，HID/combined 左键均为 false。cleanup 区间验证通过，无 safety-up 或 cleanup 跳过。

投递前后列表位置相同，深渊挑战、深渊同行、寰球救援等行仍在原位置。**业务失败，不进行全局迁移。** 该结论仅适用于本次具体序列和页面，不证明后台输入普遍不可行。

鼠标事件完成后，正常报告生成发生 `NSInvalidArgumentException`；异常路径保留了实际 8 个 mouse / 2 个 notification 计数并完成 cleanup，退出码为 1。因此本轮也不是完整探针成功。后续仅离线修复报告构造，不重复相同实机输入。

- [原始记录](2026-10-23-host-activated-sky-drag-live.json)
- [发送前截图](2026-10-23-host-activated-sky-drag-before.png)
- [发送后截图](2026-10-23-host-activated-sky-drag-after.png)

Root 在实测前重新编译并运行两组共 32 项测试，全部通过；编译仅有既有 4 条 Process Manager 弃用警告。这些离线检查未覆盖此次正常报告构造异常，需补充共享报告路径回归。

后续已查明报告异常为不可变字典经强转后写入字段，非事件投递异常。由同一 luna xhigh 实现的共享 `BuildCuaRecipeReport` 使用可变副本；离线 fixture 与 live 共用该函数，并以实际八事件构造结果和含两条通知的 route 验证。Root 重新编译及运行33项测试通过，[离线 self-test](2026-10-23-host-activated-sky-drag-offline.json) 零投递。未重跑 live，原始失败记录保持不变。

下一个只读核对方向是 Sky 的事件 tap 与系统焦点保护回调。当前二进制中，`startPreventingFocusStealing`（`0x10075427c`）跳往 `0x100759740`，初始化调用 `0x100754b80`；后者创建 `systemProcessNotificationTap`（对象偏移0x20）和 `viewBridgeKeyboardTap`（偏移0x28）。前者构造函数 `0x100754f24` 将 mask `0x200000` 写入 EventTap，并在 `0x100754fe8` 调用 `EventTap.startMonitoring`，回调入口 `0x100759f98`；后者构造函数 `0x1007544c0` 的回调入口为 `0x100759f64`。这些来自不运行/不附加的有界反汇编，只证明当前调用关系与常量，尚未恢复回调的语义，也不证明它们能解决微信拖动。

# 完整事件副本探针：离线实现检查点

2026-11-06，执行已确认的background-gesture-reassessment-design。当前worktree直接实施，无subagent，无安装/提交/签名更改。历史业务和窗口绑定dirty修改保留。

## 本轮实现

- 既有observer补cg_flags、nsevent_modifier_flags、state_sample_monotonic_ns。
- 原PID发送路径共用PostFreshEventToPid，在实际发送前刷新时间戳；PSN研究路径也刷新。预构造up/安全up不再使用早于drag的timestamp。只改变时间，未调整业务路径、坐标或flags。CLI当前单进程串行运行，刷新序列不作为并发线程API。
- 独立zombie_gesture_replay_probe.m：只监听当前绑定窗口的左键down/drag/up；复制CGEvent对象后再归档。聚焦单击可忽略，但不会把多个拖动拼接成一个样本。8秒、2048事件、32MiB序列化预算；超时、缺尾、丢弃、禁用tap、错窗/位置和时钟异常均拒绝回放。
- 使用公开CGEvent复制/序列化/还原API。解码全部事件并校验完整性后才进入实机；不改来源PID/UID、未知字段或可信标记。正常回放仅更新时间戳，按录制相对时间安排，逐事件记录真实post时间/迟到量。
- 当前诊断要求同屏可见的同一窗口，任何owner/PID/几何变化拒绝，不把离屏说成最小化。前后完整绑定校验，热路径只有只读会话/owner/单窗快照；若开销打乱节奏会报告timing_qualified=false，超过10ms截止预算即中止，不当作一次有效业务失败。
- capture/inspect/replay入口独立。capture不会自动回放；inspect不会查询窗口或投递。replay必须显式foreground或background，且同一录制每阶段排他创建attempt文件，失败不自动重试。
- 这两阶段是实体左键已释放的参考对照，实体按钮变化会停止并报告；这不是最终用户自由点击/拖选时的并发策略。最终并发验收仍需后续能力与业务门槛。
- 会话锁屏/未知/未登录时拒绝实机。唯一安全up在任何down之前预构造，并随已发送点更新；中断仅向仍可核验的同一目标松开，不能向全局或其他应用补发。目标无法核验则报告输入状态未知。

## 验证证据

- 时间戳桩回归和结构调用检查先红后绿，既有observer flags回归先以exit5失败后通过。
- 原生codec harness覆盖副本往返、真局部坐标/flags、完整性、丢包标记、绑定变化、坏编码、非单调时间、键盘混入、错误类型、聚焦单击忽略、锁屏门及末投递位置安全释放；未创建tap或post。
- 真实CLI对不完整录制返回零post，且不创建attempt文件。
- 最终相关169项通过，当前源码编译成功；4条已有ProcessManager弃用警告，无新增warning。
- 最后实机只读检查前台loginwindow598，windows=[]。用虚构绑定只验证锁屏拒绝分支，返回post_count0/input_post_called=false，未生成文件，未安装tap。

日志见gesture-replay-tests.log/build.log；源码及临时二进制SHA见gesture-replay-manifest.json。临时二进制路径/tmp/zombie-gesture-replay-20261106；后续恢复必须核对源码hash并重新构建，不能依赖过期/tmp产物。

## 未完成与恢复点

尚未进行真实完整对象采集、前台副本回放、后台副本回放或游戏业务验收。169项离线检查不证明列表会移动，也不证明可复制硬件信任属性。

已仅发送一次解锁/准备请求：“完整手势采样可做”。等待回复后重新inspect、截图核验当前窗口和列表余量，再启动capture，确认stderr的zombie-gesture-ready后通知用户做一次短向上拖动；不复用当前缺失窗的历史ID。若录制不完整，不自动重试；若完整，先inspect解码并查看真实前后图，再按设计决定一次foreground回放，成功后才进入background。

原安装和独立点击包保留，本轮没有打包或运行完整每日任务。

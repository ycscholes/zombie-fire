# 拖动窗口焦点单变量对照

2026-11-04，用户确认“拖动研究可测”。使用当前微信会话，不注入、不重签、不重启。

## 实际执行

- 临时候选仅将 DragWithOwnerField 的 PID-only Command 判断替换为已验证的 ClickNeedsCommandFlag；未修改生产拖动、已交付独立点击包。
- 微信聊天主窗为 key，游戏 ax_sources 仅 ax_windows；同 PID 91416，游戏窗口175838，bounds(5,34,508,949)。因此本次 flags=Command 与旧判断有区别。
- 一次向上拖动 global(399,834)→(399,334)，14次 PostToPid 调用。前后采样光标均(877.61328125,765.85546875)、前台均微信91416；两次采样不能证明整个过程无瞬态变化。
- 前图为历练列表顶部。后图列表仍在顶部，但出现“寰球征途装备宝箱”说明浮层。不是领奖、未启动战斗；出现了非预期点击式响应，不能称为拖动成功，也不能据此证明具体事件接收路径。

## 监听时序限制

监听 ready=3424428089587292ns，finished=3424436093631792ns。首个候选事件内嵌时间戳3424438191187625ns，晚于监听结束约2.10秒。监听 events=[] 无法解释目标是否收到事件；内嵌时间戳也不是实际派发或游戏处理时间。

根因是工具轮次之间的延迟超过固定8秒窗口。后续监听就绪、控制步骤、结果收集必须在同一执行流程内完成。先执行无输入自检验证调度，不自动重发拖动。

## 结论和后续

窗口焦点标志修正单独不足以恢复本页拖动；停用这个临时候选，不迁入生产。全局 pressedMouseButtons 依赖仍是静态证据支持的假设，不是已证明的唯一根因。下一步优先取得有效时窗内真实CGEventGetWindowLocation对比，不叠加猜测字段，不重复外部按住实验。

证据：同名前缀control.json、observer.json、before.png、after.png；只读调度检查见2026-11-04-observer-orchestration-readonly.json。

只读调度检查已完成：监听ready=true，离线self-test退出0，整个自检开始/结束均位于监听时窗内；未发送任何输入。此检查只证明调度时序，不证明tap能收到游戏输入。

## 后续离线坐标审计

`2026-11-04-window-coordinate-offline.json`：对当前构造器的down/type1、drag/type6、up/type2直接调用已验证CG getter。global(399,834)、bounds origin(5,34)，三个事件的CG窗口坐标均为(394,800)，NSEvent roundtrip前后不变；NSEvent读取值为(399,148)。因此不能由NSEvent roundtrip差值认定窗口坐标写入失败，也不应据此盲改翻转/偏移。

持久离线回归`test_native_mouse_coordinates_without_posting_events`使用虚构窗口/PID，仅验证当前构造器在三种事件中的窗口坐标保存与global坐标不变，不进行窗口发现或投递。与焦点策略harness共2项测试通过。此证据不证明游戏如何消费坐标，也不证明拖动修复。

已请求一次新增CG窗口坐标字段的真实拖动采样，仅被动监听，不重复外部按住实验。当前等待并监听有界时段，尚无新因果结论。

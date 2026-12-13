# 监听完整性与按键状态模型实验

2026-11-06，用户要求按计划继续研究，工作在background-input worktree。原目录、独立候选包未改；没有向微信发送输入、安装tap或切换焦点。本轮保留已有窗口绑定等dirty修改。

## 监听修复

历史样本103条mouseMoved消耗128限额，留下down+24drag、无up。先新增离线原生回调回归，在旧实现退出2（悬停洪流挤掉后续手势），再修改回调。

- mouseMoved最多保留32条，后续仅增加skipped_hover_records，不停止监听。
- 记录127条时，为up预留最后一条；中间事件丢弃并计入skipped_nonrelease_records及record_limit_reached，8秒时间上限保持。
- 回调始终返回原event，不拦截、重发或修改输入。达到上限的样本不能宣称完整轨迹；仅尽量保留释放，若up晚于8秒也不能保证采到。
- 原生harness在内存中驱动1000次hover后down/5drag/up，得到39条、968条hover丢弃、释放保留；1000drag压力样本保留128条（down+126drag+up），874条中间事件丢弃且明确标记截断。

测试：test_zombie_observer_gesture_budget.py与当前click/window-bound/coordinates harness共4项通过；当前test_zombie_background_input.py共55项通过。范围只证明诊断回调及现有聚焦模块，非完整业务验收或实机拖动成功。无需为此重打包已交付点击App。

## 独立模型对照

scripts/zombie_button_state_model_probe.m重建微信反汇编已确认的左键分支（globalLeft或event.type==down才置0x40），不是微信或完整Chromium源码。自建进程暂时替换自身pressedMouseButtons查询，向相同内存NSEvent提供mask0/1，finally恢复。无微信注入、无全局按键修改、无输入投递。

同一个type6 drag、modifierFlags0，在mask0时model left modifier0，mask1时64；down分支两种都64。passed=true，query_implementation_restored=true，详见button-state-model.json。

这验证重建模型中的状态依赖和“仅给drag类型仍不能补left bit”逻辑，不能确认当前微信renderer实际结果或唯一根因，也不能当作已有可用隔离输入入口。该替换不适用于当前微信的非注入约束。

## 下一步门槛

新的监听预算已可支持完整单手势采样；本轮未再消耗用户配合。现有真实25条坐标样本及原生8事件仍有效。若后续有新机制需要采样，使用修复后的源码构建临时helper，先ready后执行，并明确报告丢弃情况。

剩余关键仍是：在当前微信中提供renderer可接受的按下状态，同时不改变用户共享按键状态。没有可验证的新机制前，不重复字段/坐标/焦点候选，不迁移业务drag，不替换原安装。

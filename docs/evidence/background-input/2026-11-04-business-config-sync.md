# 2026-11-04 业务配置依赖同步

原目录只读，变更仅限worktree。同步前文件备份：/tmp/zombie-business-sync-before-20261104。同步最新data/coordinates.json、data/business_waits.json、zombie_actions.py、zombie_waits.py及等待配置测试；保留已验证background输入实现，不复制原目录全局CGEvent代码。worker构建新增两个JSON数据资源。

CLI resolve_action接入enabled拒绝，self-test缩放期望按当前配置计算，避免绑定旧reward_dismiss值。机械震荡默认坐标配置enabled=false，按原目录已存在的限制，在窗口准备前报告skipped；本次确认gate保留。现有机械震荡/worker编排测试显式启用测试入口，新增独立用例验证默认禁用时不准备窗口。新增坐标测试覆盖部分覆盖/未知ID/越界拒绝、冻结包默认文件、508×949缩放。

首次配置回归发现self-test仍硬编码旧坐标，已修复；加入禁用限制后3项原流程测试按默认禁用跳过而失败，改为明确可用入口fixture，不削弱生产限制。修正fixture中一次patch未导入错误后，最终全量297项通过，日志2026-11-04-config-sync-tests.log。

新worker从最终实现重建，冻结包self-test通过29命令/26任务、helper能力/inspect和4条模拟JSONL事件。两个JSON被显式打包；源码和冻结包均可启动。未重建完整.app、未签名本轮新worker、未安装、未修改旧助手配置、未执行新配置下真实每日任务。

这是业务依赖同步，不是三项业务目录合并完成。原目录auction/character/library的任务函数、CLI入口、worker目录、UI参数及对应测试仍待合并；未自动采用原目录推测式gate默认值，也未恢复全局输入。继续以TODO跟踪，拖动暂缓。

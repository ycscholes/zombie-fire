# 2026-11-04 三项任务CLI与单命令worker同步

仅修改worktree，原目录只读。同步前基线/tmp/zombie-task-cli-before-20261104。新增auction模块，复制原业务的藏书馆与角色合成函数，CLI兼容桥/handler/参数入口与worker中文目录接入；默认backend统一background，不复制原目录全局输入。首页位置准备函数复用共享perform_drag，拖动实机仍未通过，涉及首页位置滚动的任务不能因此标记实机完成。

复用现有购买函数保持原金币商品购买顺序，未进行任何真实购买/合成/领奖。未采用原目录已有推测式gate默认值，也未改变已有输入安全检查。新增函数和入口注释为中文。worker分类新增中文“角色”，保留shared backend迁移。catalog现在32命令/26每日任务，三项任务每日编排尚未合并。

测试包括三个CLI默认backend、mock-bounds离线预演无native调用、藏书馆与角色步骤顺序、竞拍准备/领奖/购买/返回顺序、首页位置共享拖动、worker目录backend与三命令dry_run_completed。全量302测试通过；UI模型9项及Vite构建通过。

首次worker修改误匹配DAILY_PHASE_COMMANDS后缀造成导入失败，已恢复阶段映射并精确修改_COMMANDS，源码catalog确认32/26后全量通过；失败构建的worker不能使用，最终构建/自检日志另存。未安装、未替换旧助手、未操作微信。

下一步把auction/library/character合入最新业务顺序、任务ID、from-task与worker/UI每日阶段，同步对应测试与冻结包自检；完整29任务业务尚未交付。

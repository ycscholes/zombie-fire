# 独立候选交付

用户明确选择保留现有版本、使用独立候选，未执行安装替换。只读DR比较通过，无installer调用。独立数据目录改动18项Rust测试通过，新.app重建和strict签名验证通过。

最终目录desktop/release/background-click-2026-11-04-independent；实际进程92804从该目录启动，UI已加载29任务、就绪、没有自动启动任务。数据目录为原app_data_dir/background-click，首次只复制config/coordinates/business_waits，后续不覆盖；不继承旧运行进度和日志。启动前及加载完成后，旧根目录4文件SHA256逐项不变，读取哈希基线/tmp/zombie-independent-legacy-before.json。旧安装与原源码均未覆盖。

后台点击helper与focus已实机验收版本未改，本次只改变桌面数据目录选择；该部分由文件隔离测试和实际启动验证覆盖。314 Python/18 Rust/11 UI、冻结worker32命令29任务自检与签名构建证据分别保存。独立候选保留运行供用户使用；此前临时验收恢复流程已完成，之后启动是按用户选用独立版的指令，不再退出候选恢复其新配置。

点击阶段已交付；原完整目标中的拖动/滚动按用户TODO要求延后，未标记整目标complete，也未宣称29项真实业务全部成功。

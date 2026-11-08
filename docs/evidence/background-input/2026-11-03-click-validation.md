# 2026-11-03 后台点击验收

用户要求把拖动放到TODO，优先确保点击正常。本轮只更新文档，未改实现、未使用subagent、未安装或提交。

## 当前窗口真实响应

重新inspect当前微信91416/175838，bounds(5,34,508,949)，Codex24208在前台。CUA截图核验初始为征途页。使用已有helper两次点击：

1. `python3 scripts/zombie_background_input.py click 91416 175838 260 943 5 34 508 949`，截图确认切到战斗页。见2026-11-03-click-battle.json。
2. 重新inspect及截图确认后，`python3 scripts/zombie_background_input.py click 91416 175838 430 943 5 34 508 949`，截图确认返回征途。见2026-11-03-click-journey.json。

两次各before/holding/after三个采样中，前台均为Codex24208；第一次光标恒为(133.1953125,437.75390625)，第二次恒为(873.79296875,887.94921875)，物理/合并左键状态均false。两次操作之间用户光标有移动，不能把整个测试期间称为静止；结论限于每次投递采样。没有连续AX焦点观测或并发按键压力测试。

## 业务CLI

随后用已有单命令入口分别执行`python3 scripts/zombie_click.py click battle_tab --backend background`、`python3 scripts/zombie_click.py click journey_tab --backend background`。两次自动重新绑定同一当前窗口，均exit0，且每次CUA截图分别确认战斗、征途页面。见同日期cli-click-battle.log与cli-click-journey.log。测试后停留征途页。没有开始游戏或主动领取奖励。

## 回归与边界

`python3 -m unittest scripts.test_zombie_click scripts.test_zombie_background_input`：146项通过，日志2026-11-03-click-tests.log。

已证明本轮当前微信会话的导航点击与业务CLI有效；不代表完整每日流程、并发物理按键或桌面安装版均已验收。拖动/滚动研究及恢复条件移至根目录TODO.md，停止此前悬停采样请求。保留原安装版本，不自动迁移全部任务。


## 全入口点击链路复核与打包

复核共享perform_click→_post_background_click→native click：CLI、任务与worker使用同一入口；旧Quartz/cliclick/System Events/helper接口明确拒绝；桌面旧backend配置迁移background。没有为本次验收新增平行点击实现。

全量回归首次因AX测试依赖不存在的/tmp旧二进制失败。修复test_zombie_ax_capability_probe.py，按现有探针测试模式从当前源码构建TemporaryDirectory二进制并自动清理，仅执行--self-test。再次全量unittest：288项通过。UI模型9项、release-config与Vite构建通过。

worker首次构建因PATH不含rustc在重命名阶段失败；加入已有~/.cargo/bin重建成功。对新冻结worker执行self-test，通过29命令/26每日任务目录、内置helper握手和只读inspect、4条模拟JSONL事件。该自检无真实业务输入，不替代单命令游戏证据。

Tauri release .app构建成功，产物位于desktop/src-tauri/target/release/bundle/macos/向僵尸开炮日常助手.app，22.21MiB。保留一条既有Rust dead_code警告。未运行稳定身份签名发布脚本、未安装到/Applications、未验证桌面包实时点击，因此这是待验收构建产物。正式安装版仍保留原状。

README与desktop说明已收紧证据范围，其他Space和拖动相关流程不再写成已验证。完整目标保持未完成：后续可继续点击业务及桌面包实机验收；拖动按用户要求延后。

## 签名与当前运行版本差异

后续只读核验发现正在运行PID40784来自原checkout的desktop/release包，资源仅有旧zombie_cgclick，UI为27任务且状态已停止；worktree新包目录为26任务。两者不是同一构建，不能把当前旧UI作为新包验收，也不能覆盖升级丢失原目录新增任务。

worktree新.app已使用既有固定本地身份签名，helper/worker/app均strict验证通过，见2026-11-03-app-sign.log。随后直接执行该已签名.app内worker的input-check，返回协议zombie-background-input/v1和inspect，见2026-11-03-signed-app-input-check.json；这是只读包内链路验证，没有发送鼠标事件。签名进展取代上文“未稳定签名”的历史状态，仍未安装。已询问用户是否暂时备份配置并切换新包做桌面实测再恢复旧助手，或保留旧助手仅验证包内输入。等待选择期间不关闭旧程序。

## 最新业务基线核验

原目录HEAD为05fd67a870d0f0327edd7e67e21a39013c44dc4e，worktree HEAD为其祖先d8196c3176746035d8b41f97d7d0476ca27f2c8c。原目录当前源码catalog只读运行得到32命令/29任务；新worker为29命令/26任务，缺少auction-king/character-synthesize/journey-library与对应三个每日任务。原运行包27任务是更早构建，不能代表当前源码。

以共同祖先和两份当前文件做/tmp三方合并预检：10个冲突文件、8个独立未跟踪文件需审查、7个新增文件、1个可自动合并文件，详见2026-11-03-business-sync-preview.json。未把预检结果应用到代码、未改原目录源码。交付前需同步三项业务和调用入口，不以较旧26任务包替换现有版本；具体工作列于TODO。旧的桌面临时切换选择不等于允许功能降级覆盖安装。

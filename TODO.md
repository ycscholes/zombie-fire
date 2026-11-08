# TODO

更新：2026-11-07。后台点击阶段已交付；用户选择保留旧版、使用独立候选，并已恢复完整后台拖动研究。完整目标尚未完成。

## 像素滚轮对照

- [x] 自有 WebKit 窗口的纵向和横向像素滚轮各完成 7 帧，真实网页位移各 72 像素。采样中左键释放，实体光标在目标窗外，微信保持前台。
- [x] 当前 Codex Computer Use 安装文件的滚轮构造调用使用像素单位。首页箭头实测用于收合左侧入口栏。
- [x] 历练纵向单次候选已通过编译、滚轮读回和凭据检查。锁屏时预检及发送均拦截，0 次投递。
- [x] 归档截图量化对照：实体左键拖动两个标题上移 865 像素，合成拖动五个标题位移 0。空白窗和不同页面均拒绝。
- [ ] 当前游戏窗离屏，窗口截图为空白。首页入口栏的展开恢复待可见画面复核。
- [ ] 确认当前微信历练列表的实体滚轮支持，复核页面后做一次定向实机对照。完整命令还需覆盖首页、历练、商店及日期栏的实际移动。
- [ ] 迁移前核对首页第 5 位。当前主目录映射为纵坐标 390 并直点，worktree 两处重复定义仍使用 246 并尝试两次拖动。按当前首页状态对齐后，只用确实需要滚动的入口验收滚轮。

[自有窗口实验结果](docs/evidence/background-input/2026-11-07-pixel-wheel/result.md) · [实机候选与锁屏验证](docs/evidence/background-input/2026-11-07-pixel-wheel/game-wheel-pilot.md)

## 最新研究：真实接收端对照（已完成）

- [x] 新建自有AppKit/NSSlider/WKWebView接收程序和独立发送器，仅允许同一runner的自有兄弟进程，不向微信投递。
- [x] 同一编译版本完成native/web×无/轻量/完整监听六组，每组51post，发送参考均合格；原生滑块三组均0.5→1。
- [x] 网页三组均收到真实down/move/up，isTrusted=true，但拖动期间buttons全部0；本地列表scrollTop仍0。无监听也复现，监听开销不是该对照中丢按键状态的必要条件。
- [x] 六组采样中Chrome始终前台，光标位置未变，全局按键参考释放；尚未做主动并发实体操作验收。
- [x] 当前微信Framework哈希与旧静态对象一致，文件反汇编复核全局按键转换链；18进程未见debug参数，现有自动化sessions=[]。没有附加、注入、访问私有IPC或重扫旧端口。
- [x] 全量Python352项通过；修复此前时间戳共享入口迁移遗留的两条旧源码断言，没有回退刷新时间戳行为。
- [ ] 当前游戏真实消费路径、可独立传递buttons/touch的合法外部入口仍未证实。未进行新游戏输入或全局迁移。仅有自有测试程序成功不能替代当前微信验收。

详见[真实接收端结果](docs/evidence/background-input/2026-11-07-real-receiver-result.md)。没有新入口证据时不重复字段排列、采样或游戏试投。

## 最新复评方案（已实施诊断，实机验证中）

用户要求保留原限制并复评遗漏。本轮发现up时间戳倒退、真实flags未记录、手势节奏/完整对象对照缺口；不再把按键状态模型当作已确认根因。[完整手势副本方案](docs/superpowers/specs/2026-11-06-background-gesture-reassessment-design.md)的诊断代码和完整采样已完成，尚无后台拖动业务成功。此前只允许寻找上游入口的收束不再作为唯一研究方向。

- [x] 取得一次完整、无截断的51事件实体手势，截图确认列表移动；不需要用户再录制相同动作。
- [x] 完整副本前台回放一次：51事件到达目标，列表未移动，实际节奏不合格，不能作为合格机制反证。
- [x] 将耗时身份查询移到只读监测线程，发送线程只读取有时效上限的快照，保留全部保护。
- [x] 用户确认游戏自行重开或异常；旧窗口失效，停止完整旧数据包回放。未发现近期系统崩溃报告，不能据此排除游戏内部重载或认定原因。
- [x] 新建事件生成器：只复用已知轨迹、节奏和鼠标属性，为当前窗口从头创建事件，不迁移旧来源或未知字段。当前169项离线测试通过。
- [x] 新生成器前台对照一次：51post/51目标接收，发送时序合格，列表未移动。接收callback有3处间隔偏差，不宣称renderer处理时序一致。该候选停止，不进入后台对照或生产。
- [ ] 找到有新证据支持、符合现有限制的机制后，再推进独立命令和并发验收；不重复旧数据包、相同字段排列或用户手动采样。当前尚无可交付的后台拖动能力。

详见[完整采样与实机检查点](docs/evidence/background-input/2026-11-06-gesture-live-result.md)。下文较早的焦点、坐标和按键状态结论是历史记录，以本节为当前执行入口。

## 已完成：后台点击交付

- [x] 单命令导航与业务CLI实机验证；修复同一微信内聊天窗聚焦、游戏窗后台的Command标志判断。
- [x] CLI、任务、worker与桌面点击入口统一background；32命令/29每日任务与原目录任务ID和顺序一致。
- [x] 最新坐标、等待、首页位置和牌海本次确认同步。旧三方合并预检已由逐文件同步替代，不再作为待办。
- [x] 314项Python、18项Rust、11项UI测试通过；冻结worker自检、完整包构建与稳定本地签名strict校验通过。
- [x] 最终桌面“日历礼包”实时命令完成，截图确认打开并返回首页；37次光标采样均在游戏外。此结果不等于完整每日流程或所有并发输入已验收。
- [x] 交付并启动`desktop/release/background-click-2026-11-04-independent/向僵尸开炮日常助手.app`；专用数据目录为app_data_dir/background-click，旧根目录4个配置/进度文件哈希不变，原安装未替换。无independent后缀的候选为历史产物。

证据：[最终桌面点击](docs/evidence/background-input/2026-11-04-final-desktop-click-acceptance.md)、[独立候选交付](docs/evidence/background-input/2026-11-04-independent-delivery.md)。

## 待完成：完整业务和并发验证

- [ ] 逐项实机验收其余点击业务，不把32命令/29任务目录完整或离线测试当作真实领奖/购买/合成成功。
- [ ] 视用户后续范围验证其他应用前台及并发实体按键条件；当前不承诺所有并发场景。

## 研究中：后台拖动与滚动

用户2026-11-04已明确恢复完整后台拖动研究，替代11月3日的暂缓要求。原悬停/按住采样仍不重复；当前执行完整手势复评方案，焦点标志候选保留为历史证据。

- [ ] 真实左键拖动可推动历练列表，原生/自建后台合成拖动仍无有效业务响应。不得将post成功写成拖动成功。
- [ ] 本地微信事件构造链读取全局pressedMouseButtons，可能解释点击有效而拖动失败，尚未证明唯一根因。监听ready后的外部按住对照无目标事件，没有因果结论，不重复同样用户配合。
- [x] CGEventGetWindowLocation真实游戏down/drag坐标对比完成：25条global-origin误差0，与合成器一致；128上限截断，未覆盖up，不证明完整手势。见[真实坐标对比](docs/evidence/background-input/2026-11-04-real-coordinate-result.md)。
- [ ] 拖动、滚动及并发输入真实验收后，再评估依赖它们的完整每日流程。保持当前微信签名和会话、非注入，不重启/重签微信。

研究依据：[历次实验](docs/evidence/background-input/2026-10-29-held-state-investigation.md)。此前TODO版本保留于[历史存档](docs/evidence/background-input/2026-11-04-todo-before-delivery-cleanup.md)。

研究结果：窗口焦点Command单变量候选已实测一次，列表未滚动并出现物品说明浮层；停止该候选，不迁入生产。监听提前结束，零事件不可作接收结论。监听调度及真实窗口坐标对比已补齐；下一步研究全局左键状态依赖。详见[实测记录](docs/evidence/background-input/2026-11-04-drag-window-focus-result.md)。

坐标审计：原生构造器down/drag/up离线回归通过，真实游戏down/drag窗口坐标也已对比，最大误差0。NSEvent转换值不能替代CG getter。真实样本被128条上限截断，尚无up，不据此要求重复手动拖动。

按键状态可行性：本机AppKit只读追踪确认pressedMouseButtons与combined-session查询同读scoreboard状态。私有sourceID不会自动改变此查询；WebKit的内部替换不能外用于当前微信。停止重复坐标/字段候选，后续只推进有新证据的运行时上游输入入口。见[可行性记录](docs/evidence/background-input/2026-11-04-button-state-feasibility.md)。

上游入口核验：当前18进程未见调试参数，AppEx/renderer无TCP监听；自动化MCP无会话；官方automator.connect明确面向开发者工具wsEndpoint，不能代替当前微信窗口。脚本/XPC元数据无已发现输入入口。见[入口核验](docs/evidence/background-input/2026-11-04-upstream-entry-result.md)。目前缺少可接入当前实例的上游入口，不再猜端口或内部IPC。

跨桌面点击：已实现并交付cross-space独立候选，其他桌面onscreen=false导航实测成功；待验收原生全屏切换过程及完整日常。AX不可用时最小化状态仍未知，不承诺始终识别。拖动/滚动未解决。见[实施与证据](docs/evidence/background-input/2026-11-04-cross-space-implementation.md)。

2026-11-06：监听悬停限32、总128预留释放位置、显式丢弃统计已修复并通过原生回调压力回归；独立进程按键查询对照验证了重建分支的状态依赖，尚非微信renderer因果验证。详见[本轮记录](docs/evidence/background-input/2026-11-06-observer-and-button-model.md)。完整后台拖动仍未实现。

2026-11-06早期离线检查点：发送前时间戳及flags记录修复、完整事件采集/序列化/定向副本回放诊断已实现，当时因锁屏尚未采集。该状态已被本页顶部的完整51事件采样及实机记录替代。此探针不是最终并发方案，未接业务/打包。早期日志见[实现检查点](docs/evidence/background-input/2026-11-06-gesture-replay-implementation.md)。

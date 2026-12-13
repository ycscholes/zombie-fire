# TODO

更新于 2026-12-13。后台点击与历练大厅双向拖动已实测通过。原安装保留，独立候选位于 desktop/release/pen-drag-calibrated-20261213。

## 当前结果

- [x] 12 月 13 日用校准候选包的 helper 在当前微信历练列表上拖。按下至释放期间，系统 HID 和前台 Codex 进程的只读事件流匹配到 11 条移动。16 次手势采样均为 Codex 前台，OCR 核验列表从顶部到底部。[并发移动](docs/evidence/background-input/2026-12-13-concurrent/trial5.json) · [静置回顶](docs/evidence/background-input/2026-12-13-concurrent/restore.json)
- [x] 签名包内 [worker 目录](docs/evidence/background-input/2026-12-13-concurrent/catalog.json) 有 36 条命令，全部只提供 background 后端，另有 33 个每日任务。打包自测现逐条检查后端和 helper 能力。未运行整套每日任务。

- [x] 当前微信游戏窗口 10654，Codex 保持前台。向宿主 PID 定向投递独立的数位板进入事件（24）、按下、12 段笔拖动、松开和独立离开事件（24）。之前仅设置 mouseMoved 子类型的版本在移动时提前触发返回。未使用注入、键盘或全局鼠标。
- [x] 先完成列表单次位移验证，再把共用 perform_drag 接到 drag-bound。窗口连接、位置和可见性需匹配，失败不回退。每轮 28 个采样，前台不变，光标位移 0，全局左键均释放。[下拖](docs/evidence/background-input/2026-12-13-pen-proxlist/down.json) · [共用入口上拖](docs/evidence/background-input/2026-12-13-pen-proxlist/up.json) · [签名包内 helper 回到列表顶部](docs/evidence/background-input/2026-12-13-pen-proxlist/packaged.json)
- [x] 历练大厅在右侧空白带拖动 480 点后仍差约 81 点到底。改用 (425,845) 到 (425,205)，并在自动滚动后识别底部固定区域的「元素试炼」，识别失败即停。实测共用 scroll_to_bottom 正常返回，28 次采样光标位移为 0。参见[完整滚动步骤](docs/evidence/background-input/2026-12-13-pen-proxlist/hall-final.json)。
- [x] 玩法商店标签横拖 200 点，[右拖](docs/evidence/background-input/2026-12-13-pen-proxlist/shop-right.png)显示终末危机，[左拖](docs/evidence/background-input/2026-12-13-pen-proxlist/shop-left.png)显示军团玩法。对应左右两轮的采样光标位移为 0，未触发购买。
- [ ] 另有带全局鼠标活动的试验，[首次横拖](docs/evidence/background-input/2026-12-13-pen-proxlist/shop-horizontal.json)和[恢复顶部](docs/evidence/background-input/2026-12-13-pen-proxlist/restore-top.json)画面变化正确，静置隔离验收失败。后者在游戏外 x≈828 处采到左键按下并松开，未追踪输入来源。已另行验证前台进程收到鼠标移动，完整实体点击及按住拖动尚无配对样本，其他列表与完整每日流程未验收。观察到列表有惯性，不能用轨迹长度推算最终卡片位置。滚轮路径未改动。
- [ ] 独立包沿用 11 月 18 日候选桌面壳，更新了 worker 和 helper，未启动桌面壳或替换安装版。

## 早期试验记录

- [x] 12 月 13 日双进程只读监听。投递至宿主时，宿主 16 条的事件类型和子类型全部与发送端一致，内嵌窗匹配 0 条；移动阶段已经返回基地。直接投递内嵌窗时，内嵌 4 条全部匹配、宿主 0 条，返回箭头及四标题保持原位。监听仅匹配目标窗口字段，不能观察应用内转发、DOM 或最终触点。见[宿主](docs/evidence/background-input/2026-12-13-paired-taps/observed.txt)与[内嵌](docs/evidence/background-input/2026-12-13-paired-embedded/observed.txt)。

- [x] 12 月 13 日在独立 Chrome 里使用当前微信的六个输入模块，模块哈希与 11 月画布对照一致。mouseMoved 的两组都没有 DOM pointermove。相同环境下数位板 leftMouseDragged 产生 16 次 touchmove、滚动 336 像素，普通左拖没有触摸移动。游戏内的同类数位板左拖此前提前触发返回，不能把浏览器结果外推到游戏。[移动](docs/evidence/background-input/2026-12-13-owned-move/trial/result.json) · [其他按钮拖动](docs/evidence/background-input/2026-12-13-owned-other-drag/trial2/result.json) · [左拖控制组](docs/evidence/background-input/2026-12-13-owned-left-control/trial/result.json)

- [x] 12 月 13 日同窗口数位板对照。静止按住 2.28 秒期间 28 帧均在历练，松开后前台切换，未采用终态。去掉零位移帧后，leftMouseDragged 移动中 3 帧均已回基地。换成 mouseMoved 后移动和终点保持共 10 帧仍在历练，松开后返回基地。但同构造上拖列表 350 点，四标题位移全部为 0。该按钮筛选只能排除提前触发，无法证明游戏处理了移动。列表试验的光标端点不同，未证明并发隔离。[静止](docs/evidence/background-input/2026-12-13-pen-hold/trial/timeline.json) · [直接拖动](docs/evidence/background-input/2026-12-13-pen-direct/trial/timeline.json) · [移动对照](docs/evidence/background-input/2026-12-13-pen-move/trial/timeline.json) · [列表位移](docs/evidence/background-input/2026-12-13-pen-list/trial/motion.json)

- [x] 12 月 13 日，微信宿主 10654 的 Command 数位板分阶段对照完成。以按下为零点，650 ms 发出原位 dragged，1300 ms 开始改变坐标，2280 ms 松手。原位事件前 7 帧为历练，原位事件后且开始改变坐标前 8 帧均为基地。Codex 前后处于前台，光标端点一致。内部触点状态未直接观测。后续候选应先验证移动阶段仍保持按住，再验收列表位移。[分阶段记录](docs/evidence/background-input/2026-12-13-pen-phases/run3/timeline.json) · [投递记录](docs/evidence/background-input/2026-12-13-pen-phases/run3/sender.json)

- [x] 11 月 19 日核对实体与前台重建的 51 个事件，窗口内坐标逐点重合。当前微信底栏从空白拖到返回箭头仍在历练，从箭头拖到空白则回到基地。延长按住时间后，开始移动前仍在历练，移动中已回到基地；同位置单独按住 1.8 秒时，直到松手才返回。该结果说明移动阶段可提前触发与释放相同的按钮效果；内部触点状态尚未直接观测。自有 Chrome 用连续定向按下代替移动，19 次投递产生 0 次 touchmove，未送入游戏。详见[轨迹](docs/evidence/background-input/2026-11-19-path-comparison/paths.jpg)、[分阶段拖动](docs/evidence/background-input/2026-11-19-path-comparison/back-to-blank-phases-v3/frames.json)、[静止按住](docs/evidence/background-input/2026-11-19-path-comparison/hold-control/frames.json)及[独立浏览器对照](docs/evidence/background-input/2026-11-19-owned-down-stream/one/mouse-summary.json)。

- [x] 已交付的普通后台点击在当前窗口同一位置 (87, 908) 成功从历练返回基地。WorkBuddy 保持前台，三次光标采样相同；全局左键采样为松、按、按，原因未定。与数位板试验的会话窗口号、事件字段及并发状态均有差别，不能归因为单个字段。[截图对照与读数](docs/evidence/background-input/2026-11-19-production-back-baseline/result.json)

- [x] 生产后台拖动新增松手前的窗口截图对照。单次向上拖动中，两帧的整个采集时段位于按下和松开之间（按下后 78–154 ms 和 191–277 ms），四个标题各自的最佳位移均为 0 像素。12 帧均未检出标题位移。帧间瞬态仍未知。[逐帧位移](docs/evidence/background-input/2026-11-19-in-gesture-frames/displacement.json)

- [x] 11 月 19 日在同一历练页面，用数位板事件单击返回箭头。向[内嵌窗口](docs/evidence/background-input/2026-11-19-embedded-back-control/game-trial-1/result.json)及[微信宿主](docs/evidence/background-input/2026-11-19-host-back-control/game-trial-1/result.json)各投递 4 个事件。两次均未返回，返回箭头及四个标题的图像差值全部为 0。尚无证据表明这条路径能触发游戏按钮，不能据此断言事件在哪一层丢失。

- [x] 11 月 19 日去掉 Command 的数位板候选已在当前微信内嵌窗口完成 21 个事件。发送前后豆包在前台，四个历练标题松手后均为 0 位移。按截图时段检索到 195 条微信相关系统日志（含 135 条 Renderer、30 条 WeApp），没有触点、指针、鼠标或丢弃的关键词记录。不能据此定位丢弃层；本候选不进入全局任务。[完整对照](docs/evidence/background-input/2026-11-19-pen-no-command/game-bounded-wait/result.json)

- [ ] 验收战场争霸时，单独核验弹窗列表末项已可见，再允许扫荡。当前实际调用在拖动 helper 返回后直接点击 battle_sweep_last，未读取位移或末项画面；日志中的 scrolled 不能作为滚动成功依据。参见 scripts/zombie_tasks/base.py 的 _run_battlefield_contest_subtask。

- [x] 用户已明确“放弃键盘控制方案，寻找新方案”，并确认实际在游戏里按过W。终止键盘映射研究及实体/前台W请求；旧实机CLI在缓存和UI准备前拒绝，历史代码和证据保留。
- [x] 只读核验宿主1067及其AX关联的内嵌1066；内嵌AXScrollArea无动作、值不可写，额外AX链接未提供入口。与10月21日已有结果一致，不把旧的直投普通鼠标方案包装成新方案。
- [x] 当前自动化连接器无会话、运行时无新调试监听。复核本地Codex Computer Use 1001874构造/定向投递代码，未发现能直接授权当前微信触控的公开新入口；未连接私有IPC。
- [x] 新发现：微信PointerBuilder仅对mouse类型检查buttons，非mouse分支按pointerdown/move/up维护触点。自有独立Chrome157实测普通鼠标流位移0，tablet子类型流位移336像素（预期336.5）、16次touchmove并完整释放；浏览器报告pointerType为空字符串，不宣称识别为标准pen。
- [x] 当前微信宿主1067完成一次新子类型流：21事件完整发送、Codex前台及光标采样相同、全局左键释放；四标题位移均0。此负结果与自有页面成功分别记录，不迁入生产。
- [x] 2026-11-18 当前宿主窗口1788关联内嵌窗口1787。向内嵌窗口定向投递21个数位板事件，四个列表标题位移均为0像素。停止此候选的实机重试。[实测结果](docs/evidence/background-input/2026-11-16-nonkeyboard/embedded-single-command-next/result.json)
- [ ] 通过可用的只读诊断寻找运行时接收或转换指针事件的证据。取得新证据后再评估候选。
- [x] 串成单命令：固定绑定只读等待、四标题当前页匹配、新鲜凭据、一次内嵌投递和双标题位移判定。5项图像行为检查通过；实机60秒只读等待以0输入结束，未创建投递凭据，内嵌业务验收仍未执行。[单命令](docs/evidence/background-input/2026-11-16-nonkeyboard/run_current_embedded_once.py) · [本次终态](docs/evidence/background-input/2026-11-16-nonkeyboard/embedded-single-command-1/verification-summary.json)
- [x] 等待日志发现同一窗口x从4变2。修复新命令开始阶段的只读位置选择，仅接受同PID/window/owner、相同尺寸和可见窗口；创建凭据后仍锁定几何。8项快照选择及3项零输入拒绝检查通过，5项图像回归仍通过。v2实机入口因明确session_unavailable以0输入停止，未重启60秒等待或执行内嵌试投。[当前准备包](docs/evidence/background-input/2026-11-16-nonkeyboard/embedded-prepared-v2/manifest.json)
- [ ] 新机制先取得当前窗口真实列表位移及鼠标/焦点独立性证据，再做双向、重复、主动并发与全局任务迁移。

[非鼠标指针研究与实测](docs/evidence/background-input/2026-11-16-nonkeyboard/result.md) · [当前实施方案](docs/superpowers/plans/2026-11-17-nonmouse-pointer-probe.md)

## 历史：微信原生方向映射（用户已终止）

- [x] 准备、受限长按、过程截图和原设置恢复已串成单命令；5项旧帧正反检查通过。两次十分钟等待均在进入准备阶段前结束，0新映射、0新W输入。[单命令记录与入口](docs/evidence/background-input/2026-11-16-direction-atomic/result.md)
- [x] 修复历史临时二进制已失效的问题：改为工作树内按源码哈希构建缓存，冷构建、热复用及缺失二进制后重建均通过，进入UI前先做零输入核验。
- [x] 本次发现微信已更换为PID493/窗口729/owner850691，停止旧195652等待且0输入；改为显式绑定贯穿截图、点击及恢复。5项路由/拒绝测试通过；缺失绑定及同名步骤重跑均在投递前拒绝。
- [x] 本日早前在窗口195652原生编辑器添加一个临时W/A/S/D方向映射；既有1、2、3、Tab保留。旧窗口194937由用户手动重开为195652，当时已重新查看，没有向失效旧窗补发输入。
- [x] 当前列表完成一次后台W按下/松开，要求按住240ms，Codex保持前台，实际2个按键投递、0个鼠标/全局投递。即时和稳定帧的四标题位移均0。光标在采样间变化，未采集鼠标移动来源，不把它直接当作主动并发验收。
- [x] 删除临时方向映射，保存退出并收起侧栏；原四按键和三个开关的七个局部核验差异全部0，整个设置区域差异0。
- [x] 同一新窗口后台键3对照成功打开世界频道，未输入或发送消息。该对照发生于额外导航之后，不能倒推W那次必然已被方向组件消费。
- [x] 查明点击映射同步发送触点，方向映射首次移动等待两次动画帧。原模块离线对照复现“先松手、后执行动画帧”只有start/end、没有move。尚未测得当前游戏后台RAF节奏，不能宣布这是实机根因。
- [x] 当前窗口729完成一次2.51秒后台W，231个保护样本均Chrome前台；约0.25、1.1、2.0秒过程帧及松开后帧四标题位移全部0。临时映射已删除，原七个值和完整设置区域差异均0。停止重复该长按，不把探针投递或区域动画当成拖动成功。[实测记录](docs/evidence/background-input/2026-11-16-direction-atomic/long-hold-background/result.md)
- [x] 用户已回到历练。实体W参考首轮准备停止后已恢复；第二轮等待两分钟没有形成游戏前台条件下的有效W样本，也已恢复。当前没有监听或本轮临时映射；已询问用户刚才是否实际操作，零有效样本不能判定方向映射无效。
- [x] 实体参考观测器只查询W及焦点，不发按键；已补未采纳W候选和等待阶段焦点记录。截图前最多1.5秒只读重检同一窗口，不补发点击；8项窗口/焦点/暂时枚举缺失测试和5项画面检查通过。
- [x] 已取消：实体W及后续前台定向W参考。用户确认已经操作过W，但要求放弃整个键盘路线，不再补采或重试。
- [x] 补齐已确认保存、设置面板关闭或侧栏尚未收起阶段的恢复代码；16项离线回归通过，含主流程原失败边界。待定投递、未知按住、缺少校准等仍停止，不声称所有中止都能自动恢复。[修复范围](docs/evidence/background-input/2026-11-16-direction-atomic/setup-recovery-fix.md)
- [x] 已取消：方向映射恢复分支的后续实机故障验收和键盘生命周期研究；保留离线修复与证据，不迁入正式业务。
- [ ] 单命令真实位移、双向/重复滑动、主动并发输入及依赖拖动的任务迁移仍待完成。

[本轮实测与恢复](docs/evidence/background-input/2026-11-16-native-direction/result.md) · [修订实施步骤](docs/superpowers/plans/2026-11-16-native-direction-frame-gate.md)

## 像素滚轮对照

- [x] 自有 WebKit 窗口的纵向和横向像素滚轮各完成 7 帧，真实网页位移各 72 像素。采样中左键释放，实体光标在目标窗外，微信保持前台。
- [x] 当前 Codex Computer Use 安装文件的滚轮构造调用使用像素单位。首页箭头实测用于收合左侧入口栏。
- [x] 历练纵向单次候选已通过编译、滚轮读回和凭据检查。锁屏时预检及发送均拦截，0 次投递。
- [x] 归档截图量化对照：实体左键拖动两个标题上移 865 像素，合成拖动五个标题位移 0。空白窗和不同页面均拒绝。
- [x] 2026-11-15 首次取得当前历练大厅窗口194412可见，Chrome保持前台。微信菜单栏只读遍历完成，已读范围未列出调试或触控控制项。
- [x] 取得标题栏“⋯”菜单真实截图，发现“用键盘鼠标玩游戏”入口。本轮汇总记录因复用输出目录未写入，菜单打开/关闭截图已单独保留。
- [x] 打开当前微信键鼠设置及编辑器，确认原有点击映射为1、2、3、Tab。查看问号时使视角控制开关关闭，随后已恢复开启；未启用视角模式，设置和侧栏均已关闭，窗口恢复原尺寸。[当前面板及实测记录](docs/evidence/background-input/2026-11-15-keyboard-controls/result.md)
- [x] 后台定向键3实机打开世界频道，随后关闭并返回历练列表；前后Codex保持前台、光标采样相同、全局键3及左键参考均释放。这是内部点击映射成功，尚非拖动或主动并发验收。
- [x] “键3按住+旧鼠标拖动”首轮因保护快照不合格只发送2个移动；临时调整只读轮询后，完成19个移动和2个按键，四个标题位移均0。完整负结果已记录，停止该组合，不迁入生产。
- [x] 临时请求窗口高度1800未实现；恢复并重新核验原尺寸508×949。未暴露更多列表项，不将AX setter成功当作布局改变。
- [x] 从当前安装包资源43102读到“方向按键”及Joystick实现，方向键可在微信内部生成addPointer、起点movePointer、方向movePointer、removePointer；该路径不调用requestPointerLock。原模块隔离执行的4项离线检查通过，不能替代游戏验收。
- [x] 11-16已执行原生方向映射的首次后台W对照并删除临时映射，未见列表位移；后续按本页当前入口补查帧顺序，不把投递成功当作业务成功。[早期步骤](docs/superpowers/plans/2026-11-15-native-direction-mapping.md)
- [ ] 11-07收合后的首页入口栏状态待当前画面核验。
- [x] 用户已于 2026-11-14 确认历练列表不能被实体滚轮和触控板两指推动。该页像素滚轮候选收束，未向游戏投递。其他页面的滚轮语义仍需各自核验。
- [ ] 内置方向映射取得当前列表实际位移后，再做重复短滑、双向动作、单命令与主动并发验收。[早期菜单栏检查](docs/evidence/background-input/2026-11-15-menu-inspection/result.md)
- [ ] 迁移前核对首页第 5 位。当前主目录映射为纵坐标 390 并直点，worktree 两处重复定义仍使用 246 并尝试两次拖动。按当前首页状态对齐后，只用确实需要滚动的入口验收滚轮。

[自有窗口实验结果](docs/evidence/background-input/2026-11-07-pixel-wheel/result.md) · [实机候选与锁屏验证](docs/evidence/background-input/2026-11-07-pixel-wheel/game-wheel-pilot.md)

## 2026-11-07真实接收端对照（历史记录）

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

- [x] 2026-11-19 根因闭环：Chromium `web_input_event_builders_mac.mm` 用 `[NSEvent pressedMouseButtons]` 决定 `kLeftButtonDown`，而该状态来自系统全局 HID 层；定向投递绕过 HID，`pointermove.buttons` 恒为 0，拖动被当作悬停丢弃。自建 Chromium 页面收到 14 个 isTrusted 事件、坐标跨越 183px、buttons 仍为 0，实证成立。详见[根因与六组变体实测](docs/evidence/background-input/2026-11-19-drag-button-state-root-cause.md)。用户 2026-11-19 明确否决 HID 方案（会抢鼠标），因此后台拖动在当前架构下不可实现，相关流程需另设计或标记为不可后台执行。
- [ ] 真实左键拖动可推动历练列表，原生/自建后台合成拖动仍无有效业务响应。不得将post成功写成拖动成功。验证判定已改为"路由完整 + 轨迹位移≥100px + 截图 OCR 业务文本"三者同时成立，见 `scripts/verify_pointer_isolation.py --expect-text`。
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

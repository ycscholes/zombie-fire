# 当前微信历练列表像素滚轮候选

2026-11-07（Asia/Shanghai）。候选只用于当前微信的单次诊断。 [自有窗口对照](result.md)

2026-11-14 当前结论更新。用户明确确认“已解锁，滚轮和两指不能推动列表”。历练页面不满足本候选的实体滚动前提，该页候选已收束，游戏投递为 0。下文的候选构造及待验证说明保留为历史研究记录。其他页面的滚轮支持需要各自验证。 [用户对照及会话检查](../2026-11-14-training-wheel-reference.json)

候选沿用纵向六个 −12 像素增量和一个零增量结束帧，并预构造一个零增量取消帧。离线读回分别记录 CG 阶段 `[1,2,2,2,2,2,4,8]` 与 AppKit 阶段 `[1,4,4,4,4,4,8,16]`。本机新建滚轮事件写入鼠标窗口字段 91/92 后读值仍为 0，248 字节序列化内容相同。候选因此只写入可读回的目标 PID、窗口字段 51/52 及全局和局部事件坐标。

本机编译通过，沿用旧探针的弃用及未使用函数警告共 9 条。通过 8 种凭据检查，包括缺少同页面实体滚动依据、时间过期或超前以及局部坐标越界。23:04 前后均观测到 loginwindow，游戏窗口清单为空。用不可匹配真实进程的合成凭据调用预检及发送入口，两次均返回 `session_locked_or_unavailable`、0 次投递，且未创建尝试记录。 [离线和锁屏原始记录](game-wheel-pilot-checks.json)

从 worktree 根目录编译和离线读回。

```sh
pilot_tmp=$(mktemp -d /tmp/zombie-game-wheel-pilot.XXXXXX)
clang -fobjc-arc -O2 -Wall -Wextra -I scripts \
  docs/evidence/background-input/2026-11-07-pixel-wheel/game_wheel_pilot.m \
  -framework AppKit -framework WebKit -framework ApplicationServices -o "$pilot_tmp/pilot"
"$pilot_tmp/pilot" offline
```

实机前先确认当前微信同一历练页面能被实体滚轮或触控板推动。确认有效后，在另一个应用前台时记录 `clock` 输出并检查当前窗口截图。操作者从可见历练列表选取有滚动余量的空白点，记录 `protocol=zombie-training-wheel/v1`、`scene=training_hall_list`、`physical_reference`（`wheel_visible_movement` 或 `trackpad_visible_movement`）、`scene_monotonic_ns`、当次 `binding`（`pid`、`window_id`、`owner_connection_id`、`x`、`y`、`width`、`height`）及以点为单位的 `local_point`。页面和实体移动由操作者核验，程序只检查凭据结构、30 秒时效及当前窗口绑定。

`preflight <receipt>` 仅读。实际验证命令为 `"$pilot_tmp/pilot" send "$receipt"`，一次调用保留一次同窗尝试。发送过程中检测锁屏、前台转回微信、离屏和窗口绑定变化，允许外部应用间正常切换。部分发送后，仅在同一后台目标仍可核验时补发零增量取消帧。前后以多个稳定列表地标的位移判定结果。当前微信尚未发送该候选，实际位移与用户并发操作待验收。

## 用存档截图复核列表位移

复核了两组相同尺寸的历练截图，图片哈希与原始实验记录一致。实体左键拖动前后，“寰球远征”和“寰球征途”各上移 865 个截图像素。新生成器前台合成拖动的五个可见标题均位移 0，标题区域的 RGB 值逐像素相同，尽管整图亮度平均绝对差为 0.7564。同尺寸的首页截图因固定锚点不匹配被拒绝，空白窗口截图因尺寸不同被拒绝。 [坐标、匹配得分和图片哈希](game-wheel-row-match.json)

单次滚轮试验将从新截图选取当前“玩法商店”和返回控件作固定锚点，并用仍在列表内的不同标题测量。计算灰度平均绝对差，固定锚点原位误差上限 6。标题在同一横坐标沿列表纵向搜索，最佳位置误差上限 8，且与至少相隔一个模板高度的次优位置误差差值至少 8。至少两个可信标题同向移动 3 像素以上、相互偏差不超过 1 像素才计为位移。模板亮度标准差至少为 20，尺寸、锚点或匹配依据不足时结果记为无法核验。历史坐标只用于本次归档对照。

上述结果验证了截图判据。实体左键对照使用的是拖动，实体滚轮或触控板在同一页面的支持仍待确认。

## 2026-11-14 恢复检查

当前源码与上一轮哈希相同，临时二进制已被清理，已从源码重新编译。当前系统的像素滚轮及阶段离线读回通过。预检仍因 `session_locked_or_unavailable` 拒绝，投递计数为 0。微信进程仍运行，当前可见窗口清单为空；当前游戏页面和窗口绑定需解锁后重新识别。 [当次原始记录](../2026-11-14-resume.json)

本机 Computer Use 已更新到 26.1105.1001874。文件只读对比了上一轮保存的滚轮函数前 145 条指令，其中 123 条相同，其余 22 条差异涉及符号地址或数据引用。该片段中的像素单位参数、事件构造和坐标变换调用仍与旧记录匹配。这次文件检查没有给出新的游戏输入入口，拖动实机结果仍沿用已记录的待解决状态。

公开的 OpenAI Docs 描述了桌面界面的访问及 macOS 权限要求，集成示例由宿主提供实际执行环境。这两页未给出可替代当前微信输入链的接口。现有小程序自动化会话清单为空。后续仍需当前同页面的实体滚轮或触控板参考，随后才执行单次后台候选。 [桌面操作说明](https://developers.openai.com/training/walkthroughs/using-your-computer-and-browser) · [集成示例](https://developers.openai.com/api/docs/guides/tools-computer-use-integration)

收到用户的实体对照后，独立读取控制台账户和 CGSession 会话。进程与控制台 UID 均为 501，on-console 和 login-done 为 true，screen-is-locked 为 true。当前 helper 仍报告 loginwindow，可见游戏窗清单为空，CUA 状态读取超时。用户此前已解锁的反馈与这次系统采样分开记录。尚无当前可见页面可供新输入。

历练页面的后续现场检查转为可见窗口的内置控制菜单及可点击导航入口。若取得可连接当前实例、能独立表达按住或触控状态的入口，再做独立命令及并发验收。已有合格前台拖动仍未移动列表，普通事件字段排列及旧数据包回放继续保持收束。

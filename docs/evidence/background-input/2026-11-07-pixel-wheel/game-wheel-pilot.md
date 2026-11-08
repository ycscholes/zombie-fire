# 当前微信历练列表像素滚轮候选

2026-11-07（Asia/Shanghai）。候选只用于当前微信的单次诊断。 [自有窗口对照](result.md)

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

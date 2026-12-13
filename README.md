# zombie-fire-daily

`scripts/zombie_click.py` is the only CLI entry point. Shared safety, window,
scaling, shared input pacing, and click-backend code lives in
`scripts/zombie_common.py`; the editable default coordinate map lives in
`data/coordinates.json`, and task business waits live in
`data/business_waits.json` and load through `scripts/zombie_waits.py`. The
desktop App copies these files into its user data directory and each worker
run loads the current copies. Tab workflows live under `scripts/zombie_tasks/`
(`patrol`, `battle_pass`, `armed`, `mimic`, `home`,
`legion`, `journey`, `base`, and the `daily` orchestrator). The entry point keeps
compatibility re-exports.

Use `--mock-bounds ... --dry-run` for planning output only: mock runs do not
focus windows, click, or prove that a reward was received.

On macOS, live commands address the unique open, non-minimized game window by
process and window ID. Dragging requires a visible game window on the current Space. Input does not
activate it or move the global pointer. A missing window, ambiguous match, or
unavailable `CGEventSetWindowLocation` system capability stops live input.

## 近期更新（截至 2026-12-10）

- 日常流程在完整巡逻后加入无敌幸运星和竞拍之王，在邮件后执行两局首页精英战斗，最后执行角色一键合成。精英两局合计消耗 10 点体力。
- 军团流程在商店后加入两轮荣耀战场高级战场挑战，挑战一次兽巢围猎并返回军团页，最后领取征途礼物。任务入口和续跑参数见[脚本说明](scripts/README.md)。
- 通用领奖弹窗先展开、再关闭。商城特惠礼包的免费金币领取前会识别同一卡片上的「金币」和「免费」。桌面端按命令显示业务等待，并在每日任务列表刷新时保留滚动位置。详见[桌面使用说明](desktop/README.md)。
- 雾境迷宫攻略收录了 12 月 8 日的三层首领通关、1800 分宝箱领取和返回战斗页的实战记录。详见[闯关技能的雾境迷宫章节](.agents/skills/zombie-fire-stage-clear/SKILL.md#雾境迷宫)。

以上汇总涵盖近期提交和当前工作区中的实现。已安装桌面 App 的功能以其打包版本为准。

## 桌面 App

`desktop/` 使用 Tauri + Python sidecar。中文面板提供单条命令、每日任务增删、启用/禁用、指定起点、日志和停止功能。macOS 实时任务向唯一识别的后台游戏窗口发送输入，不抢前台、不移动全局鼠标；点击已在同屏后台窗口验证；其他 Space 尚未验收，窗口须打开、未最小化且目标唯一。首版交付 macOS，Windows 自动化后端后续独立适配；详见 [桌面构建与使用说明](desktop/README.md)。

每日计划以 Tab → 模块 → 任务展示，同时保持 `DAILY_TASK_IDS` 的执行顺序。单条命令与对应日常阶段共享同一份已保存参数；App 表单默认与 CLI 的显式 gate 安全规则分别见桌面说明和 `SKILL.md`。

```sh
cd desktop
npm run setup:signing    # 首次设置本机签名身份
npm run upgrade:macos    # 构建、签名并安装到 /Applications
```

项目代码编写与协作约定见 [AGENTS.md](AGENTS.md)。

2026-12-13 后台输入验收已覆盖微信导航点击、历练大厅到底识别和玩法商店横向拖动。任务共用的 `perform_drag` 使用 `drag-bound`，仅支持当前桌面可见且已绑定的游戏窗口。已观察到游戏拖动期间前台进程仍收到鼠标移动。其他列表、实体鼠标并发点击和完整每日流程仍待实测，详见 [TODO](TODO.md)。

仅在 508 × 949 的历练大厅列表顶部、右侧路径确认为空白时，可执行以下单次上拖验证。它会实际移动列表，并检查前台、光标、全局左键和列表标题位置。

```bash
python3 scripts/verify_pointer_isolation.py --local --drag 425,845,425,205 --verify-hall-scroll
```


### 并发移动验收

在 508 × 949 的历练首屏、其他应用保持前台时使用。单次命令最多等待约 10 秒，观察到前台鼠标活动且页面符合条件时才向游戏上拖一次。末屏可改用 `down`。请保持右侧拖动路径为空白。日常任务不启动监听器。

```bash
mkdir -p .generated
clang -Wall -fobjc-arc -O2 scripts/zombie_pointer_overlap.m -framework AppKit -framework ApplicationServices -o .generated/zombie_pointer_overlap
python3 scripts/verify_pointer_overlap.py up
```

监听器仅比较系统 HID 和前台进程鼠标流。两层时间统一为纳秒后，要求相差不超过 3 毫秒，事件类型、事件号和移动量一致，每条仅匹配一次。仅统计游戏按下至松开之间的匹配。通过条件包括前台稳定、完整游戏拖动、两端标题位置正确，以及同期至少 3 条移动、2 条滚轮事件或一次完整左键按下与松开。报告按类型列出数量。移动样本只能证明前台进程收到了移动，无法据此判断点击或具体控件响应。

# zombie-fire-daily

`scripts/zombie_click.py` is the only CLI entry point. Shared safety, window,
scaling, shared input pacing, and click-backend code lives in
`scripts/zombie_common.py`; the editable default coordinate map lives in
`data/coordinates.json`, and task business waits live in
`data/business_waits.json` and load through `scripts/zombie_waits.py`. The
desktop App copies these files into its user data directory and each worker
run loads the current copies. Tab workflows live under `scripts/zombie_tasks/`
(`patrol`, `battle_pass`, `armed`, `mimic`, `home`,
`legion`, `journey`, `base`, and twelve-phase `daily`). The entry point keeps
compatibility re-exports.

Use `--mock-bounds ... --dry-run` for planning output only: mock runs do not
focus windows, click, or prove that a reward was received.

On macOS, live commands address the unique open, non-minimized game window by
process and window ID. The game may sit on another Space; input does not
activate it or move the global pointer. A missing window, ambiguous match, or
unavailable `CGEventSetWindowLocation` system capability stops live input.

## 桌面 App

`desktop/` 使用 Tauri + Python sidecar。中文面板提供单条命令、每日任务增删、启用/禁用、指定起点、日志和停止功能。macOS 实时任务向唯一识别的后台游戏窗口发送输入，不抢前台、不移动全局鼠标；点击已在同屏后台窗口验证；其他 Space 尚未验收，窗口须打开、未最小化且目标唯一。首版交付 macOS，Windows 自动化后端后续独立适配；详见 [桌面构建与使用说明](desktop/README.md)。

每日计划以 Tab → 模块 → 任务展示，同时保持 `DAILY_TASK_IDS` 的执行顺序。单条命令与对应日常阶段共享同一份已保存参数；App 表单默认与 CLI 的显式 gate 安全规则分别见桌面说明和 `SKILL.md`。

```sh
cd desktop
npm run setup:signing    # 首次设置本机签名身份
npm run upgrade:macos    # 构建、签名并安装到 /Applications
```

项目代码编写遵循 `AGENTS.md`：使用 `gpt-6-luna`，推理强度 `xhigh`。


2026-11-03 点击验收：当前微信导航点击及业务 CLI 往返成功，helper 采样期间前台和鼠标位置保持不变；不代表完整每日流程已通过。拖动/滚动研究暂缓，见 [TODO](TODO.md)。依赖拖动/滚动的步骤仍未验收，不应据此宣称完整后台运行。

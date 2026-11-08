# Real Receiver Implementation Plan

> **For agentic workers:** Use superpowers:executing-plans directly, per current AGENTS.md; no subagents or commits.

**Goal:** 取得真实原生控件/网页接收证据和三种监听方式的对照。

**Architecture:** Native receiver + sibling native sender, Python standard-library runner. Current gesture codec reused for decoding/fresh reconstruction only. Private temporary app/directory per experiment; fresh receiver per trial.

**Tech Stack:** Objective-C/AppKit/WebKit/CoreGraphics, Python unittest.

**Spec:** docs/superpowers/specs/2026-11-07-real-receiver-design.md

## Global Constraints

当前代理、现有worktree；不向微信输入，不注入/附加/改签/重启，不全局post/warp/activate。原版和点击包不变。用户“继续下一步”已授权本方案执行，不重复审批。Context7工具未提供；接口按当前本地SDK和Apple官方资料核验。

## Review Focus

- 任意PID或伪造ready不能授权输入：原生校验兄弟进程/executable/nonce/CG窗口。
- 事件到tap不等于控件/网页处理：报告独立呈现各层。
- 测试窗口不能成为全局key/main或前台：非激活panel及全程只读前台采样。
- 漏up或发送超时：预构造当前点安全up，只发仍可确认的自有目标。
- 网页就绪或退出超时：有界结束、只清理自有子进程、保留失败记录。

## Task 1: Receiver and contracts

Files: scripts/zombie_receiver_probe.m, scripts/zombie_receiver_probe.html, scripts/test_zombie_receiver_probe.py.

- [x] 写原生轨迹/身份拒绝及报告分层回归，先观察RED。
- [x] 实现receiver/send/check CLI角色；NSSlider实际动作和WK本地页真实鼠标事件；新增函数/入口有中文注释。
- [x] 原生harness无tap/post运行，错误ready CLI零投递；观察GREEN。

## Task 2: Run and analyze

Files: scripts/zombie_receiver_probe.py; evidence prefix2026-11-07-real-receiver.

- [x] Python runner构建临时app并运行native/web×none/light/full，每次新进程；排他写证据，不重试。
- [x] 核对真实接收与位移、tap/AppKit两层时钟及前台/实体输入参考；任何失败如实保留。
- [x] 运行项目Python unittest发现命令，保存日志；自审新增代码/身份边界。仅根据新证据决定后续微信只读研究，不自动重放游戏。
- [x] 更新TODO/实验报告和ledger，保留原安装和独立点击包。

结果：真实NSSlider三组均移动，WebKit三组收到真实DOM事件但buttons0。当前微信消费链仍待实际证实，没有合法外部入口的新证据，不进入游戏验收/迁移。

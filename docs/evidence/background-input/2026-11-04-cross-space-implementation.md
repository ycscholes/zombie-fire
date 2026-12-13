# 跨桌面绑定校验候选交付

用户明确按建议实施。当前worktree代码变更：首次严格AX识别时附带只读owner连接；GameWindowTarget保存owner；后续check-bound读所有桌面CG窗口，验证初始PID/windowID/owner连接、唯一游戏标题、位置尺寸；click-bound在实际投递前再次校验。无初始owner的旧helper/模拟目标保留原严格路由，不静默降级新能力。AX不是必需发现入口，能读到明确最小化则拒绝；不能读取时输出minimized_known=false,minimized=null。离屏并不证明最小化，因此不伪造false，也不能保证未知时检测到最小化。

身份连接/标题/几何失败即停止，不自动绑新窗、不使用缓存坐标跳过校验、不重放点击。owner连接变化防止微信重启后继续使用旧绑定。仍有窗口验证与投递之间普通TOCTOU限制，不声称原子事务。

测试：新原生纯快照harness覆盖离屏允许、错PID/ID/几何/重复同名/无标题拒绝；Python测试覆盖绑定只读路由及owner变化拒绝。聚焦58项和全部scripts测试320项通过（重叠，不能相加）。冻结worker self-test通过32 commands/29 daily tasks，包含新helper能力/inspect。构建期间PATH缺少Rust通过显式HOME/.cargo/bin修正，未改系统环境或原安装。旧日志缺失字段的14:11异常不声称已精确复现。

实机：2026-11-04 14:48，PID91416/window175838，owner4598195，bounds(2,33,508,949)。前后inspect Chrome40493前台、游戏onscreen=false。按当前军团页截图/已有battle_tab坐标(250,900)，通过真实Python session prepare/preflight/click-bound仅点导航一次。截图由军团页变为战斗首页，未启动战斗或领奖。前后光标(835.48046875,617.05078125)→(845.58203125,615.9921875)，均在游戏外；用户可活动，不称全程光标静止。初始与结束前台相同不排除瞬态切换。

截图以window-id获取，离屏画面可用且有业务变化，非只看helper posted。没有在这次点击同时记录Chrome AXFullScreen，因此只证明其他桌面离屏点击；随后只读AXFullScreen为WorkBuddy false，不能倒推之前Chrome全屏。仍需全屏切换过程和完整日常实际验收。独立候选UI尚未重跑真实日常，不能用CLI测试冒充桌面实机全流程。

交付：desktop/release/background-click-2026-11-04-cross-space/向僵尸开炮日常助手.app。只替换新副本的worker及资源helper，原有独立配置Rust/UI沿用，稳定本地签名strict通过并生成SHA。原安装和历史候选未覆盖，未自动启动业务。拖动和滚动未迁移到新校验路线，仍为未解决研究项。

# 真实鼠标窗口坐标对比

用户确认此前尚未拖动，不能由前几轮无拖动推断接收进程异常。本轮先核验游戏91416/175838、bounds(5,34,508,949)、onscreen=true；observer ready后通知用户执行实体向上拖动，工具只监听、没有发送输入或切换焦点。

session21473第2轮采到128事件：103 mouseMoved、1 down、24 dragged，均窗口175838；达到128条上限，未记录到up，因此不是完整手势/松开证据。不能由128条截断认定用户未松开。

全部25条down/drag的真实CGEventGetWindowLocation与global减窗口原点完全一致，最大误差0。例如down global(274.9140625,525.640625)，真实local(269.9140625,491.640625)，NSEvent转换值却为(274.9140625,456.359375)。当前CreateWindowMouseEvent同样写入global-origin，离线三事件验证已通过。

25条事件的全局左键combined状态均true。此前合成拖动前后false。这支持继续研究pressedMouseButtons依赖，但不是唯一根因或因果证明；不重复实体外部按住对照。

截图real-coordinate-after.png显示列表位于较下方：寰球救援、远征、征途、终末危机和跨服战场。没有本次紧邻before截图，不量化总滚动距离，也不将截图当作完整事件流证据。

结论：本次成功补齐真实游戏down/drag窗口坐标样本。窗口坐标原点与合成器一致，不再盲改翻转/Retina比例；剩余核心是游戏接受合成拖动的机制。生产helper、独立点击包保持不变，完整后台拖动未解决。

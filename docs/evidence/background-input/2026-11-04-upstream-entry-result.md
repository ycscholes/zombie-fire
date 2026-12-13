# 当前微信上游输入入口核验

2026-11-04。仅核验当前安装/会话，未启动或连接新开发者工具实例、未注入/改签/重启微信、未发送输入或私有IPC。

## 运行态

18个微信安装目录内进程：主宿主91416，当前AppEx宿主83064，若干renderer/utility等。仅输出PID/PPID/type及debug相关参数，未输出完整业务参数。所有列出进程均无remote-debugging/inspect/automation参数。

lsof限定这些PID：只有微信主宿主91416监听127.0.0.1的14013/14016/14019/14022/14023，与10月29日检查相同。AppEx/renderer未见TCP监听。本轮未重复向这些端口请求/json/version；此前它们不返回标准CDP发现元数据，当前未出现新端口或参数，不能据此尝试WebSocket调试命令。

Unix socket清单只有无路径的已连接对端；记录句柄存在不等于外部可连接的公开自动化接口。没有读取流量、复制句柄、调用内部Mojo/IPC。

## 已连接工具

miniprogram-automator MCP list_sessions实际返回ok=true,sessions=[]。usage_guide提供launch/connect，create_session要求launch项目路径或connect的wsEndpoint。本轮没有调用create_session，避免启动另一个游戏/开发者会话代替当前微信。

Context7 resolver/query工具当前未提供，已读相应技能并以微信官方文档直取补足；web工具取官方页面失败，Python urllib成功HTTP200。响应gzip已解码留存html和正文及SHA。

## 官方自动化边界

https://developers.weixin.qq.com/miniprogram/dev/devtools/auto/automator.html

connect参数wsEndpoint的官方说明是“开发者工具 WebSocket 地址”。文档的命令行示例以项目目录及auto-port开启开发者工具自动化。quick-start另要求开启开发者工具安全设置的CLI/HTTP调用。

https://developers.weixin.qq.com/miniprogram/dev/devtools/auto/quick-start.html

所以该SDK存在不等于当前零售微信已暴露兼容端点；不得虚构endpoint或把新开发者工具里的会话冒充当前游戏。本轮npm registry仅读取miniprogram-automator元数据（返回0.13.0，仓库为内部devtools/automator），没有安装包或运行SDK。

## 应用元数据

主微信及WeChatAppEx的Info.plist没有OSAScriptingDefinition/NSAppleScriptEnabled，Resources没有sdef。主微信注册xweixin/weixin/wechat URL scheme，但这些不构成鼠标/touch事件入口，未调用URL。

声明的PlugIns为com.apple.share-services、com.apple.fileprovider-nonui，无输入控制扩展；限定目录未发现XPC输入服务元数据。这不证明其他未公开私有入口绝对不存在。

## 路线判断

- 外部CGEvent：点击已验证；drag仍失败，共享按钮状态障碍已具体定位。不再盲加字段。
- 内部浏览器自动化：若有当前实例已经暴露并可授权访问的协议，可独立表达buttons/touch，原则上更符合目标。但当前实例无可用入口证据。
- 进程内补状态：WebKit实现证明同类问题可在自有进程内处理，当前微信非注入边界排除这一实现方式。
- 新会话/另一浏览器/VM：不满足“必须当前微信窗口”，不作为替代交付。
- 全局HID按钮或前台接管：不能证明不干扰用户鼠标，不作为目标方案。

当前结论：新增核验未找到能继续实现的上游入口；尚不能交付完整后台drag。仅在出现新的当前运行时公开/兼容入口证据后继续接入，不以开发者工具SDK能用或静态内部方法存在当作成功。独立点击包及原安装均未改。

证据同目录：upstream-current-processes.json、upstream-listeners.txt、upstream-unix-sockets.txt、upstream-app-metadata.json、upstream-xpc-metadata.json、wechat-automator/quick-start-text.txt、upstream-doc-hashes.json。

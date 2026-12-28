# 项目结构与文件职责

## 仓库目录

```text
Netcatty-mobile/
├─ .github/
│  └─ workflows/mobile.yml       Android/iOS CI、签名 APK 与无签名 IPA
├─ android/                       Android Flutter Host 与原生能力
├─ assets/
│  ├─ distro/                    Linux/Unix 发行版图标
│  └─ docker/                    Docker 镜像品牌图标
├─ docs/                          开发文档与 README 截图
├─ ios/                           iOS Flutter Host 与原生能力
├─ lib/
│  ├─ application/               跨页面状态与生命周期
│  ├─ domain/                    数据模型和序列化
│  ├─ infrastructure/            网络、协议、存储与平台适配
│  └─ presentation/              页面、主题和组件
├─ packages/
│  ├─ prism_ui/                  vendored 的悬浮底栏与液态玻璃着色器组件（0.1.3，GPL-3.0）
│  └─ xterm2/                    vendored 的终端模拟器（pub.dev 5.2.0 加本地改动）
├─ test/                          单元测试与 Widget Test
├─ pubspec.yaml                   版本、依赖和资源声明
└─ README.md                      面向用户的项目入口
```

构建产物、Flutter 缓存、本地 SDK、签名文件和附件缓存均不属于源码，不得加入版本控制。

## 应用入口

| 文件 | 职责 |
| --- | --- |
| `lib/main.dart` | 初始化 Flutter、打开 `VaultRepository`、覆盖 Provider 并启动应用 |
| `lib/app.dart` | MaterialApp、主题、Locale 和应用级生命周期 |
| `lib/presentation/home_shell.dart` | 底部导航、五个主页面和终端全屏时的外壳隐藏逻辑 |

## Domain

`lib/domain` 只保存模型、枚举、序列化和轻量计算。

| 文件 | 主要类型 | 修改注意事项 |
| --- | --- | --- |
| `models/host.dart` | `HostProfile`（含 `totp` 只读视图）、`SshKeyProfile`（含公钥/指纹只读视图）、`CommandSnippet`（含 `kind`/`package`/`targets`）、`ProxyProfile` | 保留原始 Map 的未知字段；认证字段与安全存储键保持一致 |
| `models/note.dart` | `VaultNote`、`vaultNotesOf`、`vaultNoteGroupsOf`、`withVaultNotes` | 桌面端兼容的 Markdown 笔记模型，保留未知字段并随保险库同步 |
| `services/totp_service.dart` | `TotpEngine`、`ParsedTotp`、`TotpCode` | 基于 `pointycastle` 的同步 RFC 6238 TOTP 生成、URI 解析与 MFA 安全自动提交规划 |
| `services/snippet_template.dart` | `SnippetTemplate`、`SnippetParameter` | 上游同源 `{{param:default}}` 模板解析与渲染（跳过 Go Template 块） |
| `models/sftp_bookmark.dart` | `SftpBookmark`、`HostSftpBookmarks` | 纯本机存储，不进入云同步 Vault |
| `models/vault.dart` | `VaultData` | 桌面/移动兼容的顶层保险库；新增字段需要兼容旧数据 |
| `models/settings.dart` | `AppSettings`、`SyncConnection`、`TerminalCustomKey`、`TerminalHighlightRule` | 默认快捷键、关键字高亮、TCP 探测、SFTP 打包流式下载等本机偏好 |
| `models/server_process.dart` | 进程列表与信号定义 | 与 `server_process_service.dart` 的采集输出一一对应 |
| `models/server_stats.dart` | `ServerSystemInfo`、`ServerStats` | 容忍远程采集缺字段 |
| `models/system_management.dart` | 进程、Docker、Compose、tmux、Cron 与防火墙模型和枚举 | 与远程输出解析及 UI 操作保持一一对应 |

常见修改入口：

- 新增主机配置：先改 `HostProfile`，再改 `HostEditor`、`VaultRepository` 敏感字段处理和模型测试。
- 新增同步字段：先确认桌面端格式，再扩展 `VaultData`，不能覆盖未知字段。
- 新增快捷键：改 `AppSettings` 默认值/迁移和 `TerminalSpecialKeys`。

## Application

`lib/application` 管理共享状态，使用 Riverpod `StateNotifierProvider`。

| 文件 | 职责 |
| --- | --- |
| `vault_controller.dart` | Vault 加载、主机/密钥/片段/代理的增删改和持久化 |
| `session_controller.dart` | Pending 连接、活动终端、标签、分屏、关闭与连接平台状态 |
| `settings_controller.dart` | 主题、视图、终端快捷键等设置的保存 |
| `port_forward_controller.dart` | SSH 本地转发、动态 SOCKS5 的活动状态与停止 |
| `live_activity_controller.dart` | 把会话与 Catty 状态镜像到 iOS 实时活动，处理深链和后台提醒 |
| `home_navigation.dart` | 底部标签页状态、标签页历史、系统返回键的动作判定与 SFTP 跳转请求 |
| `host_probe_controller.dart` | 主机轻量 TCP RTT 探测（限流 6 并发、30s 缓存、跳板机区分、生命周期取消） |
| `sftp_bookmark_controller.dart` | 按主机维度的 SFTP 目录书签与最近访问路径 |
| `host_sorting.dart` | 主机按名称、最近连接或手动顺序排序 |

如果一个异步状态必须在多个页面间一致，应由 Controller 持有。仅属于弹窗或单个列表请求的短生命周期状态可以留在 StatefulWidget。

## Infrastructure

### SSH 与远程管理

| 文件 | 职责 |
| --- | --- |
| `ssh/ssh_service.dart` | SSH/Telnet 连接、认证、主机指纹、代理、跳板机、Shell 和端口转发底层 |
| `ssh/ssh_key_generator.dart` | Ed25519 / RSA (2048/4096) 端内 OpenSSH 密钥对生成、可选口令加密与 SHA-256 指纹 |
| `ssh/ssh_key_deploy_service.dart` | 幂等一键部署公钥（类 `ssh-copy-id`），支持当前会话或按需临时连接与 root `chown` |
| `ssh/host_connection_info_formatter.dart` | 导出私钥命名及供 AI Agent 使用的无私钥连接信息格式化 |
| `ssh/host_probe_service.dart` | 原生 `Socket.connect` 轻量 TCP RTT 测量 |
| `ssh/terminal_search_and_highlight.dart` | 终端 10,000 行回滚搜索与可见行 LRU 正则高亮装饰器 |
| `ssh/packed_sftp_download.dart` | 远程 `tar + gzip` 流式打包下载、严格路径/符号链接校验、SAF 兼容解压与回退 |
| `ssh/sftp_file_preview.dart` | 图片/日志/PDF 类型判定、`tail -n/-f` 命令构建与预览缓存物化 |
| `ssh/host_auth_resolver.dart` | 解析桌面端同步主机的 `identities`、分组 `groupConfigs` 继承链与旧版认证兼容 |
| `ssh/ssh_identity.dart` | 主机身份的私钥装配、加密私钥的口令询问与内存缓存、不支持的私钥格式提示 |
| `ssh/terminal_input_filter.dart` | 终端输出管线：工具栏一次性修饰状态与 iOS 软键盘回车重复上报的折叠 |
| `ssh/shell_command_capture.dart` | 按下回车时读取光标行的命令，供 iOS 实时活动使用 |
| `ssh/server_monitor_service.dart` | 系统识别与 CPU/内存/磁盘/网络/负载采集 |
| `ssh/server_process_service.dart` | `ProcessMonitor`：进程列表、CPU 与内存增量计算、经确认的信号和优先级操作 |
| `ssh/server_network_service.dart` | `NetworkMonitor`：已建立连接的实时吞吐、来源地址与对应进程 |
| `ssh/sftp_service.dart` | `FileTransferService`、远程/本地文件实现、递归传输、进度和 iOS 有界并发 |
| `ssh/file_selection.dart` | 多选剪贴板、内部/直传/中转路由、临时目录发布、冲突检查和移动前验证 |
| `ssh/server_transfer_commands.dart` | 服务器 cp/mv、SFTP 直传命令、安全路径引用与非交互严格认证选项 |
| `ssh/remote_archive.dart` | 服务器解压/压缩命令构造、格式识别、路径验证和 Shell 转义 |
| `ssh/zip_selection.dart` | 手机文件流式 ZIP/Deflate 压缩、CRC32 和 ZIP64 边界检查 |
| `ssh/android_document_tree_service.dart` | Android SAF Dart 适配器，通过 MethodChannel 读写授权目录 |
| `ssh/system_management_service.dart` | 进程信号、Docker、Compose、systemd/OpenRC、tmux 命令构造、权限探测和输出解析 |
| `ssh/connection_platform_service.dart` | 活动 SSH 会话与原生后台策略之间的桥接 |
| `ssh/terminal_picture_in_picture_service.dart` | Android/iOS PiP MethodChannel 封装 |

### 存储与同步

| 文件 | 职责 |
| --- | --- |
| `application/auto_sync_controller.dart` | 自动同步开关、修改防抖、前台/周期刷新、失败退避和并发修改保护 |
| `storage/vault_repository.dart` | SharedPreferences、安全存储、Vault/设置/同步连接的持久化 |
| `storage/background_image_service.dart` | 自定义背景复制、便携路径引用、旧 App 容器绝对路径迁移和清理 |
| `storage/vault_export_service.dart` | 保险库 JSON 选择路径、保存和取消处理 |
| `storage/sftp_bookmark_store.dart` | 按主机存储的 SFTP 目录书签与最近访问路径持久化（纯本机） |
| `sync/netcatty_crypto.dart` | 桌面兼容 PBKDF2 + AES-GCM 加密格式；派生与加解密在后台 isolate 执行，并缓存最近的派生密钥 |
| `sync/cloud_sync_service.dart` | WebDAV/Gist/S3 读写与回读验证、加密基线/待确认副本、Gist 发现；返回结果由统一协调器应用 |
| `sync/convergent_sync_adapter.dart` | 桌面 v2 副本的增量写入、因果寄存器合并（含 `browserBookmarks`/`monitorPanels` 与 `aiSessions` 透传）、物化与格式一致性验证 |
| `sync/credential_placeholder.dart` | 识别并清洗 Chromium/Electron `safeStorage` 遗留的 `enc:v1:` 占位符 |
| `sync/sync_safety.dart` | 与桌面端相同的数据异常缩减保护 |
| `sync/vault_merge_service.dart` | 与桌面端一致的 base/local/remote 三方合并、删除墓碑、同步投影与本地遥测保留 |
| `sync/github_auth_service.dart` | GitHub OAuth Device Flow、轮询、网络重试和用户信息读取 |
| `http_client_provider.dart` | 共享 HTTP Client、统一请求超时和连接复用 |
| `update_check_service.dart` | GitHub Latest Release 查询、版本比较和安全下载链接 |

### AI

| 文件 | 职责 |
| --- | --- |
| `ai/ai_service.dart` | OpenAI 兼容聊天、流式解析/取消、参数降级、摘要请求、命令建议解析，以及 Agent 工具调用在 Chat Completions 与 Responses API 之间的自动适配 |
| `ai/ai_agent.dart` | Catty Agent 循环、工具定义、独立 SSH exec 执行通道与步数上限 |
| `ai/ai_agent_step.dart` | 执行权限模式、命令风险级别、步骤状态与历史保存 |
| `ai/command_risk.dart` | 命令风险分级（查看 / 修改 / 高危） |
| `ai/ai_reply_parser.dart` | 完整回复的 JSON / Markdown 命令识别，始终经用户确认后发往当前终端 |
| `ai/ai_workspace.dart` | 本机安全存储的多服务商配置、近期历史/摘要和脱敏，不进入云同步 |

基础设施层处理外部输入时要先验证类型和边界。Shell 参数必须转义，HTTP 错误不能把 Authorization Header 写入日志。

## Presentation

### 页面

| 文件 | 页面职责 |
| --- | --- |
| `screens/vault_screen.dart` | 主机搜索、筛选、网格/列表/树形视图、连接详情与编辑入口 |
| `screens/terminal_screen.dart` / `terminal_screen_pane.dart` | Pending 弹窗、多标签、终端输入、分屏、全屏、选区和底部工具栏 |
| `screens/sftp_screen.dart` / `sftp_screen_pane.dart` | 单/双栏来源选择、文件操作、跨服务复制、续传和传输进度 |
| `screens/snippets_screen.dart` | 命令片段列表、分类筛选、参数填写预览、脚本类型保护与笔记入口 |
| `screens/notes_screen.dart` | Vault Markdown 笔记列表（搜索、分组、置顶）与阅读/编辑页 |
| `screens/settings_screen.dart` / `settings_screen_dialogs.dart` | 云同步与自动同步、GitHub 登录、主题、自定义背景、语言、安全键盘、导入导出与应用版本 |
| `screens/process_list_screen.dart` | 完整进程页：搜索、排序、信号与优先级操作 |
| `screens/network_connections_screen.dart` | 网络连接页：按端口、来源 IP 和单条连接查看实时速率 |

### 通用组件

| 文件 | 职责 |
| --- | --- |
| `widgets/host_editor.dart` | 完整连接编辑表单、键盘滚动、认证/跳板机/代理/高级选项 |
| `widgets/keychain_sheet.dart` | SSH 密钥管理、生成新密钥、`.pub`/私钥导出分享与公钥部署入口 |
| `widgets/ssh_auth_dialogs.dart` / `ssh_key_deploy_dialog.dart` | 共享密钥口令/主机密钥弹窗及一键部署公钥向导 |
| `widgets/terminal_search_bar.dart` / `terminal_highlight_rules_page.dart` | 终端悬浮搜索条（文本/大小写/正则）与关键字高亮规则管理 |
| `widgets/sftp_bookmarks_sheet.dart` | SFTP 目录书签与最近路径面板（拖拽排序、重命名、删除） |
| `widgets/sftp_image_preview.dart` / `sftp_log_viewer.dart` / `sftp_pdf_preview.dart` | SFTP 图片缩放分享、流式只读日志查看器与内嵌 PDF 预览 |
| `widgets/host_system_icon.dart` | 根据系统识别信息选择图标 |
| `widgets/terminal_special_keys.dart` | 默认/自定义快捷键、修饰键状态、自动换行与编辑器 |
| `widgets/ai_chat_sheet.dart` | 流式对话、摘要、隐私预览、服务商/模型切换、命令执行与结果上传确认 |
| `widgets/ai_providers_page.dart` | 多服务商配置、模型拉取与兼容参数；详见 `docs/AI_ASSISTANT.md` |
| `widgets/server_monitor_sheet.dart` | 性能监控面板、资源详情展开动画与累计流量 |
| `widgets/server_network_chart.dart` | 吞吐折线图、三分钟时间轴、触摸采样浮窗与拖动交互 |
| `widgets/sftp_editor.dart` | 远程文本编辑、自适应行号、自动换行、双指字体缩放、代码高亮及普通/全词/正则文件内搜索 |
| `widgets/port_forward_sheet.dart` | 端口转发配置和活动转发列表 |
| `widgets/process_widgets.dart` | 进程卡片、进程页行操作与信号、优先级的确认弹窗 |
| `widgets/network_widgets.dart` | 网络详情卡片与连接列表 |
| `widgets/glass.dart` | 通用玻璃表面与玻璃质感圆形按钮 |
| `widgets/appearance_preview.dart` | 外观设置的迷你手机实时预览与选项缩略图 |
| `widgets/navigation_glyphs.dart` | 底部导航栏的 5 个 24×24 描边图标定义 |
| `widgets/prism_bridge.dart` | 将 Material 主题与本地化映射至 `prism_ui` 主题系统，提供应用级 `PrismAppScope` 液态玻璃宿主 |
| `widgets/apple_controls.dart` | FlClash / iOS 27 风格的弹性按压、锚定弹出菜单、下拉选择器、超椭圆弹窗、开关、分段控件与底部弹窗封装 |
| `widgets/context_menu.dart` | 长按上下文菜单（支持毛玻璃与超椭圆浮层） |
| `widgets/ai_approval.dart` | Catty 权限模式的名称、说明和图标 |
| `widgets/home_back_scope.dart` | 根路由上的系统返回键处理：关闭标签页内的子页面、退出全屏、回到上一个标签页、有会话时退到后台 |
| `widgets/empty_state.dart` | 通用空状态 |

### 系统管理组件

```text
presentation/widgets/system_management/
├─ system_management_sheet.dart   进程 / Docker / 服务 / Caddy / tmux / 定时任务 / 防火墙 / SSH 顶层 Tab
├─ docker_manager_panel.dart       容器 / 镜像管理
├─ docker_compose_panel.dart       Compose 项目与常用操作
├─ docker_image_badge.dart         镜像品牌识别与图标
├─ service_manager_panel.dart      systemd / OpenRC 服务筛选与操作
├─ caddy_manager_panel.dart        Caddy 检测、反向代理站点增删改与安全重载
├─ cron_manager_panel.dart         用户 Crontab 增删改启停 / 系统 Cron 只读浏览与表达式解析
├─ firewall_manager_panel.dart     ufw / firewalld 状态、规则管理与 SSH 防失联二次确认
├─ ssh_manager_panel.dart          SSH 端口/认证策略、公钥增删、用户密码重置及 Fail2ban 状态日志
├─ sudo_password_dialog.dart       共用的远程 sudo 密码询问弹窗
├─ management_filter_chip.dart     系统管理页共用状态筛选标签
└─ tmux_manager_panel.dart         Session / Window / Client 管理
```

### 主题

`presentation/theme.dart` 保存 8 套 `NetcattyThemePreset`（各有浅色与深色，带终端配色）和 Material Theme 生成逻辑。新增主题时检查主题选择卡片、终端颜色、错误色和文字对比度。

### 本地化

`presentation/localization/` 提供中英文文案解析和本地化 Widget。新增用户可见中文文案后必须补充英文翻译；`localization_coverage_test.dart` 会扫描源码并阻止遗漏进入 CI。

## Android 原生工程

关键路径：`android/app/src/main/kotlin/app/netcatty/mobile/`

| 文件 | 职责 |
| --- | --- |
| `MainActivity.kt` | 注册连接、存储和 PiP MethodChannel，通知权限与 PiP 状态，以及有会话时把应用退到后台 |
| `SshKeepAliveService.kt` | 活动 SSH 会话的前台服务通知；启动与停止状态机避免 `startForegroundService()` 后立即 `stopService()` 导致的闪退 |
| `DocumentTreeChannel.kt` | SAF 目录挂载、权限持久化、列出、缓存桥接、创建、重命名和删除 |
| `PdfPreviewChannel.kt` | 使用系统 `PdfRenderer` 为 SFTP 内嵌 PDF 预览按页渲染高清位图 |

`AndroidManifest.xml` 声明网络、通知、前台服务、PiP 和 `ssh://` Intent。增加原生能力时同时检查 Android 版本条件、运行时权限、导出属性和后台限制。

Release 签名由 `android/app/build.gradle.kts` 读取环境变量；签名文件不能进入 Git。

## iOS 原生工程

| 文件 | 职责 |
| --- | --- |
| `ios/Runner/AppDelegate.swift` | Background Task、PiP 通道、终端帧渲染、AVPictureInPictureController 与 `PDFKit` 预览通道 |
| `ios/Runner/SceneDelegate.swift` | Flutter Scene 生命周期入口 |
| `ios/Runner/Info.plist` | 文件共享、URL Scheme、PiP/音频与定位后台模式、Live Activities、方向与隐私描述 |
| `ios/Runner/LiveActivityBridge.swift` | 实时活动桥接：ActivityKit 活动、系统通知和 Catty 定位保活 |
| `ios/Runner/NetcattyActivityAttributes.swift` | 主应用与小组件共享的 ActivityKit 属性 |
| `ios/NetcattyWidgets/NetcattyLiveActivity.swift` | 灵动岛和锁屏实时活动的界面 |

iOS 本地目录由 Dart 的 `LocalFileTransferService` 使用 App Documents 实现，不使用 Android SAF。修改 `Info.plist` 的文件共享键后要在“文件”App 真机验证。

## Assets

```text
assets/
├─ distro_png/  系统/发行版图标（PNG）
├─ docker/      Docker 镜像品牌 SVG 图标
└─ fonts/       DM Sans 与 Lora 字体及 OFL 许可文本
```

`pubspec.yaml` 当前声明整个 `assets/`、`assets/distro_png/`、`assets/docker/` 和两份字体许可文本。`assets/distro/` 下的旧 SVG 图标已不再声明为资源。不要把用户截图、密钥或下载缓存放入运行时 Assets；README 截图属于 `docs/images/`。

## Tests

`test/` 中每个文件对应一个边界：

公共合成样例放在 `test/fixtures/`，不重复维护同一桌面端 v2 JSON，也不存放真实保险库或凭据。快速协议测试与较慢的网络/加密测试分层运行，详见 [DEVELOPMENT.md](DEVELOPMENT.md)。

- 模型与 Vault 无损往返
- 桌面端加密兼容
- GitHub Device Flow
- GitHub Release 更新检查与版本比较
- 主机编辑器和终端连接 UI
- 主机私钥装配、空口令归一化与私钥类型识别
- SFTP/快捷键/PiP 可用性
- 系统管理命令与解析
- Vault 导出
- Vault 多设备合并、删除墓碑与终端软键盘修饰键
- 终端软键盘输入、iOS 回车重复上报折叠与工具栏修饰键
- 加密私钥口令询问、IPv6 地址编码与输出流式解码
- Catty Agent 的风险分级与各权限模式的确认规则
- 进程与网络连接采集、主机排序、实时活动载荷
- 中英文文案覆盖

新增远程命令解析器或数据迁移时，应先加入纯 Dart 测试；新增布局修复时加入固定屏幕尺寸的 Widget Test。

## CI 与文档

| 路径 | 职责 |
| --- | --- |
| `.github/workflows/mobile.yml` | PR/main 自动分析、测试、Android 签名 APK、iOS 无签名 IPA |
| `packages/prism_ui/VENDORED.md` | vendored prism_ui 的来源、GPL/第三方许可与本地改动说明 |
| `packages/xterm2/VENDORED.md` | vendored xterm2 的来源与本地改动说明 |
| `README.md` | 用户功能、截图、下载与快速开发入口 |
| `docs/ARCHITECTURE.md` | 依赖与数据流 |
| `docs/DEVELOPMENT.md` | 环境、测试、CI 和发布 |
| `docs/SECURITY.md` | 安全边界和隐私检查 |

改变行为时同步更新对应文档，不要只更新 README 的功能列表。

## 常见任务入口

| 任务 | 首先检查 |
| --- | --- |
| 新增连接字段 | `host.dart` → `host_editor.dart` → `vault_repository.dart` → 模型测试 |
| 修改终端标签 | `session_controller.dart` → `terminal_screen.dart` → 连接弹窗测试 |
| 增加快捷键 | `settings.dart` → `terminal_special_keys.dart` → SFTP/终端可用性测试 |
| 修改 SFTP | `sftp_service.dart` → Android DocumentTree 适配 → `sftp_screen.dart` → 流式测试 |
| 修改云同步 | `cloud_sync_service.dart` / `netcatty_crypto.dart` → 兼容测试 → 设置页 |
| 增加系统管理操作 | `system_management.dart` → `system_management_service.dart` → Panel → 服务测试 |
| 修改后台/PiP | Dart 平台服务 → Android MainActivity/Service → iOS AppDelegate → 双平台 CI/真机 |
| 发布版本 | `pubspec.yaml` → README/Docs → 完整验证 → main CI → Tag/Release |
| 修改终端模拟器或输入法行为 | 先读 `packages/xterm2/VENDORED.md` → `packages/xterm2` → 终端相关测试 |

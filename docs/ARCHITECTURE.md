# 架构与关键数据流

## 总览

Netcatty Mobile 是 Flutter 应用，使用 Riverpod 管理全局状态。项目采用分层目录，但当前实现是实用型分层，不是严格的 Clean Architecture：部分页面会直接创建基础设施服务，后续重构时应逐步通过 Provider 或构造参数注入。

```mermaid
flowchart LR
  UI[Presentation\n页面与组件] --> APP[Application\n控制器与会话状态]
  UI --> INF[Infrastructure\nSSH / SFTP / 同步 / 存储 / AI]
  APP --> INF
  APP --> DOM[Domain\n模型与序列化]
  INF --> DOM
  INF <--> NATIVE[Android / iOS\nMethodChannel 与系统 API]
```

依赖边界：

- `domain` 不导入 UI 控件、平台插件或网络客户端。
- `application` 可以协调基础设施服务，但不绘制界面。
- `infrastructure` 负责 I/O、协议和系统交互。
- `presentation` 负责收集用户输入、显示状态和调用控制器/服务。

## 启动与全局状态

`lib/main.dart` 在 `runApp` 前初始化 `VaultRepository`，然后通过 `ProviderScope` 覆盖 `vaultRepositoryProvider`。`NetcattyApp` 读取设置并创建主题，`HomeShell` 管理底部五个主入口：保险库、终端、文件、片段和设置。

主要控制器：

| 控制器 | 状态 | 职责 |
| --- | --- | --- |
| `VaultController` | `VaultState` | 加载、编辑和保存主机、密钥、片段、分组及代理配置 |
| `SessionController` | `SessionState` | 建立连接、维护 Pending 状态、活动标签、分屏与会话关闭 |
| `SettingsController` | `AppSettings` | 主题、主机视图、快捷键等偏好 |
| `PortForwardController` | `List<ActivePortForward>` | 本地转发、动态 SOCKS5 的启动与停止 |

不要在 Widget 中复制控制器已有的状态。需要跨页面共享或需要在页面销毁后继续存在的状态，应放到 `application` 层。

`LiveActivityController`（`application/live_activity_controller.dart`）不是 StateNotifier：它监听会话与设置，把数据镜像到 iOS 实时活动（见下文）。`home_navigation.dart` 保存底部标签页、标签页历史和系统返回键的动作判定，以及 SFTP 跳转请求；`host_sorting.dart` 负责主机列表的名称、最近连接和手动排序。

五个主页面在 `HomeShell` 的 `HomeTabStack` 中固定挂载于各自槽位（支持「淡入」/「滑动」切换动画并尊重系统减少动画设置，静止时仅当前页启用 `TickerMode`），不是独立路由，因此系统返回键由 `HomeBackScope`（`widgets/home_back_scope.dart`）在根路由上处理。压在它上面的页面和弹窗照常退出：

1. 标签页内的子页面：当前标签页在自己的嵌套 `Navigator` 里打开的页面（设置的分区页）先关闭，回到该标签页的首页。系统只询问根 Navigator，所以标签页把嵌套 Navigator 的 key 登记到 `nestedNavigators`，`HomeBackScope` 按当前标签页取用。
2. 终端全屏或画中画：先退出全屏或停止画中画。
3. 其他主标签页：回到上一个标签页，没有历史则回保险库。历史由 `TabHistory` 记录，选择保险库标签页会清空它。
4. 保险库页：有打开的会话时通过 `moveToBackground` 把应用退到后台，Activity 和 Flutter 引擎都保留，SSH 连接不断开；没有会话时才结束应用。

会话存活在跟随 Activity 创建和销毁的 Flutter 引擎里，所以只要有会话标签页打开，就不能让返回键结束 Activity。

## Vault 与凭据

`VaultData` 聚合以下数据：

- `HostProfile`
- `SshKeyProfile`
- `CommandSnippet`
- 自定义分组
- `ProxyProfile`
- 插件/桌面端侧车字段

`HostProfile` 和 `VaultData` 保存原始 JSON Map，并通过 typed getter 读取移动端认识的字段。这个设计用于兼容桌面端和未来插件字段：反序列化后再序列化时，不能只重建已知字段，否则会丢失桌面端数据。

普通 Vault 快照保存在 `SharedPreferences`，保存前由 `VaultRepository` 分离全部 11 个敏感凭据槽位；密码、Telnet 密码、代理密码、TOTP URI、私钥、私钥口令、桌面端同步 `identities` / `groupConfigs` 密码与分组代理密码、同步主密码、Provider Token 和 AI API Key 存入 `FlutterSecureStorage`：

- Android：Encrypted Shared Preferences / Keystore
- iOS：Keychain，设备绑定的可访问级别

导出保险库 JSON 是明确的明文迁移操作，可能包含凭据，不能作为日常备份自动写入公共目录。

保险库的修改在 `VaultController` 中串行执行：每个修改等待前一个保存完成后再读取保险库，避免并发编辑用旧快照互相覆盖。连接后的系统识别结果通过 `recordSystemInfo` 写回当前存储的主机，与 `lastConnectedAt` 一样属于本机遥测：不更新 `updatedAt`，也不调度云上传。凭据加载用一次 `readAll()` 批量读取系统安全存储，保存时跳过未变化的条目。

## SSH 与终端生命周期

```mermaid
sequenceDiagram
  participant V as VaultScreen
  participant C as SessionController
  participant S as SshService
  participant T as ActiveTerminalSession
  participant UI as TerminalScreen

  V->>C: connect(host)
  C->>C: 创建 Pending 标签
  C->>S: connect(host, verifier, MFA handler)
  S->>S: 代理/跳板机/主机指纹/认证
  S-->>C: ActiveTerminalSession
  C->>UI: 在原 Pending 标签中替换为活动会话
  UI->>T: 输入、Resize、读取输出
  UI->>C: close(session)
  C->>T: 关闭 Shell、SSHClient 和相关资源
```

`ActiveTerminalSession` 拥有认证后的 `SSHClient`、Shell Channel、xterm2 `Terminal` 和 `TerminalInputController`。后者把底部 Ctrl/Alt/Shift 的一次性修饰状态应用到下一次系统软键盘输入；移动端 TerminalView 启用删除检测以兼容 iOS 输入法的退格事件。SSH 和 Telnet 都通过 `terminal_input_filter.dart` 的 `bindTerminalOutput` 把 `Terminal.onOutput` 接到 socket：同一个 sink 先应用工具栏修饰状态，再折叠 iOS 软键盘回车键的重复上报——一次点击会同时走 `updateEditingValue`（xterm2 送出裸 LF）和 `performAction(newline)`（经按键表送出 CR），不去重会让远程 shell 把命令执行两次。只有「整块内容恰好是一个行结束符」的输入参与去重，带文本的粘贴和输入不受影响；去重窗口短于按住回车开始重复的延迟，因此双击或长按回车仍会逐条送达。SFTP、端口转发、服务器监控和系统管理复用这个 SSH Client，避免重复认证。因此：

- 关闭标签时必须先二次确认，再由 `SessionController` 统一释放资源。
- 同一主机可以建立多个独立 `ActiveTerminalSession`，不能按主机 ID 去重。
- 第二个连接的 Pending/失败状态只属于新标签，不能覆盖当前正在操作的终端。
- 会话关闭后，借用其 SSH Client 的 SFTP、转发或监控操作应停止或报出可理解的错误。

连接能力包括密码、私钥、keyboard-interactive、跳板机、HTTP/SOCKS5 代理、主机指纹确认、启动命令和环境变量。Telnet 使用独立的 option 协商路径。Mosh 目前只有保留入口，没有移动端 UDP 原生运行时。

终端模拟器 `Terminal`、`TerminalView` 与 `CustomTextEdit` 来自仓库内 vendored 的 `packages/xterm2`（pub.dev 5.2.0 加一个默认关闭的输入法联想开关，见 `packages/xterm2/VENDORED.md`），不再从 pub.dev 解析。

私钥由 `loadHostIdentities` 装配，并且在打开任何 Socket 之前完成，口令弹窗不会与服务器的认证超时竞争。连接前还会通过 `resolveHostAuth` 合并桌面端分组 `groupConfigs` 继承默认项与 `identities` 凭据（并兼容未带 `authPolicyVersion: 1` 的旧版 `authMethod: 'password'` 记录，在存在有效私钥时允许公钥认证）。未加密的私钥直接解析；加密私钥在未保存口令或口令错误时通过 `KeyPassphraseHandler` 询问用户（最多 5 次），用户输入的口令只缓存在本次进程的内存中。解密在后台 isolate 中执行。PKCS#8 和 PuTTY 私钥会被拒绝并给出转换提示，因为 dartssh2 只支持 OpenSSH、RSA 和 EC 三种 PEM。

SSH 与 Telnet 输出用流式 `Utf8Decoder` 解码，跨包的多字节字符不再显示成替换符；Telnet 的协商命令由 `TelnetStreamFilter` 过滤。主机名里带方括号的 IPv6 字面量会被剥离，并在 HTTP CONNECT 和 SOCKS5 握手中按相应格式编码。`shell_command_capture.dart` 在按下回车时读取光标行的命令，只用于 iOS 实时活动。

## 后台与画中画

`ConnectionPlatformService` 通过 `app.netcatty.mobile/connection` 通道通知原生端是否存在活动 SSH 会话。

- Android 启动 `SshKeepAliveService` 前台服务并显示低优先级常驻通知。该服务提高进程存活概率，但网络、系统省电策略和厂商限制仍可能断开连接。
- iOS 只能申请短暂 Background Task 完成正在进行的网络工作，不能把普通 SSH Socket 变成无限后台任务。

`TerminalPictureInPictureService` 使用 `app.netcatty.mobile/picture_in_picture`：

- Android PiP 直接展示实时 Flutter Surface。
- iOS 使用 `AVSampleBufferDisplayLayer` 生成 960×540 终端文本帧，并通过 `AVPictureInPictureController` 展示。渲染坐标系或像素缓冲格式变化时必须在真机检查方向与文字镜像。

画中画是可视化和提高活跃度的辅助能力，不应在文档或 UI 中承诺 iOS 永久保活。

## iOS 实时活动（灵动岛 / 锁屏）

`LiveActivityController` 把打开的终端会话镜像到 iOS 实时活动，在其他平台是空操作。

- 数据经 `app.netcatty.mobile/live_activity` 通道交给 `LiveActivityBridge.swift`，由 ActivityKit 展示。界面在 `NetcattyWidgets` 扩展目标中（`NetcattyLiveActivity.swift`，Bundle ID `app.netcatty.mobile.LiveActivity`）。扩展不联网，数据全部来自主应用。
- 载荷包含最多 6 个会话的名称与连接状态，以及当前会话的 `用户名@地址` 和连接时间。最后一条命令和 Catty 提醒正文只有在 `liveActivityShowCommand` 开启时才包含。
- 每 4 分钟刷新一次，避免 App 被系统终止后活动继续显示为实时连接。点按活动通过 `netcatty:///session/<id>` 回到对应终端；`app.dart` 消费这个深链，并且只切换到已存在的会话。
- Catty 在后台运行或等待确认时显示提醒并响铃；App 在后台且无法更新活动时改发系统通知。
- 可选的「Catty 处理时用定位保持后台」开启后，`CattyLocationKeeper` 申请「使用期间」定位权限，并以 3 公里精度启动定位更新，让 iOS 允许后台更新活动。位置回调是空实现，位置不记录、不上传。定位运行期间静音保活音频暂停。

## SFTP 与本地文件

`FileTransferService` 统一抽象远程 SFTP 和本地文件：

```text
FileTransferService
├─ SftpService                      远程 SSH/SFTP
└─ MountableFileTransferService
   ├─ LocalFileTransferService      iOS App Documents / 桌面测试环境
   └─ AndroidDocumentTreeTransferService  Android SAF
```

核心约束：

- `readStream` / `writeStream` 使用 `Stream<Uint8List>`，大文件不能整体加载到内存。
- `transferEntry` 支持递归目录复制和跨服务传输。
- `calculateTransferSize` 在目录传输前计算总字节，用于确定进度。
- 进度 UI 约每 200ms 或 256KB 更新一次，避免因每个数据块 `setState` 导致卡顿。
- iOS 的 SFTP 读写限制 Pending Request 数，并使用有界写入批次，降低 Dart UI Isolate 的加密、Future 调度和 GC 压力。
- Android SAF 数据通过原生 `DocumentTreeChannel` 与缓存文件桥接，目录 URI 权限由系统持久保存。
- iOS 使用 App Documents，`UIFileSharingEnabled` 和 `LSSupportsOpeningDocumentsInPlace` 让用户从“文件”App 访问 Netcatty 文件夹。

新增传输协议或本地 Provider 时，应实现 `FileTransferService`，不要把平台判断散落到双栏页面。

多选操作由 `FileSelection` 保存源服务与不可变条目列表，两栏共享文件剪贴板。单文件跨栏复制也通过同一 `_paste` / `transferSelection` 入口。`prepareTransferRoute` 选择 `serverLocal`、`serverDirect` 或 `phoneRelay`：端点/用户/路由一致（包括不同 SSH 标签页和重复保存的资料）优先服务器内 `cp -RP` / `mv -nT`，不递归扫描大小；不同服务器由源端执行 OpenSSH SFTP 上传，文件数据不经过手机；手机来源直接使用流式传输。远程预检查不通过时返回原因，由 UI 询问后才使用手机中转，取消不会隐式视为同意。

直传固定使用配置中的用户名/主机/端口，启用 BatchMode、严格主机密钥验证、连接超时和保活；忽略源端 SSH 配置文件和 agent，不转发 agent、不接受新指纹、不上传手机私钥或密码，仅使用源端已有的默认磁盘密钥与 known_hosts。目标有手机端代理/跳板机配置、批处理路径含换行、目录含符号链接/特殊文件时，保守提示中转。OpenSSH SFTP 递归上传会跳过符号链接，不能将这种跳过当作完整复制。Shell 路径和 SFTP 批处理路径使用不同转义规则，后者通过实际 OpenSSH `sftp -D` 测试验证。参考 [OpenSSH SFTP 文档](https://man.openbsd.org/sftp.1)。

`transferSelection` 预检查重名、路径自身及 SFTP realpath 解析后的自身子目录。服务器复制先在目标目录内创建独立 UUID 临时目录（0700），成功后由目标端 `mv -nT` 发布，拒绝覆盖或意外嵌套进同名目录；不使用 dartssh2 默认的 posix-rename 覆盖语义。需要服务器支持 `cp -RP` / `mv -nT`，不自动安装命令或提权。跨服务器直传会核对完整目录树、文件类型/大小及源文件是否变化，移动仅在发布成功且再检查源文件后删除原件（不是内容哈希校验）。流式中转移动保留原有的删除前校验；同会话的中转兼容路径仍使用 SFTP rename。

每个远程操作使用独立 SSH exec channel，取消只发送该任务的 TERM 并关闭 channel，不断开用户终端。服务器可能忽略信号，因此失败后不自动转中转、不复用或清理可能仍被写入的 `.netcatty-transfer-<uuid>` 目录，提示用户检查；不能把它描述成已可靠停止的后台任务。成功后尽力清理空临时目录。直传不是脱离 App 生命周期的后台作业。大文件的进度每秒查询目标临时文件大小，目录操作展示阶段及完成项数，不伪造精确百分比。失败保留未完成剪贴板；挂载目录变化清空剪贴板，传输期间禁止重新挂载。

批量粘贴不复用未知来源的旧分块临时文件，避免不同源的同名文件混合后误删原件；原有单文件流式中转的断点续传行为保持不变。相同端点/用户/路由的不同标签或重复资料也参与“复制到自身”检查；直传中如果源端可见新建的目标临时目录，还会检查它是否落入源目录，防止别名端点或共享存储造成递归自复制。

`RemoteArchive` 只负责已转义的远程命令，缺少服务端工具时不自动安装；远程解压要求新建目标目录，手机侧无解压入口。多选压缩在远程使用 tar/zip，手机侧由 `zipSelection` 流式生成 ZIP，使用临时文件、CRC32 和数据描述符，不支持 ZIP64；失败清理自己的临时文件。

下载远程目录或多选项目到本地时（`AppSettings.sftpPackedDownload` 默认开启），先探测远端 `tar` 与 `gzip`；可用时通过独立 SSH exec 通道以 `tar -cf - -C ... | gzip -1` 边收边解压，不在服务器生成临时包，且解压前拦截绝对路径、`..` 路径穿越与异常链接并在 Android SAF 中逐级创建目录；不可用或出错时清理半成品并回退至逐文件 SFTP 下载。文件预览按类型分流：常见图片使用 `SftpImagePreview`（双指缩放与保存/分享）、`.log` 或大文本使用 `SftpLogViewer`（`tail -n` / `tail -f` 流式有界缓冲 + 过滤，避免全量读入内存 OOM）、PDF 缓存在本地后由 `PdfPreviewChannel` / `PDFKit` 轻量渲染或回退系统分享；目录书签与最近路径保存在 `SftpBookmarkStore` 本机持久化中，不污染桌面端 Vault。

`SftpEditor` 捕获打开文件时的服务，保存失败保留编辑缓冲区；行号与文本共享垂直滚动，关闭自动换行时文本可水平滚动。开启自动换行后，行号栏使用与编辑区相同的字体、缩放比例、行高和可用宽度测量视觉行，逻辑行号仅显示在首个视觉行，后续折行留空。编辑区使用原始指针监听实现双指缩放（6–32 pt），不会占用单指文本选择手势，行号与折行测量随字号同步更新。文件内搜索由 `findEditorMatches` 生成非重叠 `TextRange`，支持普通文本、Unicode 全词边界、正则表达式和大小写选项；无效正则只显示错误，不改变文件。结果最多保留 10000 个范围，超限计数显示 `+`，搜索结果在 `CodeTextController` 中与语法着色合并绘制，导航时同步选择并按视觉行滚动。`CodeTextController` 提供轻量语法着色，不是完整语言解析器，超过 20 万字符或输入法正在组合文本时不高亮。`AppSettings.sftpSyntaxHighlight` 控制开关，默认开启。

## 服务器识别与性能监控

`ServerMonitorService` 通过远程命令采集：

- 系统名称、发行版、主机名、内核、CPU 核心数
- CPU、内存和根分区占用
- 网络收发吞吐、系统负载、运行时间
- 每核心 CPU 差分、型号/架构/频率；内存空闲/可用/缓存及 Swap；已挂载分区使用；已建立 TCP 连接数

每个 `ActiveTerminalSession` 持有独立的 `SessionMonitor`。`SessionController` 在连接完成后启动；监控面板在屏幕上时每 3 秒采样，否则每 15 秒，App 进入后台时暂停。采样不重叠，缓存最近 60 个样本。监控弹窗只订阅缓存，关闭弹窗不停止采集；断开、关闭会话或 Controller 销毁时停止定时器。重连使用新会话/新采样器，避免沿用旧计数差分。新增详细指标主要由 Linux `/proc`、`df`、`ss` 提供，缺少字段时使用空值，不自动申请提权。

`ProcessMonitor` 与 `NetworkMonitor`（`server_process_service.dart`、`server_network_service.dart`）同样挂在会话上：用 `ps -eo`（不支持时回退到 `/proc`）和 `ss -Htnpi` 采集进程与已建立的连接，用前后两个采样点的差分计算 CPU 占用和每条连接的收发速率。结束、强制结束和暂停进程都有二次确认；权限不足时只回退到 `sudo -n`，不会发起提权询问。

资源详情以高度与透明度动画展开/收起，尊重系统减少动画设置。`ServerNetworkChart` 显示三分钟时间轴；触摸/横向拖动选择最近的真实采样点并展示本地采样时间和收发速率，接触期间冻结图表快照，松开/取消后恢复实时数据。网络累计量直接来自 `NET` 原始接口计数（不是 SSH 会话流量，也不是对三分钟曲线积分），缺失时显示未知，网卡重置可能让累计值归零。

结果映射到 `ServerSystemInfo` / `ServerStats`。识别结果回写主机资料，用于 `HostSystemIcon` 选择发行版图标。远程环境可能缺少某些命令，因此解析器必须容忍空字段和不同发行版输出。

## 系统管理

`SystemManagementService` 将远程命令输出转换为 `domain/models/system_management.dart` 中的模型。UI 由 `SystemManagementSheet` 和八组 Panel 组成：

- `DockerManagerPanel`
- `DockerComposePanel`
- `ServiceManagerPanel`
- `CaddyManagerPanel`
- `TmuxManagerPanel`
- `CronManagerPanel`
- `FirewallManagerPanel`
- `SshManagerPanel`

「进程」标签页使用 `process_list_screen.dart` 中的 `ProcessListView`，与性能监控共用同一套实时进程视图（`server_process_service.dart`）。

Docker、服务与 Caddy 管理调用会探测直接访问、免密 sudo 和需要密码的 sudo。服务面板自动识别 systemd/OpenRC，并提供启动、停止、重启和开机自启管理。Caddy 面板先通过 `command -v caddy` 检测安装状态；Netcatty 创建的站点直接写入主 Caddyfile，每段配置使用 `netcatty-begin` / `netcatty-end` 标记和元数据，用户可在同一个文件中查看或继续手动维护。增删操作使用主配置备份和同目录临时文件，依次执行 `caddy fmt`、`caddy validate` 和 `caddy reload`，任一步失败都会恢复完整主配置后尝试重新加载旧配置。列表仅解析带 Netcatty 标记的配置块，不解析或删除用户已有的复杂手写站点。破坏性操作（KILL、删除容器/镜像、Compose Down、删除反代站点等）必须保留二次确认。远程命令参数要经过 Shell 转义，解析逻辑应配套单元测试。

## 云同步

`CloudSyncService` 支持 WebDAV、GitHub 私有 Gist 和 S3。GitHub 登录使用 OAuth Device Flow，访问 Token 保存到安全存储；同步主密码与 Provider Token 分离。

`NetcattyCrypto` 的 wire format：

1. 生成 32 字节随机 Salt。
2. PBKDF2-HMAC-SHA256 迭代 600,000 次，派生 256 位密钥。
3. 生成 12 字节随机 Nonce。
4. AES-256-GCM 加密，128 位 Tag 附加到 Ciphertext。
5. 将 Base64 字段写入 `{meta, payload}`。

仓库包含由另一运行时产生的兼容向量。修改 KDF、Nonce、Tag 拼接方式、JSON 结构或字符编码时，必须保留旧格式解密能力并补充跨运行时测试。

加解密和 PBKDF2 在后台 isolate 中执行；`NetcattyCrypto` 在内存中缓存最近 4 个派生密钥（按密码、salt 和迭代次数区分，不写入磁盘）。Gist 读取携带 `If-None-Match`，内容未变化（304）时直接使用上次下载的副本；单次响应上限为 32 MB。

旧版 v1 使用桌面端 Git 风格三方合并：`base` 为上次成功同步的快照，`local` 为手机当前数据，`remote` 为本次云端数据。实体按 ID（`groupConfigs` 按 path）比较；单侧删除且另一侧未修改时删除生效，删除与编辑冲突保留编辑，双方同时编辑时优先本地。v1 首次同步没有 base 时按 ID 并集合并，并使用 `syncMeta.deletions` 抑制旧设备残留。

已有桌面端 v2 云端时使用 `convergent_sync_adapter.dart` 的真实因果合并：从本地已观察副本产生本地增量，再按寄存器候选的 dot/context 合并远端副本，不先做整条记录覆盖。胜出值采用桌面端的非墓碑优先、HLC、deviceId、counter 排序；未胜出冲突候选仍保留在加密副本中。设置的父/子路径冲突与实体位置也按桌面端规则物化。副本格式参考桌面端提交 `8be56264fc6a3b93aacdc91277a11d0753c822f4` 的 `domain/convergentSync/{legacy,register,state,payload}.ts`。插件 sidecar 是寄存器之外的宿主数据，仍使用其三方合并规则。

首次接入 v2：空的新设备直接采用云端；已有非空本地数据且与云端不同、又没有可信基线时，按照桌面端迁移规则阻止自动合并。不能把旧数据并集当成新写入，否则会恢复云端已删除的主机/密钥。损坏或无法解密的已有本地基线也停止写入，不静默降级为首次同步。

共同 base 以完整加密保险库保存；v2 在发起写入前还持久化加密的待确认副本与本地基线，上传响应丢失后复用原有 dot，避免把重试当作新修改。服务只返回结果，不能直接覆盖本地保险库；协调器成功应用后才调用 `acknowledge` 更新检查点并清理待确认副本。`lastConnectedAt` 和 `knownHosts` 始终留在本设备，不进入云端比较或上传。

Gist、WebDAV、S3 都在上传后重新读取验证。v2 验证远端版本向量包含本次写入，并检查 dot 内容与 sidecar；v1 验证物化数据及删除记录。失败最多重新读取合并三轮，不推进成功检查点。WebDAV 使用独立随机临时文件执行 PUT/MOVE；校验不一致交给外层重新合并，不原样重复覆盖。Gist PATCH 不携带不受支持的 `If-Match`。预检与回读不是跨设备事务锁，不能宣称消除了不支持条件写入服务的所有竞争窗口。

`sync_safety.dart` 复刻桌面端缩减保护：一次减少至少 10 项，或至少 3 项且达到 50%，以及有其他数据时清空已有分组配置，会阻止上传。自动同步不自动批准；手动同步明确展示确认弹窗。同步配置变化时也中止当前操作，避免把旧目标的结果应用为新目标的成功同步。

保险库加载采用快照优先策略：主机元数据、分组和命令片段从 SharedPreferences 内存快照同步提供给 UI，密码、私钥和代理凭据随后从系统安全存储并行补齐。`VaultController.ready()` 是连接、编辑、导出和持久化操作的同步屏障；只读列表不得等待逐项 Keychain/Keystore 查询，也不得用尚未补齐敏感字段的快照覆盖完整保险库。

客户端在本地保存最近一次成功同步的版本号、云端数据指纹与加密共同 base。设置页读取加密文件公开的 `meta.version` 作为云端版本，并通过忽略同步时间、可靠性元数据和连接时间的桌面端数据投影判断本地是否存在待同步修改；检查点不保存明文保险库或同步密码。

设置页“立即同步”调用同一个 `AutoSyncController.synchronizeNow()` 协调器，手动与自动请求共享进行中的 Future。无论自动同步是否启用，都先等待 `VaultController.ready()` 补齐凭据，再拍摄独立快照；期间的新编辑按字段增量重新应用，保留远端其他字段的修改。应用结果前重新附加最新的 `knownHosts` 与 `lastConnectedAt`。自动同步默认关闭，开启后维持 10 秒编辑防抖、启动/前台刷新及每 5 分钟远端检查；云端应用事件不触发本地修改循环。

## AI 助手与 Catty Agent

AI 的使用方式、权限模式和隐私边界见 `AI_ASSISTANT.md`。实现上，`AiAgent` 通过工具调用循环工作：模型可以调用 `run_command` 和 `read_terminal`，每条命令先由 `command_risk.dart` 在本机分级（查看 / 修改 / 高危），再按 `aiApprovalMode` 决定是否询问用户。命令在同一会话的 SSH 连接上另开 exec 通道运行，不经过用户的终端。风险分级是安全网而不是沙箱：在默认的「只读自动」模式下，判定为「查看」的命令不经确认执行。服务商配置和聊天历史保存在本机安全存储，不进入保险库和云同步。

## 更新检查

`UpdateCheckService` 调用 GitHub REST API 的 `releases/latest` 端点，读取最新正式 Release 的 `tag_name` 和 `html_url`。设置页使用 `package_info_plus` 获取当前应用版本，忽略 Tag 的 `v` 前缀和 Build Metadata 后进行语义版本比较：

- 版本相同：显示“已是最新版本”。
- GitHub 版本更高：显示可用更新和最新版本号。
- 当前版本更高：标记为开发版本，不错误提示降级更新。
- 网络或响应异常：显示可重试错误，不影响设置页其他功能。

成功状态的卡片始终可跳转到对应 GitHub Release；返回 URL 只接受 `https://github.com`，否则回退到仓库固定的 `/releases/latest` 页面。检查请求不携带 GitHub Token，也不应因为版本检查失败阻塞应用启动。

## 主题与资源

`presentation/theme.dart` 提供 8 套主题，各有浅色与深色，每套带 16 色终端配色（`TerminalPalette`）；`ThemeData` 按（亮度，ID）缓存。旧版本的主题 ID 回退到第一套。`NetcattyApp` 通过 `PrismAppScope` 在根 `Navigator` 外层挂载共享的 `LiquidGlassScope` / `LiquidGlassHost` 与 `prism_ui` 片段着色器（并借助 `PrismWidgetScope` 与 `prismThemeFromMaterial` 同步配色同时保留 Material 图标主题），统一驱动悬浮胶囊底栏及 `apple_controls.dart` 中的按钮、弹出列表、上下文菜单、超椭圆弹窗、开关与分段控件等交互组件（底栏可切换「固定」不透明样式，液态玻璃仍可作用于浮层与交互控件）。界面字体为 DM Sans 与 Lora（SIL OFL，许可文本通过 `LicenseRegistry` 展示），中文回退到系统字体。发行版图标位于 `assets/distro_png`，Docker 图标位于 `assets/docker`。主题颜色会同时影响应用组件、终端和 iOS PiP 文本帧。

新增资源后必须：

1. 放入 `assets/` 对应子目录。
2. 确认 `pubspec.yaml` 已声明资源目录。
3. 在浅色和深色主题、窄屏与横屏中检查对比度和布局。

## 错误处理原则

- 网络和远程命令错误转换为用户可理解的信息，但不要把密码、Token 或完整命令环境写入日志。
- Pending 状态、Transfer 状态和 Sheet 加载状态应绑定到发起操作的对象，避免全屏覆盖其他会话。
- 页面销毁后异步回调必须检查 `mounted`。
- 原生 MethodChannel 必须对不支持的平台返回可处理的 `false`/`null` 或明确异常，不能让 UI 永久等待。

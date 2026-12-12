# 开发、测试与发布流程

## 环境要求

| 工具 | 建议版本 | 用途 |
| --- | --- | --- |
| Flutter | 3.50.2 | 与 GitHub Actions 保持一致 |
| Dart | Flutter 自带版本 | 格式化、分析、测试 |
| JDK | 21+（CI 使用 25） | Android Gradle 构建；AGP 9.3 的 lint 在 JDK 17 上会崩溃 |
| Android SDK | Flutter 当前稳定版支持的 SDK | APK/AAB 与真机调试 |
| Android Gradle Plugin / Kotlin / Gradle | 9.3.1 / 2.4.20 / 9.5.0 | 与 Flutter 3.50.2 的模板一致，下限由 Flutter 的 Gradle 插件检查 |
| Xcode | 16+ | iOS 构建，仅 macOS |
| CocoaPods | 当前稳定版 | iOS Plugin 依赖 |
| GitHub CLI | 当前稳定版 | PR、Actions Artifact 和 Release |

优先使用仓库 CI 相同的 Flutter 版本。升级 Flutter、Gradle、Kotlin、Xcode 或依赖时应单独提交，并同时验证 Android 与 iOS。

### Flutter 3.50 的注意事项

- `package:flutter/material.dart` 与 `package:flutter/cupertino.dart` 已被弃用，官方迁移目标是独立的 `material_ui` / `cupertino_ui` 包。本项目暂不迁移：`dart fix` 能改写全部 import，但 `flutter_markdown_plus` 等依赖仍使用旧库，迁移后 `MarkdownStyleSheet.fromTheme(Theme.of(context))` 这类调用会因两边的 `ThemeData` 是不同的类而编译失败。因此 `analysis_options.yaml` 暂时屏蔽了 `deprecated_member_use`；升级 Flutter 前先注释掉这一行，查看期间积累的弃用项。
- 最低 iOS 版本随 Flutter 提高到 15.0（`Runner` 的 `IPHONEOS_DEPLOYMENT_TARGET`），小组件扩展为 16.2。
- AGP 9.3 的 lint 在 JDK 17 上会以 `NoSuchMethodError: List.removeLast()` 崩溃，Android 构建需要 JDK 21 及以上；CI 固定使用 Temurin 25。
- `file_picker`、`package_info_plus`、`share_plus` 仍自行应用 Kotlin Gradle Plugin。Flutter 目前只告警，将来的版本会因此构建失败，届时需要先升级这些插件。

Windows 工作区路径包含空格时，某些 Native Asset Hook 可能错误截断命令。遇到类似问题时，优先把仓库放到无空格路径，或用短盘符映射同一个工作区后重新执行 `flutter pub get`；不要修改源码来绕过本机路径问题。

## 初始化

```bash
git clone https://github.com/kmh1145/Netcatty-mobile.git
cd Netcatty-mobile
flutter pub get
flutter doctor -v
```

GitHub Device Flow 在编译期读取 `GITHUB_OAUTH_CLIENT_ID`：

```bash
flutter run --dart-define=GITHUB_OAUTH_CLIENT_ID=<your-client-id>
```

OAuth App 需要启用 Device Flow，作用域由应用请求 `gist read:user`。Client ID 可以随客户端分发，Client Secret、访问 Token 和用户授权码不得写入源码、文档、Issue 或日志。

## 日常开发命令

```bash
flutter pub get
dart format lib test
flutter analyze
flutter test
flutter run
```

提交前的无修改格式检查：

```bash
dart format --output=none --set-exit-if-changed lib test
```

### 依赖：vendored 的 xterm2 与 prism_ui

终端模拟器 `xterm2` 不从 pub.dev 解析，而是以 vendored 形式放在 `packages/xterm2`（来源 5.2.0，MIT）。本地改动只有输入法联想开关，记录在 `packages/xterm2/VENDORED.md`。格式检查范围仍是 `lib test`，`analysis_options.yaml` 排除了 `packages/**`。升级时复制新版 `lib/`、`LICENSE` 和 `pubspec.yaml`，再按 `VENDORED.md` 重新应用本地改动。

悬浮底栏、固定底栏与液态玻璃着色器组件 `prism_ui` 同样以 vendored 形式放在 `packages/prism_ui`（来源 0.1.3，GPL-3.0，保留 `NOTICE` 第三方声明），说明见 `packages/prism_ui/VENDORED.md`。必须保留包名 `prism_ui`，以便正确加载 `packages/prism_ui/shaders/*.frag` 着色器资产。

### Windows 上的本地运行

Dart 运行时可能无法在系统临时目录下创建文件（`拒绝访问`），此时 `flutter test` 在启动阶段报告 “cannot access the file or directory”。把临时目录指向工作区内的目录，并把 pub 缓存指向本地目录即可。Flutter SDK、pub 缓存和临时目录都可以放在已忽略的 `.tooling/` 下：

```bash
ROOT="$(cygpath -m "$(pwd)")"
mkdir -p .tooling/tmp
export TMPDIR="$ROOT/.tooling/tmp" TMP="$ROOT/.tooling/tmp" TEMP="$ROOT/.tooling/tmp"
export PUB_CACHE="$ROOT/.tooling/pub-cache"
```

Windows 上 `server_transfer_test.dart` 有两个通过本机 Git Bash 运行真实 OpenSSH 命令的用例会失败（子进程以 `0xC0000142` 退出），与代码无关，在 `main` 上同样失败；这两项以 CI 的结果为准。

只运行相关测试示例：

```bash
flutter test test/sftp_terminal_usability_test.dart
flutter test test/system_management_service_test.dart
flutter test test/github_auth_service_test.dart
```

## 构建

### Android

Debug APK：

```bash
flutter build apk --debug
```

Release APK / App Bundle：

```bash
flutter build apk --release \
  --dart-define=GITHUB_OAUTH_CLIENT_ID=<your-client-id>
flutter build appbundle --release \
  --dart-define=GITHUB_OAUTH_CLIENT_ID=<your-client-id>
```

签名信息通过环境变量或本机忽略文件提供。不要提交 `.jks`、`key.properties`、证书密码或 Base64 编码后的签名文件。

### iOS

无签名可重签 App：

```bash
flutter build ios --release --no-codesign \
  --dart-define=GITHUB_OAUTH_CLIENT_ID=<your-client-id>
```

在 macOS 中把 `build/ios/iphoneos/Runner.app` 放入 `Payload/` 后压缩即可生成可重签 IPA。App Store 或 TestFlight 构建需要自己的 Bundle ID、Team、Provisioning Profile 和分发证书。

Windows 无法完成原生 iOS 编译；涉及 Swift、Info.plist 或 iOS Plugin 的修改必须以 macOS CI 结果为准，并尽量在真机验证文件共享、Keychain、PiP 与后台生命周期。

## 测试矩阵

### 测试保留与运行范围

测试按风险而不是数量删减。主机/密钥删除、桌面端未知字段及 Agent 设置、凭据加载、同步期间编辑、文件移动源删除条件、键盘与行号等回归用例必须保留。Gist、WebDAV、S3 的 v2 往返看似相似，但分别保护 JSON 包装、临时 MOVE/覆盖、签名与对象路径，不能只保留一个。

同步测试中的共同桌面 v2 样例集中于 `test/fixtures/desktop_v2_vault.dart`。协议算法测试不重复运行真实加密；真实 AES-GCM/PBKDF2 的固定桌面向量和错误密码验证保留在 `netcatty_crypto_test.dart`，各存储测试保留真实端到端编解码。云同步测试文件允许最多 3 分钟/例，避免慢机器上的 600000 次 PBKDF2 加密触发默认 30 秒误超时，不降低生产密钥派生强度。

日常协议修改先跑快速用例：

```bash
flutter test test/convergent_sync_adapter_test.dart test/vault_merge_service_test.dart test/auto_sync_controller_test.dart
```

涉及网络、恢复或加密再跑：

```bash
flutter test test/cloud_sync_service_test.dart test/netcatty_crypto_test.dart test/vault_loading_test.dart
```

大规模同步重构及发布仍跑完整套件。模拟 HTTP 通过不等于所有真实 WebDAV/S3 部署都已验证；还需使用专门的测试保险库做两设备并发、断网重试和退出重进验证，不使用真实用户凭据或生产保险库。

| 测试文件 | 重点覆盖 |
| --- | --- |
| `vault_model_test.dart` | Vault 字段、未知字段无损往返和模型迁移 |
| `vault_loading_test.dart` | 保险库快照优先显示与后台敏感字段加载 |
| `netcatty_crypto_test.dart` | 桌面端兼容加密向量与 AES-GCM 格式 |
| `s3_sync_client_test.dart` | S3 不安全连接模式下流式响应的完整读取 |
| `github_auth_service_test.dart` | Device Flow、轮询、重试、取消与网络错误 |
| `update_check_service_test.dart` | GitHub Latest Release 解析、语义版本比较与网络错误 |
| `vault_export_service_test.dart` | JSON 导出与取消路径 |
| `host_editor_layout_test.dart` | 键盘弹出、滚动和窄屏表单布局 |
| `terminal_connection_dialog_test.dart` | Pending 标签、连接弹窗和会话隔离 |
| `terminal_session_reset_test.dart` | 断线重连复用终端时退出备用屏幕并软重置，清除旧程序遗留的鼠标、配色、焦点、括号粘贴与 kitty 键盘模式 |
| `terminal_input_controller_test.dart` | 软键盘输入、iOS 回车重复上报折叠与工具栏修饰键 |
| `ios_return_key_pairing_test.dart` | iOS 回车键 `performAction` 与随后 `\n` 插入按顺序配对（不依赖时间窗），联想词模式不重发整词 |
| `ssh_identity_test.dart` | 主机私钥装配、空口令归一化与私钥类型识别 |
| `host_auth_resolver_test.dart` | 桌面端 `identities`/`groupConfigs` 凭据解析、旧版认证兼容与安全存储脱敏 |
| `sftp_terminal_usability_test.dart` | SFTP 递归传输、进度、零拷贝、快捷键与 PiP 文本 |
| `pane_aware_selection_test.dart` | 复制时识别 zellij/tmux 窗格边框：选区裁剪、长按窗格文本、表格保留与无边框回退 |
| `system_management_service_test.dart` | 进程、Docker、Compose、服务、Caddy、tmux 命令与解析 |
| `ssh_key_passphrase_test.dart` | 加密私钥的口令询问、内存缓存、格式检查与后台解密 |
| `ssh_address_test.dart` | IPv6 字面量、HTTP CONNECT 与 SOCKS5 的地址编码 |
| `terminal_stream_decoding_test.dart` | SSH/Telnet 输出按流解码多字节字符，Telnet 命令过滤 |
| `terminal_keyboard_toggle_test.dart` | 点击终端弹出键盘的开关、键盘按钮与快捷键栏布局 |
| `terminal_touch_click_test.dart` | 远端开启鼠标上报时手指轻点发送左键点击，滑动与未开启鼠标模式时不发送 |
| `terminal_swipe_keyboard_test.dart` | 只有干脆的轻点才延迟弹出键盘：停顿后滑动、按住后松开、停止惯性滚动、双击选词与清除选区都不弹出，鼠标点击立即聚焦 |
| `ai_agent_test.dart` | 命令风险分级与各权限模式的确认规则 |
| `server_process_test.dart` / `server_network_test.dart` | 进程与网络连接的采集命令、增量计算与解析 |
| `monitor_details_test.dart` | 监控面板缓存读数、详情展开、按需采样与后台暂停 |
| `live_activity_test.dart` | 提示符后的命令提取、灵动岛载荷与深链 |
| `nerd_font_glyph_fit_test.dart` | Nerd Font 等私用区图标超出单元格时伸入后方空白格或等比缩小，其他字符不受影响 |
| `host_sorting_test.dart` | 主机按名称、最近连接或手动顺序排序 |
| `terminal_color_scheme_report_test.dart` | 配色变化通知（mode 2031）只在深浅色切换时发送，界面重建不发送 |
| `prism_navigation_dock_test.dart` | `prism_ui` 悬浮/固定底栏、`HomeTabStack` 状态保持及外观设置页交互 |
| `home_back_navigation_test.dart` | 系统返回键的动作判定、标签页历史、根路由接线，设置分区页先回设置主页 |
| `apple_controls_test.dart` | Apple / FlClash 风格弹窗、胶囊按钮、开关、分段控件与下拉选择器 |
| `terminal_split_and_tab_drag_test.dart` | 终端分屏偏好设置、同机/跨机分屏选择器及药丸标签拖动 |
| `rsa_key_pair_variants_test.dart` | `rsa-sha2-512` / `ssh-rsa` 纯 Dart RSA 签名扩展与 Ed25519 保持不变 |
| `auto_update_prompt_test.dart` | 冷启动更新弹窗、跳过此版本/下次再说、自动与 Beta 更新本地开关及同步隔离 |
| `settings_navigation_test.dart` | 设置页嵌套导航退场防重入、透明背景互斥交叉淡入淡出、Android 边缘返回与跨标签退场清理 |
| `mobile_v1_features_test.dart` | 关键移动端功能回归 |

协议解析、Shell 参数转义、模型序列化和控制器状态转换优先写单元测试。触屏布局问题应补充固定窗口尺寸的 Widget Test，并使用 `tester.takeException()` 检查 RenderFlex Overflow。

## 真机回归清单

### 通用

- 密码、私钥、跳板机和代理连接
- 同一主机打开两个以上标签，关闭确认和分屏
- 在 zellij / vim 中断线并自动重连后，shell 不出现 `65;47;32M`、`997;1n` 之类的乱码
- 中文输入、文本选择、拖动选区、复制与粘贴
- zellij 分屏中长按复制只包含所按窗格的文字、不含边框，「整屏」可切换回完整画面
- 软键盘回车只提交一次命令，长按/连按回车仍逐条提交
- 性能面板与系统识别
- 进程、Docker/Compose、Caddy 和 tmux 操作的确认弹窗
- zellij / tmux（`mouse on`）中手指点按切换标签页与窗格，滑动和长按不产生点击
- 终端里手指按住片刻再滑动、按住后松开、点停惯性滚动、双击选词都不弹出键盘，轻点后稍等片刻才弹出
- WebDAV、GitHub Gist 与 S3 的统一立即同步及条件写入
- 桌面端兼容的三方合并、加密共同 base、删除墓碑和 PC 删除数据不复活回归
- 自动同步开关、修改防抖、前台刷新、失败重试及同步期间继续编辑
- 保险库导入/导出
- 点击主机直接连接、长按查看详情，以及设置里的切换开关
- 加密私钥未保存口令时的输入弹窗、错误口令重试和取消
- Catty Agent 在各权限模式下的确认、拒绝和停止

### Android

- Android 13+ 通知权限和 SSH 前台服务
- 进入后台、返回前台和系统省电限制下的连接行为
- SAF 目录选择、权限持久化、上传/下载和大文件进度
- 窄屏双栏 SFTP 工具栏不越界
- 画中画进入、退出和终端方向
- 使用 CI 签名 APK 覆盖安装上一版本
- 连接瞬间失败（例如纯 IPv4 网络连接 IPv6 主机、本地代理拒绝）时不再闪退
- 系统返回键：设置的分区页先回到设置主页；终端全屏时先退出全屏；其他标签页回到上一个标签页；保险库页有会话时退到后台且会话保持，无会话时退出

### iOS

- “文件”App 中出现 Netcatty 文件夹，并能读写上传/下载文件
- 无签名 IPA 重签后安装
- Keychain 数据在升级后保留
- PiP 文字方向、颜色、更新和停止
- 安装 Symbols Nerd Font 描述文件后，p10k / starship 提示符中的图标完整显示、不被裁成半个
- 大文件 SFTP 时界面保持响应，进度平稳更新
- 前后台切换后的 SSH 状态和系统回收提示
- 系统键盘与第三方输入法的回车键各提交一次，不出现重复执行；开启「显示输入法联想词」时同样只提交一次，且不重发已输入的词
- 灵动岛与锁屏实时活动：连接信息、「显示最近命令」开关、点按回到对应终端
- 重签含小组件扩展的 IPA 并覆盖安装

## 分支与提交

- 新功能和较大的 Bug 修复使用独立分支，通过 PR 和 CI 合并。由 ZCode Agent 创建的仓库分支统一使用 `zcode/` 前缀，例如 `zcode/merge-wxte-fork`；`dsh/`、`codex/` 是此前 Agent 使用的前缀，不要继续使用。
- 很小且边界明确的文档、版本或维护修改，可按维护者要求直接在 `main` 完成，避免为每个微小改动积累分支。
- 一个 PR 只包含一个可解释的目标；不要使用 `git add -A` 把附件、构建产物或用户未提交修改一并加入。
- PR 合并后删除远端功能分支。
- PR 开好后先交给维护者审核，得到明确同意后再合并。
- 合并 PR 使用 **Create a merge commit**，保留分支上的提交，不要 Squash。
- 提交信息使用简洁的 Conventional Commit 风格，例如 `feat: add SFTP progress`、`fix: constrain dual-pane toolbar`、`docs: add development guide`。

## GitHub Actions

`.github/workflows/mobile.yml` 在 PR 和 `main` Push 时运行：

### test Job

1. `flutter pub get`
2. 格式检查
3. `flutter analyze`
4. `flutter test`
5. 使用持久 Android 签名构建通用 APK，以及 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三个分架构 APK；签名 Secrets 缺失时（例如来自 fork 的 PR）回退为调试签名并继续
6. 上传仅包含 APK 的 Artifact

需要的 Secrets：

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_PASSWORD`

### ios Job

1. 在 `macos-latest` 上无签名构建 Release iOS App，其中包含 `NetcattyWidgets` 小组件扩展
2. 检查 `Runner.app/PlugIns/NetcattyWidgets.appex` 存在，缺失则失败
3. 打包 `netcatty-mobile-vX.Y.Z-ios-unsigned.ipa`
4. 上传仅包含 IPA 的 Artifact

macOS 构建机紧张时，`ios` Job 可能在队列里等待约 15 分钟后被取消，期间不执行任何步骤。这时用 `gh run rerun <run-id> --failed` 只重排失败的 Job，不要全部重跑。重排后 Run ID 不变，Artifact 按 attempt 分开列出。

Release 只由维护者按下面的「Release 流程」手动创建：CI 不自动发布，推送 `vX.Y.Z` 标签也不会触发构建。

Android 通用安装包命名为 `netcatty-mobile-vX.Y.Z-android.apk`，分架构包分别追加 `-arm64-v8a`、`-armeabi-v7a`、`-x86_64`。现代实体设备优先提供 `arm64-v8a`，无法确认架构时使用通用包。Artifact 默认保留 30 天，Artifact 名称还会追加 Actions Run Number 以便区分同版本的不同构建。CI 的 Android `versionCode` 使用 Actions Run Number，以保证同一签名下可覆盖升级；正式 Release 的用户可见版本和安装包文件名均由 `pubspec.yaml` 的 Build Name 决定。

## 版本号

版本只在 `pubspec.yaml` 中维护：

```yaml
version: MAJOR.MINOR.PATCH+BUILD
```

- `MAJOR.MINOR.PATCH` 映射 Android `versionName`、iOS `CFBundleShortVersionString`。
- `BUILD` 映射 Android `versionCode`、iOS `CFBundleVersion`；本地发布时必须单调增加。
- 设置页底部通过 `package_info_plus` 读取构建信息，不要再硬编码一份版本字符串。

修改版本后运行一次 `flutter pub get`，并检查 Android/iOS 构建输出与设置页。

## Release 流程

1. 确认目标 PR 已合并，`main` 与 `origin/main` 一致。
2. 更新 `pubspec.yaml` 的版本和 Build Number。
3. 更新 README、开发文档和 Release Notes。
4. 执行格式检查、`flutter analyze`、完整 `flutter test` 和本地 Android 构建。
5. 推送 `main`，等待 Mobile CI 的 test 与 ios Job 全部成功。
6. 下载同一次 CI Run 的 Android/iOS Artifacts，确认包含：
   - `netcatty-mobile-vX.Y.Z-android.apk`（通用包）
   - `netcatty-mobile-vX.Y.Z-android-arm64-v8a.apk`
   - `netcatty-mobile-vX.Y.Z-android-armeabi-v7a.apk`
   - `netcatty-mobile-vX.Y.Z-android-x86_64.apk`
   - `netcatty-mobile-vX.Y.Z-ios-unsigned.ipa`
7. 创建带注释的 `vX.Y.Z` Tag，并以同名 GitHub Release 发布全部安装包。不要额外上传 `.sha256` 文件；GitHub 会在 Release 资产信息中显示每个文件的 SHA-256 Digest。
8. 检查 `/releases/latest`、README 徽章、安装包下载和 GitHub 显示的 Digest。

示例命令中的 Run ID 和版本必须替换为当前值：

```bash
gh run download <run-id> --dir dist
git tag -a vX.Y.Z -m "Netcatty Mobile X.Y.Z"
git push origin vX.Y.Z
gh release create vX.Y.Z <assets...> --title "Netcatty Mobile X.Y.Z" --notes-file <notes.md>
```

不要在 CI 未通过时提前移动 `latest` Tag，也不要上传来自不同提交或不同 CI Run 的 Android/iOS 包。

### Beta / 预发布流程

Beta 版本必须同时满足以下约束：

1. `pubspec.yaml` 使用预发布版本，例如 `1.4.0-beta.1+15`。
2. Git Tag 使用对应名称，例如 `v1.4.0-beta.1`。
3. GitHub Release 必须标记为 Pre-release；CLI 发布时必须添加 `--prerelease`：

```bash
gh release create vX.Y.Z-beta.N <assets...> --prerelease --title "Netcatty Mobile X.Y.Z Beta N" --notes-file <notes.md>
```

应用内更新检查默认使用 GitHub `/releases/latest` 正式版通道并拒绝响应中的 Draft/Pre-release；仅当用户主动开启「设置 → 关于 → 接收 Beta 版本更新」时才会查询预发布版本并提示 `beta.1` / `beta.2` 等更新。Beta 测试用户也可从 Releases 页面或对应 PR 的 Actions Artifacts 手动下载安装。仅使用 `-beta.N` 标签但遗漏 `--prerelease` 会被 GitHub 当作正式 Release，严禁这样发布。

## 隐私与调试信息

提交或发布前搜索并清理：

- 真实 IP、域名、用户名、邮箱、主机别名和主机指纹
- GitHub Token、WebDAV 密码、同步主密码、AI API Key
- 私钥、证书、Provisioning Profile 和 Android Keystore
- 截图通知栏、终端历史、登录来源 IP 和文件路径
- 开发者绝对路径、临时目录和附件缓存目录

文档截图只使用已脱敏版本，并检查 EXIF/设备元数据。日志示例应使用 `example.com`、`192.0.2.0/24` 等保留示例地址。

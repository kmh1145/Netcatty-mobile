# Netcatty Mobile

### 1.7.3 主要改动

- **Catty Agent 聊天界面与完整 Markdown 渲染升级**：回复区改为参考 ChatGPT / Gemini 移动端的开放式全宽布局（圆形星标头部与执行步骤计数胶囊），搭配轻量右对齐用户胶囊气泡、细边框命令卡片与语义色步骤状态胶囊；修复行内代码强制折行问题（基线对齐混排、窄屏长命令自动换行与独立长按复制）；代码块新增顶部语言标题栏与一键复制反馈，扩展 `diff`/`nginx`/`systemd`/`ini`/`makefile` 等高亮并修复 `ini` 语法着色；新增圆角左强调条引用块、GitHub Callout（`[!NOTE]`/`[!TIP]`/`[!IMPORTANT]`/`[!WARNING]`/`[!CAUTION]`）及可横向平滑滚动的 GFM 多列宽表格；底部输入框保持 `42dp` 单行精准对齐。
- **Catty Agent 后台驻留与终端悬浮胶囊**：运行状态抽离至按会话托管的 `CattySessionRunController`，收起面板不再中断任务或断开连接；终端快捷键栏上方新增悬浮状态胶囊（实时秒表、待确认提醒、未读完成角标），支持多 SSH 标签页并行运行与一键唤回，Android 后台退场支持带「允许执行 / 拒绝」快捷操作按钮的系统通知。
- **流式命令输出、单步中止与安全文件 Diff 补丁**：Agent 执行命令时在步骤卡片内实时预览最后 5 行输出、等宽计时器并支持「中止此步」；新增 `read_remote_file` 与 `patch_remote_file` 工具，修改配置文件前展示红绿统一 Diff 预览，确认后通过 stdin 与临时文件原子替换（敏感系统路径强制高危确认）。
- **审批增强与跨模块一键问 Catty**：审批卡片新增「编辑后执行」与「同类免确认」（仅限非高危安全前缀）；终端选区/全屏复制面板、SFTP 流式日志查看器、SFTP 编辑器、服务器性能监控及系统管理（Docker 容器 / systemd 服务）全部接入一键「问 Catty / AI 排障」；回复与命令支持一键存为保险库笔记或代码片段。
- **输入区减负、服务商预设与 Anthropic 原生协议**：紧凑单行控制条集成模型搜索与星标收藏、思考强度、上传开关及上下文用量圆环（`AiContextRing`），解禁运行中输入并支持排队发送；内置 `/` 快捷运维技能与片段模板面板；服务商配置新增 OpenAI / Anthropic / Gemini / DeepSeek / OpenRouter / SiliconFlow / Ollama 一键预设、Anthropic Messages 原生协议与「测试连接」按钮；支持单主机多对话线程管理与云端 `aiSessions` 历史互通。
- **上游 Netcatty 2.0 同步与凭据兼容加固**：`convergentSync` v2 与旧版三方合并补齐 `browserBookmarks`、`monitorPanels` 和顶层 `aiSessions`（含消息级去重合并与删除墓碑），避免回写云端时报错或覆盖桌面端 AI 会话；`VaultRepository` 补齐全部 11 个凭据槽位分离（新增 `host.totp.uri` 与 `groupConfigs.proxyConfig.password`），并在认证边界拦截 `enc:v1:` 占位符。
- **RFC 6238 TOTP 二步验证与子分组搜索**：主机编辑支持配置 `otpauth://totp` 或 Base32 密钥（加密保存于安全存储），SSH `keyboard-interactive` 登录支持单次安全自动填入（剩余不足 2 秒自动等待下一周期）与手动一键填入；主机长按菜单支持一键复制验证码，分组筛选支持匹配 `group/...` 子分组及用户名/端口搜索。
- **参数化命令片段、分类与脚本保护**：支持上游同源 `{{参数名:默认值}}` 模板（跳过 Go Template 语法）、发送前参数预览填写弹窗、片段分类筛选与目标主机确认；保留桌面端连接脚本的 `kind: 'script'` 字段并阻止误粘贴至终端。
- **Vault Markdown 笔记**：新增笔记列表（搜索、分组、置顶、冲突副本标识）与 Markdown 阅读/编辑页，与桌面端加密无损同步。
- **远程端口转发（`-R`）与稳定性修复**：新增 SSH 远程端口转发并修复会话关闭/断开时的转发端口泄漏与管道异常；SFTP 支持通道异常自愈、并发建连合并及覆盖文件时保留符号链接与尽力恢复 `uid`/`gid` 和权限位（对齐上游 `#4856`）；补齐 Catty Agent 超时/取消 `SIGTERM`、自动重连旧会话释放与多处弹窗控制器清理，并移除无引用的 `go_router` 与 `cupertino_icons`。

### 1.7.0 主要改动

- **端内 SSH 密钥生成、私钥导出与一键部署公钥（#58）**：支持在密钥管理页生成 Ed25519（默认推荐）及 RSA 2048/4096 密钥对并存入加密保险库，支持导出私钥及一键幂等部署公钥到远端 `~/.ssh/authorized_keys`（自动处理 `~/.ssh` 权限与属主）。
- **终端缓冲区搜索与关键字高亮（#58）**：终端右上角菜单可呼出覆盖 10,000 行回滚缓冲区的搜索条（普通文本/区分大小写/正则与上/下跳转）；「设置 → 终端与连接」新增关键字高亮开关及规则管理页，按可见行高亮并内置常用运维规则。
- **主机轻量 TCP 延迟探测与复制连接信息（#58）**：可选开启网格/列表/树形视图的主机在线状态与 TCP RTT 延迟探测（默认关闭，并发限流并区分跳板机/代理）；长按主机支持一键复制连接信息（不含私钥内容），方便配合 AI Agent 连接排障。
- **SFTP 打包流式下载、文件预览与目录书签（#58）**：下载文件夹或多选项目时优先使用远端 `tar + gzip` 流式打包并边收边解压（路径穿越与异常符号链接拦截，无远端临时包且支持优雅回退）；新增图片双指缩放保存、大日志 `tail -n`/`tail -f` 流式只读查看、PDF 预览，以及按主机保存的目录书签与最近访问路径。
- **系统管理面板扩展（#58）**：新增 Cron 定时任务管理（中英文执行周期可读说明与原子更新）、`ufw` / `firewalld` 防火墙规则管理（含防 SSH 失联二次确认）以及 SSH 登录安全管理（端口与密码/公钥认证配置、`sshd -t` 校验回滚、`authorized_keys`、密码重置与 Fail2ban 状态日志）。
- **默认 AI 模型更新（#57）**：将默认 OpenAI 模型迁移至 `gpt-6-luna`（仅自动迁移官方 OpenAI 端点的旧默认值，保留第三方与 Azure 自定义配置）。

> 1.6.4 新增了桌面端同源终端命令补全、快捷键栏布局优化与单会话分屏自动建立独立连接（#55）；1.6.3 合并了自动重连清除旧程序遗留模式与配色通知去重（#52）、终端轻点防误弹键盘（#53）与 debug 模式启动白屏修复（#54）；1.6.2 合并了 iOS 回车顺序配对（#48）、zellij/tmux 窗格边框过滤复制（#49）、鼠标模式触屏轻点点击（#50）与 Nerd Font 图标完整显示（#51）；1.6.1 修复了设置页嵌套导航返回时的偶现叠页与慢放动画；1.6.0 引入了 `prism_ui` 悬浮/固定底栏与液态玻璃、FlClash / Apple 交互控件、灵活分屏、桌面端 SSH 密钥认证修复（#44）及自动检查更新与 Beta 通道。

Netcatty 的 Android / iOS 移动端实现：一个面向服务器管理、SSH 终端、SFTP 文件管理和远程运维的开源工作台。

项目延续桌面版 Netcatty 的深色工作台设计、Vault 数据模型和 `netcatty-vault.json` 加密同步格式，并针对触屏、多任务、移动文件系统和系统安全存储重新实现交互。

[![Mobile CI](https://github.com/kmh1145/Netcatty-mobile/actions/workflows/mobile.yml/badge.svg)](https://github.com/kmh1145/Netcatty-mobile/actions/workflows/mobile.yml)
[![Latest Release](https://img.shields.io/github/v/release/kmh1145/Netcatty-mobile)](https://github.com/kmh1145/Netcatty-mobile/releases/latest)
[![License](https://img.shields.io/github/license/kmh1145/Netcatty-mobile)](LICENSE)

## 软件特色

- **完整的移动连接管理**：可直接在手机上新增和编辑 SSH、Telnet 连接，配置密码、私钥、私钥口令、跳板机、HTTP/SOCKS5 代理、启动命令、环境变量、保活和连接超时。
- **为触屏设计的终端**：支持同一服务器多个标签页、拖动排序、分屏、全屏、可调文本选区与复制、中文输入、系统安全键盘、可作用于软键盘的 Ctrl/Alt/Shift、自定义快捷键、画中画、连接终止和 Android 前台服务保活。
- **单栏 / 双栏 SFTP**：按场景切换完整宽度单栏或跨设备双栏；两侧可独立选择服务器或手机目录，支持跨服务器传输、目录打包流式下载、上传、下载、分享、重命名、删除、目录书签、图片/流式日志/PDF/文本预览与编辑及实时传输进度。大文件全程流式处理，并针对 iOS 调整了并发与界面刷新频率。
- **系统管理面板**：在终端内集中管理远程进程、Docker 容器与镜像、Docker Compose 项目、systemd/OpenRC 服务、Caddy、tmux 会话、Cron 定时任务、ufw/firewalld 防火墙与 SSH 登录安全 / Fail2ban。
- **服务器状态一目了然**：连接后自动识别系统和发行版图标，可查看 CPU、内存、磁盘、网络吞吐、负载与运行时间。
- **与桌面端兼容的保险库**：支持 WebDAV、GitHub OAuth/Gist 和 S3 云同步，可选开启自动同步；手动同步统一为一个“立即同步”入口，并使用与桌面端一致的 base/local/remote 三方合并、删除墓碑与写入前版本校验，避免 PC 已删除的主机和密钥被手机旧数据重新上传。
- **完整中英文界面**：可在设置中切换中文或英文，界面文案覆盖由自动化测试持续检查。
- **安全优先**：密码、私钥、同步主密码和 API Key 分别保存到 Android Keystore / iOS Keychain；云端保险库采用 PBKDF2-SHA256 与 AES-256-GCM 加密。
- **高度可定制**：网格、列表、树形三种主机视图，浅色/深色主题库，支持固定/悬浮底栏、淡入/滑动选项卡动画与液态玻璃效果切换（含实时预览），命令片段、可排序的终端快捷键，以及支持全局/仅终端范围、不透明度和九宫格对齐的自定义背景图片。
- **内置更新检查**：支持冷启动自动检查与「设置 → 关于」手动检查，默认跟踪 GitHub 最新正式 Release，可选开启接收 Beta 预发布更新并跳过指定版本。

## 特色功能预览

### 画中画终端

<p align="center">
  <img src="docs/images/terminal-pip.jpg" width="720" alt="画中画终端">
</p>

将终端缩小为系统画中画窗口，在查看其他页面或切换应用时仍能观察 SSH 输出。Android 展示实时 Flutter 终端画面，iOS 通过原生文本帧保持文字清晰和方向正确。画中画也能提高会话在多任务场景中的可见性，但不会绕过移动系统本身的后台网络限制。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/images/system-management.jpg" width="280" alt="系统管理面板"><br>
      <sub>系统管理：进程、Docker、Compose 与 tmux 三合一工作台</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/images/performance-monitor.jpg" width="280" alt="服务器性能监控面板"><br>
      <sub>性能监控：CPU、内存、磁盘、网络、负载与运行时间</sub>
    </td>
  </tr>
</table>

- **系统管理面板**直接复用当前 SSH 会话，可搜索、筛选和操作远程进程，管理 Docker 容器、镜像、Compose 项目、systemd/OpenRC 服务、Caddy 反向代理、Cron 定时任务、`ufw`/`firewalld` 防火墙与 SSH 登录安全/Fail2ban，并创建或重新连接 tmux Session。危险操作会先进行二次确认。
- **性能监控面板**连接后自动识别操作系统、发行版、主机名和内核，以卡片形式实时呈现资源占用和网络吞吐，不需要在多个命令之间来回切换。

## 更多界面

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/images/vault-grid.jpg" width="280" alt="服务器网格视图"><br>
      <sub>服务器网格视图：搜索、分组与系统图标</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/images/vault-tree.jpg" width="280" alt="服务器树形视图"><br>
      <sub>服务器树形视图：按分组展开连接</sub>
    </td>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/images/ssh-keys.jpg" width="280" alt="SSH 密钥管理"><br>
      <sub>SSH 密钥管理：移动端独立维护私钥</sub>
    </td>
    <td align="center">
      <img src="docs/images/themes.jpg" width="280" alt="主题选择器"><br>
      <sub>主题系统：搜索、预览并切换 50+ 套主题</sub>
    </td>
  </tr>
  <tr>
    <td align="center">
      <img src="docs/images/snippets.jpg" width="280" alt="命令片段"><br>
      <sub>命令片段：保存常用命令并发送到终端</sub>
    </td>
    <td align="center">
      <img src="docs/images/vault-list.jpg" width="280" alt="服务器列表视图"><br>
      <sub>服务器列表视图：在窄屏上快速浏览和操作</sub>
    </td>
  </tr>
</table>

> 截图中的连接信息已经脱敏；仓库不保存真实主机地址、账号、Token、私钥或签名文件。

## 功能概览

### 保险库与连接

- 主机搜索、标签筛选和自定义分组
- 网格、列表、树形三种视图
- SSH 密码、OpenSSH/PEM 私钥、私钥口令和 keyboard-interactive/MFA
- 跳板机、HTTP/SOCKS5 代理、本地转发和动态 SOCKS5 转发
- 主机密钥算法与 SHA-256 指纹确认
- SSH 连接后识别 Linux 发行版、macOS、FreeBSD、主机名和内核
- SSH 密钥、代理配置与命令片段管理
- 桌面端解密 JSON 导入和完整保险库 JSON 导出

### 终端

- 多会话标签；重复点击同一服务器也会创建独立标签，并支持长按拖动调整顺序
- 建连等待弹窗可主动终止连接，取消后同步释放已经创建的网络与 SSH 资源
- 标签关闭二次确认、横向/纵向分屏和终端全屏
- 10,000 行回滚、中文输入、文本选择、拖动选区与系统剪贴板复制
- `Esc`、`Alt`、`Ctrl`、`Shift`、`Tab`、方向键、`Home`、`End`、粘贴等默认触控键
- 自定义快捷键、排序和自动换行布局
- 性能监控、Catty Agent、端口转发和系统管理入口
- Android 画中画显示实时 Flutter 终端；iOS 画中画显示终端文本帧

### SFTP 与手机文件

- 单栏 / 双栏布局一键切换；双栏可独立选择任意已连接 SSH 会话或手机目录
- 服务器到服务器递归传输：同服务器优先内部复制/移动；不同服务器优先 SFTP 直传，不满足直连或认证条件时，经确认改用手机中转
- 文件和目录的上传、下载、分享、重命名、删除与新建，支持修改 Unix 权限和复制完整路径
- 可从远程目录一键跳转到对应 SSH 终端，并自动执行安全转义后的 `cd`
- 长按文件或通过“更多 → 多选”批量选择文件/目录，支持同服务器复制、剪切、粘贴和跨设备移动；移动确认后才执行，传输失败时保留源文件，同名冲突不会直接覆盖
- 多选压缩：服务器侧支持 TAR.GZ / ZIP（需安装 tar / zip）；手机侧流式生成 ZIP（暂不支持 ZIP64，单文件及整个压缩包须小于 4 GiB）
- 远程文本文件编辑支持与正文同步缩放的行号、自动换行、双指缩放字体、撤销/重做、未保存修改提示和代码高亮；可在打开的文件中按普通文本、全词或正则表达式搜索，支持区分大小写及上/下匹配导航；高亮可在设置中关闭，超过 20 万字符时自动暂停高亮
- 远程压缩文件可通过“解压缩”菜单在服务器上解压到新目录，支持 ZIP、TAR、TGZ、TAR.GZ、TAR.BZ2、TAR.XZ、7z、RAR（需服务器安装对应工具）；手机文件不提供此操作
- 显示传输百分比、已传输/总大小和实时速度
- 服务器直传使用源服务器已有的默认 SSH 密钥及可信主机指纹，不上传手机密码/私钥；需源端安装 OpenSSH `sftp`、目标端支持执行 `mv -nT`。手机代理/跳板机配置不自动迁移到服务器，直传受限时可选择手机中转。服务器内部操作不预扫描整个目录大小，显示操作阶段；大文件复制可读取目标临时文件大小显示进度
- Android 通过 Storage Access Framework 挂载用户选择的目录并持久保存权限
- iOS 使用“文件”App 中的“我的 iPhone/iPad > Netcatty”目录

### 系统管理

- **性能监控**：SSH 连接建立后即开始采集并缓存数据；点击 CPU、内存和根分区卡片可通过过渡动画展开每核心占用/CPU 型号、内存与 Swap、各挂载分区使用详情；CPU 和内存详情列出占用最高的 5 个进程（CPU 为最近一个采样周期的实时占用，与 top 一致按单核百分比计算），可进入完整进程页搜索、排序和结束进程；网络区展示带时间轴的最近约 3 分钟吞吐曲线，按住或拖动可查看具体采样时间与收发速度，并显示累计收发流量和已建立 TCP 连接数（累计值来自服务器网络接口，不是当前 SSH 会话流量）。
- **进程**：搜索和排序，查看 CPU/内存、PPID、状态、运行时间、RSS/VSZ；支持 STOP、CONT、TERM、KILL 和 renice。
- **Docker**：容器与镜像搜索/筛选，start、stop、restart、pause、resume、kill、删除、日志和进入容器终端；权限不足时支持 sudo 回退。
- **Compose**：发现 Compose 项目，执行启动、停止、重启、拉取镜像、重建、查看日志和删除。
- **服务**：自动识别 systemd 或 OpenRC，搜索并按状态筛选服务，执行启动、停止、重启和开机自启管理。
- **Caddy**：检测 Caddy 安装与版本，直接在主 Caddyfile 中新增、编辑或删除带清晰标记的反向代理站点；保存前校验完整配置，重载失败自动回滚，并保留用户已有配置。
- **tmux**：查看版本、Session、Window 和 Client，新建 Session，并可从已保存片段选择启动命令。

### 云同步与安全

- WebDAV、GitHub OAuth Device Flow / 私有 Gist 与 S3
- 可选自动同步：本地修改防抖同步、启动/回到前台刷新及周期云端检查
- 手动操作只保留“立即同步”，与自动同步共用桌面端同款三方合并流程
- 本地加密保存上次成功同步基线，严格识别新增、修改和删除；删除墓碑会继续传递给尚无基线的设备
- 兼容桌面端 `netcatty-vault.json` 加密格式及 v2 收敛同步数据，WebDAV、GitHub Gist、S3 均保持删除记录与未知字段
- PBKDF2-HMAC-SHA256 600,000 次派生，AES-256-GCM 认证加密
- 本地普通偏好设置不保存密码、私钥、同步密码、Token 或 API Key
- Android 禁用明文网络和系统备份；iOS 凭据使用设备 Keychain
- **Catty Agent 可以像桌面版一样自己处理问题**：调用工具在服务器上执行命令、读取结果、继续排查，直到给出结论或完成任务；命令走同一 SSH 连接上的独立执行通道，不影响当前终端。执行权限可切换为「仅建议 / 每步确认 / 只读自动（默认）/ 完全自动」，删除、格式化、重启等高危命令在任何模式下都要确认，每步命令和输出都可查看。
- Catty Agent 支持流式聊天与停止、多服务商/模型切换、自动拉取模型和思考强度；面板可拖动至全屏，聊天历史本机保存，长对话自动摘要。可控制终端输出上传、预览上下文、隐藏身份和脱敏；命令确认后在当前终端执行，输出可预览后交给 AI 分析。首次使用有风险提示，新增配置和历史不进入云同步。[使用与安全边界](docs/AI_ASSISTANT.md)
- 自定义背景图片保存在 App 管理目录并使用可迁移引用，iOS 更新或重新签名后可自动重新定位旧图片
- 支持冷启动与设置页检查 GitHub 最新 Release（可选接收 Beta 更新并跳过指定版本），并显示当前是否为最新版本

## 平台差异

| 能力 | Android | iOS |
| --- | --- | --- |
| SSH / Telnet / 多标签终端 | 支持 | 支持 |
| 后台连接 | 前台服务通知保活 | 受 iOS 系统后台策略限制，提供短暂后台收尾与画中画 |
| 系统返回键 | 设置的分区页先回到设置主页；其他标签页回到上一个标签页；保险库页有活动会话时退到后台，否则退出 | 不适用 |
| 画中画 | 实时 Flutter 终端画面 | 原生渲染终端文本帧 |
| 手机文件 | SAF 挂载任意授权目录 | “文件”App 内的 Netcatty App 文件夹 |
| 安装包 | 签名 APK | 可重签的无签名 IPA |

移动系统无法原样运行桌面版的本地 PTY、串口、Eternal Terminal、Electron 插件沙箱或外部桌面 Agent SDK。相关字段会在 Vault 中保留，移动端同步不会删除它们。Mosh 入口目前会提示需要后续接入适合移动平台的 UDP 原生运行时。

## 下载与安装

前往仓库的 [Releases](https://github.com/kmh1145/Netcatty-mobile/releases/latest) 页面：

- Android：现代手机优先下载体积更小的 `netcatty-mobile-vX.Y.Z-android-arm64-v8a.apk`；旧款 32 位设备使用 `armeabi-v7a`，模拟器等 x86 设备使用 `x86_64`。无法确定架构时下载 `netcatty-mobile-vX.Y.Z-android.apk` 通用包。同一发布签名生成的后续版本可直接覆盖安装。
- iOS：需要 iOS 15 或更高版本。下载 `netcatty-mobile-vX.Y.Z-ios-unsigned.ipa`，使用 AltStore、SideStore、Sideloadly 等工具以自己的 Apple ID 重签后安装。免费 Apple ID 通常需要每 7 天重新签名。
- 完整性校验：GitHub Release 的安装包资产会直接显示 SHA-256 Digest，可与下载文件的散列值核对。

Beta 版本会在 Release 页面标记为 Pre-release，默认仅检测正式版的更新通道不会推送；在「设置 → 关于 → 接收 Beta 版本更新」开启后可自动检测 Beta 更新，也可直接打开 Releases 页面手动下载。

每次推送到 `main` 和提交 PR 都会触发 [Mobile CI](https://github.com/kmh1145/Netcatty-mobile/actions/workflows/mobile.yml)。成功任务的 Artifacts 中也会提供 Android APK 和可重签 iOS IPA，默认保留 30 天。

## 开发

要求 Flutter 3.50.2、Dart 3.14、JDK 21+、Android SDK；构建 iOS 还需要 macOS、Xcode 16+ 和 CocoaPods。

```bash
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
flutter run
```

Android 构建：

```bash
flutter build apk --release
flutter build appbundle --release
```

iOS 可重签构建：

```bash
flutter build ios --release --no-codesign
```

GitHub 登录需要在构建时提供自己的 OAuth App Client ID：

```bash
flutter run --dart-define=GITHUB_OAUTH_CLIENT_ID=<your-client-id>
```

不要把 OAuth Client Secret、GitHub Token、主机凭据或签名私钥提交到仓库。

## 开发文档

- [文档索引](docs/README.md)
- [架构与关键数据流](docs/ARCHITECTURE.md)
- [开发、测试与发布流程](docs/DEVELOPMENT.md)
- [项目目录与文件职责](docs/PROJECT_STRUCTURE.md)
- [安全与隐私约定](docs/SECURITY.md)

## 与桌面端的关系

移动端参考并兼容上游 [binaricat/Netcatty](https://github.com/binaricat/Netcatty) 的交互和数据格式，但 Flutter 代码是针对 Android/iOS 平台重新实现的。修改同步、模型或加密代码时，必须保留未知字段并运行兼容性测试，避免破坏与桌面端的数据往返。

## License

本项目采用 [GPL-3.0-or-later](LICENSE)，延续上游 Netcatty 的许可证。

## Star History

<a href="https://www.star-history.com/#kmh1145/Netcatty-mobile&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=kmh1145/Netcatty-mobile&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=kmh1145/Netcatty-mobile&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=kmh1145/Netcatty-mobile&type=Date" />
  </picture>
</a>

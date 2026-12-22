# kownload 使用指南

[← 返回主页](../README.md) · [发行说明](https://github.com/kbwumin13-sudo/kownload/releases/tag/v2.0.6)

本指南适用于正式版 **2.0.6**。应用、助手、[完整源码包](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.6/kownload-v2.0.6-source.tar.gz)和 [SHA-256 校验文件](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.6/SHA256SUMS.txt)均由同一 Release 提供。

## 安装与升级

需要 macOS 12 或更新系统、Apple Silicon（M 系列芯片）。

1. 下载 [macOS arm64 DMG](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.6/kownload-v2.0.6-macos-arm64.dmg)，打开后将 `kownload.app` 拖入 `Applications`。
2. 打开应用，跟随使用引导选择下载目录。
3. 按 **⌃⌥D** 唤起面板，粘贴链接并回车。

应用默认常驻菜单栏。若喜欢常规应用的切换方式，可在「设置 → 通用」打开「在程序坞中显示 kownload」。首次引导也可在「设置 → 通用 → 使用引导」重新打开。

安装包采用 ad-hoc 签名，尚未经过 Apple 公证。首次打开被系统拦截时，在「系统设置 → 隐私与安全性」中选择「仍要打开」。若系统询问访问「下载」文件夹，请允许后再继续任务。

升级前正常退出旧版，再替换 App。应用会提示新版本并打开 Release 页面，不自动下载安装；请选用同一 Release 配套的 App 与浏览器助手。回退前阅读对应版本的发行说明，先保留当前应用和数据。

### 从 build 25 或更早版本升级

首次打开新版会把旧数据根 `~/Library/Application Support/com.gopeed.gopeed` 只读导入 `~/Library/Application Support/io.github.kbwumin13-sudo.kownload`。任务、设置和扩展继续沿用，旧目录保留。导入前退出旧版，之后重新连接浏览器助手。详细说明见 [身份迁移](IDENTITY_MIGRATION.md)。

## 从轻面板到下载列表

按 **⌃⌥D** 打开轻面板。粘贴链接后，左侧点阵会切换图案。先核对「保存到」，再按回车。种子文件可以从访达拖入，网页媒体可先预览画质。轻面板每个筛选项最多展示三条任务。

点「全部下载」打开管理窗口，**⌘F** 搜索，**Esc** 关闭搜索。选择任务后按 **⌥⌘I** 切换检查器，指向进度条查看分段或分片。磁力迟迟拿不到清单时，可在详情里补充同一资源的原种子。BT 只在内核报告真实位置时显示已校验位置，否则标注比例估算。

在任务行的「更多」里选择删除，核对是否保留本地文件，按住确认约一秒。提前松开会取消。网盘批次可核对本地文件、关联改名后的目录，按提示处理缺失项。

## 磁力和种子

在轻面板中粘贴磁力，点击“下载”或按回车即创建任务。清单在任务列表中继续获取，不用等待解析，也不用选择下载引擎。要下载其中一部分，先点“选择文件”，在清单中勾选需要的文件。展开更多选项时沿用已设置的下载方式。

暂时找不到来源时可以保留任务继续等待，或从检查器补充匹配的原种子。公开 Tracker 操作仍会单独说明公开范围。代理、文件名和保存目录沿用当前配置，日常使用无需另装其他下载器。

## 浏览器助手

支持 Chrome 与 Edge，负责普通下载交接以及网页媒体、网盘文件选择。

扩展版本为 0.6.1，请使用 kownload 2.0.6 配套的 [新版助手 ZIP](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.6/kownload-browser-helper-0.6.1-2.0.6.zip)。解压后按 [浏览器助手安装与首次连接](../browser-media-extension/README.md#安装与首次连接) 加载助手，在弹窗检查连接，再按需同步设置、授权接管。Chrome 和 Edge 商店仍处于送审材料准备阶段。

在普通网页中选中链接后，可从助手弹窗打开「预览选中链接」。也可以在 App 内粘贴多行 HTTP(S) 地址。预览中可核对重复或无效项、选定目录，确认后才创建勾选的任务。

## 网页媒体

普通文件下载不依赖额外媒体工具。「设置 → 下载 → 媒体工具」可查看后台实际使用的工具路径、版本与可用状态，也可安装、切换或回退经签名验证的 yt-dlp 版本。也可以手动安装工具：

```sh
brew install ffmpeg node pipx
pipx install yt-dlp
```

默认工具路径：

| 工具 | 默认位置 |
| :-- | :-- |
| yt-dlp | `~/.local/bin/yt-dlp` |
| FFmpeg | `/opt/homebrew/bin/ffmpeg` |
| Node.js | `/opt/homebrew/bin/node` |

若安装位置不同，在下载设置中填写实际路径。用浏览器助手选择媒体格式、音轨与字幕，再提交下载。直播和 DRM 保护内容不在支持范围。详细支持与恢复方式见 [媒体说明](../MEDIA_SNIFFER.md)。

## 路径规则与校验

### 为本次下载选择路径规则

在设置的路径规则中，按域名、MIME、扩展名或组合条件设置保存目录，并调整顺序。规则默认关闭；创建新任务时，还需勾选 **「为本次下载冻结保存路径」** 才会使用。

规则作用于本次下载的保存根。任务受理后保留该次路径决定，修改规则不会移动已有任务；多文件任务保持成员的相对结构。支持的创建流程可先预览路径，预览本身不创建任务。不同协议由当前下载服务确认是否支持，网盘创建流程不提供同样的路径预览。

### 可选 SHA-256

手动创建**单个直接 HTTP(S)** 下载时，填写发布者提供的 SHA-256。应用下载后按该摘要核对，再确认成品；普通下载不强制填写摘要。

此选项不适用于磁力、网盘分享、媒体解析或多链接批次，也不与自动加种、自动解压组合使用。创建页会说明不支持的组合。[校验能力文档](VERIFIED_HTTP_COMPLETION.md) 提供开发者接口细节。

### 按协议恢复

暂停后使用「继续」恢复原任务。任务失败时按提示处理，例如检查网络、回原网页更新资源或重新同步网盘登录，再按当前协议提供的操作恢复或重试。HTTP 续传需源站支持 Range。

## 网盘登录与文件选择

可粘贴分享链接，或在支持的网盘网页选择文件与目录后交给 App。百度、夸克已有真实账号文件与目录下载记录；其余平台的受控测试与真实账号状态详见 [能力矩阵](../NETDISK_PROVIDERS.md)。

百度和夸克可选择在本机记住账号，凭据由 macOS 钥匙串保管。临时登录只在本次会话中有效。如果升级后钥匙串无法读取或登录过期，请在原网盘页面登录原账号，再同步浏览器。勾选「需要时临时转存」才授权本次转存；支持的已验证账号可另行选择以后默认勾选。

## MCP：先读取，再按需授权

包内 Helper 默认提供任务列表、任务详情、进度、统计、错误五个读取工具；没有对应观测的数据会表示不可用，不以零代替。

创建、暂停、继续三个写工具默认关闭。需要由可信本机启动配置显式提供 policy，并由 App 确认授权的数据集、允许的输出根、任务 ID 和网络范围。当前创建只接受 HTTP(S)；新建任务不会自动进入允许控制的任务列表。

配置路径、安装 Helper 与授权细节集中在 [MCP Helper 指南](../cmd/kownload-mcp/README.md)。请让 App 与 Helper 来自配套版本；不要把凭据直接放进聊天或 MCP 工具参数。

## 从源码构建

使用 [config/release.json](../config/release.json) 指定的工具链版本；当前为 Go 1.26.11、Flutter 3.41.2，并需要 Xcode 26+ 与 CocoaPods。

在干净且已提交的仓库中运行：

```sh
export GO_BIN="/absolute/path/to/go/bin/go"
export FLUTTER_BIN="/absolute/path/to/flutter/bin/flutter"
scripts/macos-frontend-build.sh --preview --output /tmp/kownload-candidate-dist
```

脚本从当前提交导出源码，重新编译应用组件并生成独立预览候选，不读取已安装 App。预览包不要安装到 Applications。正式构建、对应源码和发行文件说明见 [构建与发行](RELEASING.md)。

[返回主页 ↑](../README.md)

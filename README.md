<a id="readme-top"></a>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/kownload-hero-dark.webp">
  <source media="(prefers-color-scheme: light)" srcset="docs/images/kownload-hero-light.webp">
  <img src="docs/images/kownload-hero-light.webp" width="100%" alt="kownload 2.0.0 的轻面板。粘贴链接，选择保存目录，查看最近三项下载。">
</picture>

<div align="center">

# kownload 2.0.5

**Mac 菜单栏里的下载管理器。按 ⌃⌥D，粘贴链接，回车开始。**

[**下载 macOS 版**](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/kownload-v2.0.5-macos-arm64.dmg)　·　[**看 21 秒演示**](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.0/kownload-2.0.0.mp4)　·　[安装指南](#安装)　·　[更新说明](https://github.com/kbwumin13-sudo/kownload/releases/tag/v2.0.5)　·　[English](README.en.md)

macOS 12+　 /　 Apple Silicon　 /　 [GPL-3.0](LICENSE)

</div>

**2.0.5 改进了 BT 单源断流恢复。** 在同一组 32–64 MiB 的受控测试中，从提交到校验通过的中位用时由 4.12 秒降至 2.05 秒。纯磁力仍默认使用内置引擎，公开 v1 纯磁力可按任务选择已安装的 qBittorrent。[查看各类下载实测和失败样本](docs/performance-2.0.5.md) · [使用条件](docs/GETTING_STARTED.md#qb)

<a id="界面演示"></a>

## 下到哪儿了？看一眼就知道

下载一个大文件时，菜单栏会显示实时速度和进度。想看细节，就从轻面板点「全部下载」，选中任务，按 **⌥⌘I** 打开检查器。

<a href="https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.0/kownload-2.0.0.mp4">
  <img src="docs/images/kownload-motion.webp" width="100%" alt="BT 检查器动图：蓝色分片随校验推进逐渐连成一条，完成后变为绿色。点击查看完整演示。">
</a>

**HTTP** 可以看每条连接收到了哪些字节，指向进度条就能查看范围。**BT** 的蓝色块表示已校验的分片，分散的蓝块会逐渐连起来。内核没有提供具体位置时，检查器会标出「比例估算」。

[观看完整演示 · MP4](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.0/kownload-2.0.0.mp4)　<sub>使用 2.0.0 的界面组件与示例任务逐帧渲染。片中速率仅用于展示界面变化。</sub>

<a id="功能"></a>

## 一个面板，接住四种常用下载

| 你手里有 | 怎么开始 |
|---|---|
| 一个链接，或整页下载地址 | 粘贴 HTTP(S) 地址。多行链接先预览，只提交勾选项。单条直链还可填写发布者提供的 SHA-256。 |
| 磁力链接、种子或 ED2K 链接 | 直接粘贴，或从访达拖入种子。磁力迟迟拿不到清单时，可在详情里补充匹配的原种子，继续原任务。 |
| 一个网页视频 | 在轻面板点「预览网页媒体」，从解析出的画质和音轨里选。浏览器助手还可以发现页面中的视频、音频和字幕。 |
| 一份网盘分享 | 打开文件夹，勾选需要的文件。返回上层后保留选择，能一起查看已知大小，再确认下载。 |

<p align="center">
  <img src="docs/images/kownload-downloads.webp" width="92%" alt="下载列表与顶部检查器。右上角搜索，任务行最右侧是暂停或继续。">
</p>

### 下载多了，也能找回那一个

- **⌘F** 搜索文件名，**Esc** 收起搜索。用方向键选中已完成的本地文件，按空格快速查看。
- **按批次核对**。网盘目录改了名字，可以重新关联本地目录，先看缺哪些文件，再选择要补的项。
- **按住删除，松手取消**。确认前可选择是否保留本地文件。面板、分段控件和进度条响应系统的「减少动态效果」和「降低透明度」。

<a id="安装"></a>

## 安装与升级

1. 下载 [kownload 2.0.5 · macOS arm64](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/kownload-v2.0.5-macos-arm64.dmg)。升级时先退出旧版，再把应用拖进「应用程序」，保留原数据目录。
2. 打开 kownload，选择保存位置。默认常驻菜单栏。想在程序坞和 ⌘Tab 中看到它，可在「通用」里开启。
3. 按 **⌃⌥D** 唤起轻面板。这个快捷键可以重新录制。**⌘N** 新建下载，**⌘,** 打开设置。

应用采用 ad-hoc 签名，尚未经过 Apple 公证。首次打开可能需要在「系统设置 → 隐私与安全性」中确认。升级后若原有网盘登录无法从钥匙串读取，请用原账号同步浏览器登录。

[使用指南](docs/GETTING_STARTED.md)　·　[校验文件](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/SHA256SUMS.txt)　·　[对应源码与依赖](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/kownload-v2.0.5-source.tar.gz)

<a id="浏览器助手"></a>

### 从 Chrome 和 Edge 接管下载

[下载配套助手 0.6.1](https://github.com/kbwumin13-sudo/kownload/releases/download/v2.0.5/kownload-browser-helper-0.6.1-2.0.5.zip) 并按 [连接指南](browser-media-extension/README.md#安装与首次连接) 加载。可以预览选中的链接，或授权接管可识别的普通 HTTP(S) GET 下载。其余下载继续由浏览器处理。

<a id="支持范围"></a>

## 使用前值得知道的几件事

- **网页媒体**需要另装 yt-dlp、FFmpeg 和 Node.js。支持 HLS、DASH 等常见格式，直播和 DRM 保护内容不在支持范围。[配置媒体工具](docs/GETTING_STARTED.md#网页媒体)
- **网盘**已适配百度、夸克、阿里、天翼、迅雷、UC、光鸭、移动和 123。百度与夸克有真实账号验收记录，其余七盘的验证以受控接口测试为主。支持的账号可选择在本机记住登录。临时转存需要单独授权。[查看网盘能力](NETDISK_PROVIDERS.md)
- **续传与校验**取决于来源和协议。HTTP 续传需要源站支持 Range。可为本次任务预览并冻结保存路径，规则变更不会移动已受理的任务。[路径与校验说明](docs/GETTING_STARTED.md#路径规则与校验)
- **本机 MCP 助手**默认只读，可查询任务、进度、统计和错误。创建、暂停、继续需要单独配置权限。[接入指南](cmd/kownload-mcp/README.md)

## 开源与反馈

kownload 基于 [Gopeed](https://github.com/GopeedLab/gopeed) v1.9.3 的 Go 内核和 Flutter 应用继续开发。从 **2.0.0** 起使用独立版本号。目前提供 Apple Silicon Mac 安装包，仓库保留其他平台源码。应用仅提示更新并打开发布页，不会自动下载安装。

[提交问题](https://github.com/kbwumin13-sudo/kownload/issues)　·　[构建与发行](docs/RELEASING.md)　·　[第三方许可](THIRD_PARTY_NOTICES.md)　·　[上游资料](docs/GOPEED_UPSTREAM.md)　·　[回到顶部 ↑](#readme-top)

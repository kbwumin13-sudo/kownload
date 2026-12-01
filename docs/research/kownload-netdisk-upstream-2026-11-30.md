# Kownload 网盘下载上游调研

截至 2026-11-30 10:48（北京时间），对照 GitHub 发布记录、分支、提交和议题，以及服务商文档与扩展源码。下文 GitHub 发布日期按 UTC。范围为用户已获授权的盘内文件和分享文件，覆盖会话、转存、下载与失败恢复。上游源码与文档结论来自静态核验，实际账户权益、各网盘当前在线成功率和速度仍须实测。

## 结论

- **LinkSwift 用来跟踪网页改版和兼容故障。** 百度新版分享页的关键修正在其默认开发分支 `dev`，GitHub 最新正式版仍为 2 月发布的 `v1.1.3`。Kownload 可参考新版选区、挂载和错误表现，为自己的浏览器入口维护回归样例。 [正式发布](https://github.com/hmjz100/LinkSwift/releases/tag/v1.1.3) · [分支比较](https://github.com/hmjz100/LinkSwift/compare/main...dev) · [维护者的百度适配提交](https://github.com/hmjz100/LinkSwift/commit/4f0c814011abf0bcb2b2ee6db743b361e62f3f06)
- **优先保留 Kownload 的原任务恢复链路。** 上游提供了延迟取链、过期刷新、分桶限流、驱动能力声明等对照。原任务 ID、保存路径、断点和转存副本归属应由 Kownload 在桌面下载生命周期内维护。Gopeed 扩展可供验证接口设计，OpenList 可作为用户自管的可选 WebDAV 来源。 [Kownload 网盘服务](../../internal/netdisk/service.go) · [Kownload 下载恢复](../../pkg/download/recovery_retry.go) · [Gopeed 扩展开发](https://docs.gopeed.com/dev-extension.html) · [OpenList WebDAV](https://doc.oplist.org/guide/advanced/webdav)
- **百度官方接口可以另行做接入原型。** 盘内下载取决于应用、用户与目录授权，分享下载有单独的分享权限，分享转存是需要开通的付费异步能力。三条链路应分别验证生产应用权限和普通账号表现。 [权限与配额](https://pan.baidu.com/union/doc/使用入门/权限与配额/) · [盘内下载](https://pan.baidu.com/union/doc/基础网盘服务/下载/) · [获取分享下载地址](https://pan.baidu.com/union/doc/基础网盘服务/文件分享服务新/获取分享下载地址/) · [分享文件转存](https://pan.baidu.com/union/doc/基础网盘服务/文件分享服务新/分享文件转存/)

## LinkSwift 正式版、开发分支和议题

| 核对项 | 结果 | 一手来源 |
| --- | --- | --- |
| 仓库 | 网盘脚本的维护仓库为 `hmjz100/LinkSwift`，AGPL-3.0。GitHub 对 `OneClickRun/LinkSwift` 的仓库查询返回 404。 | [维护仓库](https://github.com/hmjz100/LinkSwift) · [许可证](https://github.com/hmjz100/LinkSwift/blob/8ec812da153f1cf02957d6c8b5ea3cb4ec85e003/LICENSE) |
| 最新正式版 | `v1.1.3`，2026-02-18 发布。标签和 `main` 均为 `9fb5b9c`，提交日期 2026-02-16。发布说明列出 IDM 客户端设置、链接缓存及提示优化、当时的百度分享页适配。正式版 README 列八个网盘。 | [正式发布](https://github.com/hmjz100/LinkSwift/releases/tag/v1.1.3) · [main 提交](https://github.com/hmjz100/LinkSwift/commit/9fb5b9c7a069a02b335788b1352d107c7308a6f6) · [正式版 README](https://github.com/hmjz100/LinkSwift/blob/v1.1.3/README.md) |
| 默认分支和金丝雀 | 公开分支为 `main` 和 `dev`。默认 `dev` 位于 2026-11-28 的 `8ec812d`，脚本版本 `1.1.4`，README 标为测试版，新增光鸭后列九个网盘。GitHub 比较显示相对 `main` 领先 49、落后 2 个提交。 | [公开分支](https://github.com/hmjz100/LinkSwift/branches) · [分支比较](https://github.com/hmjz100/LinkSwift/compare/main...dev) · [固定版本 README](https://github.com/hmjz100/LinkSwift/blob/8ec812da153f1cf02957d6c8b5ea3cb4ec85e003/README.md) |
| 百度新版分享页 | `1927899` 适配 v2 样式，`4f0c814` 适配分享流程，`3ebdd12` 继续修正 v2 初始化按钮。维护者在 #533 和 #557 指明以 `4f0c814` 完成适配并关闭两项 PR。#532 标记完成，11 月 29 日新报的 #584 仍开。 | [样式提交](https://github.com/hmjz100/LinkSwift/commit/192789966834ecffcf21f1d9c96f2849bf6baa59) · [分享适配](https://github.com/hmjz100/LinkSwift/commit/4f0c814011abf0bcb2b2ee6db743b361e62f3f06) · [初始化按钮](https://github.com/hmjz100/LinkSwift/commit/3ebdd12c526d572334cbe1c6e8eb6943d2a7db9b) · [PR #533](https://github.com/hmjz100/LinkSwift/pull/533) · [PR #557](https://github.com/hmjz100/LinkSwift/pull/557) · [Issue #532](https://github.com/hmjz100/LinkSwift/issues/532) · [Issue #584](https://github.com/hmjz100/LinkSwift/issues/584) |
| 其他兼容情况 | 11 月 29 日夸克取链登录提示 #585 仍开。UC 交给 ABDM 后出现 403 的 #582 已关闭，维护者指向 `8ec812d` 的请求上下文传递修复。百度 #539 的维护者回复建议走用户有权限的盘内转存下载。 | [Issue #585](https://github.com/hmjz100/LinkSwift/issues/585) · [Issue #582](https://github.com/hmjz100/LinkSwift/issues/582) · [UC 修复](https://github.com/hmjz100/LinkSwift/commit/8ec812da153f1cf02957d6c8b5ea3cb4ec85e003) · [Issue #539](https://github.com/hmjz100/LinkSwift/issues/539) |
| 尚未合并的方向 | Gopeed 推送 #367、下载任务适配器 #545、百度批次错误与阿里云盘按文件隔离 #522、百度 cURL 目录层级 #576、夸克自有目录递归 #480 均为开放 PR。其功能和测试结果来自提交者说明。 | [PR #367](https://github.com/hmjz100/LinkSwift/pull/367) · [PR #545](https://github.com/hmjz100/LinkSwift/pull/545) · [PR #522](https://github.com/hmjz100/LinkSwift/pull/522) · [PR #576](https://github.com/hmjz100/LinkSwift/pull/576) · [PR #480](https://github.com/hmjz100/LinkSwift/pull/480) |

建议用 LinkSwift 的提交和报告维护网页兼容用例，重点覆盖入口挂载、选区、同一分享页面会话和逐文件错误。#584 的模板勾选与填写的 `1.1.3` 存在差异，当前证据只能确认它是一项待核查的按钮报告。#585 同样只有用户报告。已关闭的 #510 记录过失败响应沿成功路径处理、被写入直链缓存的问题，适合保留错误响应和重试的回归用例。README 对接口来源的表述属于项目自述，各服务商的开放资格以各自的官方文档与实际审批为准。 [Issue #584](https://github.com/hmjz100/LinkSwift/issues/584) · [Issue #585](https://github.com/hmjz100/LinkSwift/issues/585) · [Issue #510](https://github.com/hmjz100/LinkSwift/issues/510) · [LinkSwift README](https://github.com/hmjz100/LinkSwift/blob/8ec812da153f1cf02957d6c8b5ea3cb4ec85e003/README.md)

## OpenList、Gopeed 扩展与其他开源实现

| 项目 | 已核实能力和对 Kownload 的用途 | 一手来源 |
| --- | --- | --- |
| **OpenList `v4.2.10`**，2026-11-19 | AGPL-3.0，多存储/WebDAV 服务。驱动把目录 `List`、下载 `Link`、可选写操作分开。链接模型包含请求头、Range 读取器、缓存有效期与并发参数。WebDAV 读取可单独授权，下载可按驱动策略重定向或经服务代理。适合接入用户自管的只读存储，代理模式的吞吐受中转网络影响。 | [发布](https://github.com/OpenListTeam/OpenList/releases/tag/v4.2.10) · [驱动接口](https://github.com/OpenListTeam/OpenList/blob/v4.2.10/internal/driver/driver.go) · [链接模型](https://github.com/OpenListTeam/OpenList/blob/v4.2.10/internal/model/args.go) · [WebDAV 权限](https://doc.oplist.org/guide/advanced/webdav) · [代理策略](https://doc.oplist.org/guide/drivers/common) |
| **OpenList 百度、夸克与阿里云盘** | 百度个人盘驱动有官方 OAuth 取链与令牌刷新路径，v4.2.8 起补充触发刷新条件。v4.2.10 驱动树列有 `baidu_netdisk` 和 `baidu_photo`，独立的百度分享挂载尚无对应证据。夸克文档称旧驱动基于逆向且不主动维护，并明确说明 `Open` 名称所指的接口缺乏公开文档。阿里云盘 Open 文档另有正式授权和自有应用配置。 | [v4.2.10 驱动目录](https://github.com/OpenListTeam/OpenList/tree/v4.2.10/drivers) · [百度驱动](https://github.com/OpenListTeam/OpenList/blob/v4.2.10/drivers/baidu_netdisk/util.go) · [百度刷新 PR](https://github.com/OpenListTeam/OpenList/pull/3232) · [夸克文档](https://doc.oplist.org/guide/drivers/quark) · [阿里云盘 OAuth 文档](https://doc.oplist.org/guide/drivers/aliyundrive_open) |
| **Gopeed `v2.0.0`**，2026-11-25 | GPL-3.0。扩展用 `onResolve` 把来源解析成资源列表。v2 扩展增加任务启动与错误事件修改请求的能力，修正扩展请求保留认证头和卡住事件的取消。这些接口适合作为 Kownload 延迟取链和恢复的设计对照，移植前须确认 Kownload 当前扩展宿主契约。 | [发布](https://github.com/GopeedLab/gopeed/releases/tag/v2.0.0) · [扩展开发](https://docs.gopeed.com/dev-extension.html) · [请求修改 PR](https://github.com/GopeedLab/gopeed/pull/1538) |
| **Gopeed 百度扩展** `monkeyWie/gopeed-extension-baiduwp` | README 将分享链接方案标为已失效，支持 OAuth 自有网盘首页目录，默认只解析当前层。源码在 `onStart` 才取真实下载链接。README 的 4 连接是该扩展的经验建议，普通账号速度一并受百度套餐影响。GitHub 无正式 Release，仓库未声明可供直接复用的开源许可证。 | [固定版本 README](https://github.com/monkeyWie/gopeed-extension-baiduwp/blob/db303e26a45ae974fc8053d8a68c930db1c4fbb4/README.md) · [事件实现](https://github.com/monkeyWie/gopeed-extension-baiduwp/blob/db303e26a45ae974fc8053d8a68c930db1c4fbb4/src/index.js) · [发布页](https://github.com/monkeyWie/gopeed-extension-baiduwp/releases) |
| **Gopeed 夸克扩展** `muyan556`、`iGwkang` | 两个 MIT 仓库均使用用户会话，并在 `onStart` 检查链接过期。后者将自己盘内目录和分享分开，支持递归目录、保留相对路径和分批转存，清理策略影响过期时能否复用副本。适合对照逐文件身份、会话更新时机和清理后的恢复行为。 | [muyan556 源码](https://github.com/muyan556/gopeed-extension-quark/blob/b179dde5a85d532b8e7e0b8d5acd476175fefcc3/src/index.js) · [iGwkang README](https://github.com/iGwkang/gopeed-extension-quark/blob/d99ecb4bac479b77af6300a551119a0b3ec947f3/README.md) · [iGwkang 启动阶段](https://github.com/iGwkang/gopeed-extension-quark/blob/d99ecb4bac479b77af6300a551119a0b3ec947f3/src/quark/start.js) |
| **AList、BaiduPCS-Go、rclone** | AList `v3.66.0` 是另一套 AGPL-3.0 自托管文件列表和 WebDAV 服务。BaiduPCS-Go `v4.0.2` 是 Apache-2.0 的百度盘 CLI 对照，README 声明支持目录下载、续传、单文件并行和分享转存。rclone `v1.76.0` 适合标准 WebDAV 测试，文档将传输并发、元数据检查并发和每秒请求限额分别控制。 | [AList 发布](https://github.com/AlistGo/alist/releases/tag/v3.66.0) · [BaiduPCS-Go 发布](https://github.com/qjfoidnh/BaiduPCS-Go/releases/tag/v4.0.2) · [BaiduPCS-Go README](https://github.com/qjfoidnh/BaiduPCS-Go/blob/v4.0.2/README.md) · [rclone 发布](https://github.com/rclone/rclone/releases/tag/v1.76.0) · [rclone WebDAV](https://rclone.org/webdav/) · [rclone 并发与限流](https://rclone.org/docs/#performance) |

两个近期 OpenList 修正值得写进测试样例。v4.2.10 的夸克驱动修正哈希算法标记，客户端需要先确认服务商定义再使用云端摘要。主分支 `ef02ff0` 为移动云盘链接补上过期时间，说明统一缓存需要每个驱动提供有效期。 [夸克哈希 PR](https://github.com/OpenListTeam/OpenList/pull/3340) · [移动云盘过期 PR](https://github.com/OpenListTeam/OpenList/pull/3362)

## 平台权限与下载约束

- **百度盘内 OAuth。** 百度 2026-07-03 版《权限与配额》按 AppId 和用户授权分配权限，默认应用目录在 `/apps`，其他目录以用户实际授权为准。未通过上线审核的应用用于开发测试，公开表格列出 10 次/小时与 10 个用户，正式配额按审核结果分配。9 月版盘内下载文档给出 8 小时链接有效期、重定向、Range 和链接过期的处理约定。该页说明浏览器下载大于 50 MB 的文件须走原生软件或 App。百度 FAQ 将速度与账号身份关联，OpenList 旧文档里的请求头和大小经验应以百度对应接口的新文档为准。 [百度权限与配额](https://pan.baidu.com/union/doc/使用入门/权限与配额/) · [百度盘内下载](https://pan.baidu.com/union/doc/基础网盘服务/下载/) · [百度下载 FAQ](https://pan.baidu.com/union/doc/faq/下载/)
- **百度分享。** 官方《获取分享下载地址》列出需要分享权限、提取码验证、分享者许可、文件归属及大文件或目录需先转存等条件。《分享文件转存》为付费接口，目标必须是当前授权用户的可写目录，异步任务 ID 需通过查询确认结果。Kownload 的浏览器授权链路应单独识别登录、验证、分享失效、空间不足、服务商拒绝和可重试网络失败。官方接口错误码与网页接口错误码分别记录。 [下载地址](https://pan.baidu.com/union/doc/基础网盘服务/文件分享服务新/获取分享下载地址/) · [异步转存](https://pan.baidu.com/union/doc/基础网盘服务/文件分享服务新/分享文件转存/)
- **夸克与其他平台。** 夸克官方展示桌面端与官方渠道的 Agent 接入。此次未核实面向通用第三方下载器的公开夸克文件 API 契约、申请资格和商业授权，社区驱动的存在只证明其作者发布了实现。123 云盘官方公开展示开发者能力，本次未核实其下载接口的资质和配额。 [夸克官方](https://pan.quark.cn/) · [OpenList 夸克文档](https://doc.oplist.org/guide/drivers/quark) · [123 云盘官网](https://www.123pan.com/)

## Kownload 的衔接重点

Kownload 的归属文件记录 LinkSwift 正式源码 `9fb5b9c` 与开发参考 `88f775d`，百度 11 月新版分享提交晚于该开发参考。OpenList 参考提交为 `482464c`，同一比较基点上的 `v4.2.10` 领先 46 个提交。现有提供商文档已记录逐文件匹配和转存所有权规则，可把本报告的上游差异作为回归用例的补充。 [LinkSwift 归属与固定版本](../../third_party/linkswift/NOTICE.md) · [Kownload 提供商说明](../../NETDISK_PROVIDERS.md) · [LinkSwift 开发分支差异](https://github.com/hmjz100/LinkSwift/compare/88f775d84a57764def07a32da9457cf3043ad11b...8ec812da153f1cf02957d6c8b5ea3cb4ec85e003) · [OpenList 差异](https://github.com/OpenListTeam/OpenList/compare/482464c2affc5eeba5d4a25bb272aeb352ec5918...v4.2.10)

当前工作树注册九个网盘，提供商契约定义列表、解析、转存和清理，自动转存能力由各提供商实现。浏览器会话保存在内存，延迟解析和转存回执由网盘服务编排。夸克和 UC 在当前会话内按分享范围复用已取得的授权数据。百度工作树的显式转存恢复使用原任务上的映射，并留存先前账号的副本回执归属。这些机制来自静态阅读。 [提供商注册](../../internal/netdisk/providers.go) · [网盘接口与持久化说明](../../NETDISK.md) · [会话缓存](../../internal/netdisk/service_session_cache.go) · [延迟解析](../../internal/netdisk/service_deferred.go) · [百度转存恢复](../../internal/netdisk/service_copy_recovery.go)

**百度新版勾选。** LinkSwift 的 `4f0c814` 在 Vue `ListView` 通过 `files` 和 `isSelected` 取多文件选择，在单文件页读取 `ShareHeader` 或预览组件。Kownload 当前未提交补丁用新版列表的 `.JS-list-view-item`、勾选状态和 `data-file-key`，与 `locals.file_list` 按文件 ID 相交。这三个步骤与未合并的 #533 diff 直接重叠，Kownload 额外识别 ARIA 和原生勾选控件。在同一分享初始化目录时，助手还允许先同步会话，目录可由后端继续读取。LinkSwift 的 `3ebdd12` 处理脚本自己的「点我点亮」按钮，Kownload 这一链路由桌面应用和浏览器助手发起。 [LinkSwift 维护者实现](https://github.com/hmjz100/LinkSwift/commit/4f0c814011abf0bcb2b2ee6db743b361e62f3f06) · [PR #533 diff](https://github.com/hmjz100/LinkSwift/pull/533/files) · [LinkSwift 点亮按钮](https://github.com/hmjz100/LinkSwift/commit/3ebdd12c526d572334cbe1c6e8eb6943d2a7db9b) · [Kownload 选区](../../browser-media-extension/netdisk-page.js) · [Kownload 同步](../../browser-media-extension/netdisk.js)

**UC 下载认证传递。** LinkSwift 的 `8ec812d` 在个人盘与分享下载的结果中补上 Cookie，继续携带原有 UA 与客户端提示头，修的是外部下载器交接。Kownload 的 UC 适配器已将 UC UA 与 `Sec-Ch-Ua` 和解析结果交给内置 HTTP；通用下载描述按目标域合并 Cookie，HTTP 子任务绑定到对应下载来源。源码已覆盖同类认证传递缺口，保留现有的目标域约束即可。真实 UC 账号的 403 与客户端行为仍待验证。 [LinkSwift UC 提交](https://github.com/hmjz100/LinkSwift/commit/8ec812da153f1cf02957d6c8b5ea3cb4ec85e003) · [Kownload UC 适配](../../internal/netdisk/provider_quark_uc.go) · [下载描述](../../internal/netdisk/providers.go) · [内置 HTTP 交接](../../internal/protocol/netdisk/fetcher.go) · [HTTP 凭据边界](../../internal/protocol/http/auth_context.go)

1. **浏览器适配按分享验证。** 用保存的页面结构样例覆盖百度新版勾选、空目录、元数据缺失和登录后恢复。会话匹配用提供商、分享身份、提取码、账号和浏览器上下文，碰到服务商要求验证时由用户在对应页面完成。 [Kownload 浏览器助手](../../browser-media-extension/netdisk-page.js) · [Kownload 会话缓存](../../internal/netdisk/service_session_cache.go) · [LinkSwift v2 适配](https://github.com/hmjz100/LinkSwift/commit/4f0c814011abf0bcb2b2ee6db743b361e62f3f06)
2. **解析并发和文件传输并发独立控制。** 排队开跑时再获取短期链接，按文件 ID 写回结果。只对可刷新链接执行有限刷新，遇到 429 按 `Retry-After` 或已有节流策略等待。续传核对实际 `206`、内容范围和对象身份，响应退回整文件时重新确认写入策略。比较并发配置时用同账号、同文件集合与相近网络条件，分别记录首文件开始时间、整批用时、请求数、错误数和完整性。 [Gopeed 扩展事件](https://docs.gopeed.com/dev-extension.html) · [rclone 文档](https://rclone.org/docs/#tpslimit-float) · [HTTP Range 与 Partial Content](https://www.rfc-editor.org/rfc/rfc9110.html#section-14) · [HTTP 429](https://www.rfc-editor.org/rfc/rfc6585.html#section-4)
3. **转存以副本回执和本地文件为准。** 保存原始文件与副本的明确对应关系，异步转存确认终态后再取链。恢复核对副本归属和实际存在性，保持原任务的保存路径和已有断点。清理仅处理本任务可核实的副本，并记录结果。最终验收检查原路径文件的字节数与提供商可验证的校验值。 [Kownload 延迟转存](../../internal/netdisk/service_deferred.go) · [Kownload 原任务重试](../../pkg/download/recovery_retry.go) · [百度异步转存](https://pan.baidu.com/union/doc/基础网盘服务/文件分享服务新/分享文件转存/)

上游没有提供同文件、同账号和同网络的横向测速，可用性和吞吐均待本机实测。后续适合分别量化网页会话同步、目录解析、首字节、整批耗时与重试恢复，以避免把短链刷新、网盘账号限速和本地下载引擎瓶颈混作同一指标。

## 本轮修改与验证

- 粘贴百度或 123 云盘分享时，先尝试复用同一分享已授权的会话。没有匹配会话时用访客权限浏览、翻页和选择文件，下载前再登录。目录网络错误留在列表上重试。提取码、登录或浏览器验证错误才打开同步设置。 [服务入口](../../internal/netdisk/service.go) · [确认界面](../../ui/flutter/lib/app/modules/create/views/netdisk_view.dart)
- 手动选择多个分享文件与选择分享目录都先创建任务，再由下载槽位逐文件取链。批次沿用持久化的原文件清单、断点校验、转存回执与归属校验。单文件仍可在确认阶段立即反馈取链或账号错误。 [批次准备](../../internal/netdisk/service.go) · [批次恢复及转存](../../internal/netdisk/service_deferred.go)
- 取链遇到 HTTP 429 或 503 时，已有账户级节流器记录 `Retry-After`。可在短冷却后重放的取链自动试一次，持续拒绝与超出短冷却的首次拒绝保留错误。云端创建、转存和删除不会因此进入自动重放。另修复网盘异步启动 HTTP 子任务时的写入完成通道竞态，在报告子任务结果前等待实际写入结束。 [API 限流与取链](../../internal/netdisk/client.go) · [HTTP 写入完成](../../internal/protocol/http/wait_context.go)

### 批量端到端耗时

同一台机器和 Go 1.25.4，基线是 `93e90b67` 加本轮开始前已有的工作树改动。隔离核心交替跑三对 A/B、B/A、A/B。每批 18 个 64 KiB 文件，取链每个注入 150 ms，5 个任务槽。计时从确认提交到任务完成，逐文件比对内容，共 108 次文件交付。耗时为三次运行中位数。 [原始计时](../../artifacts/netdisk-optimization-20261130/batch-timing.txt) · [试验代码](../../artifacts/netdisk-optimization-20261130/timing_probe_test.go)

| 阶段 | 基线 | 本轮 |
| --- | ---: | ---: |
| 准备阶段取链请求 | 18 | 0 |
| 任务全部入队 | 2.727 秒 | 6.34 毫秒 |
| 首个文件完成 | 2.737 秒 | 0.167 秒 |
| 整批全部完成 | 2.749 秒 | 0.639 秒 |
| 整批取链总数 | 18 | 18 |

整批耗时降低约 77%，收益来自并行取链和传输重叠。大文件、低取链延迟或账户限速环境的收益仍需单独测量。网盘任务已经复用 HTTP 内核的 Range、传输连接池及自适应调度。取链请求另有按账户隔离的 API 池和冷却预算。本轮依据测得瓶颈调整取链时机，跨 CDN 的候选节点收益和账号带宽上限缺少同账号样本。 [基线计时](../../artifacts/netdisk-optimization-20261130/batch-timing.txt) · [网盘 HTTP 子任务](../../internal/protocol/netdisk/fetcher.go) · [API 连接复用](../../internal/netdisk/client.go)

### 真实服务与官方客户端对照

公开样本为 Ventoy `1.1.18` Linux 包，20,320,548 字节。发布方列出了百度、123 云盘和山东大学 HTTP 镜像，并给出文件 SHA-256。 [Ventoy 官方下载页](https://www.ventoy.net/cn/download.html) · [GitHub 发行资产](https://github.com/ventoy/Ventoy/releases/tag/v1.1.18)

| 路径 | 实际结果 |
| --- | --- |
| Kownload 访客访问 123 云盘 | 从列根目录到选中目标约 0.56 秒，返回文件大小正确。无账户凭据取链时，服务端明确要求登录。 |
| Kownload 访客访问百度网盘 | 从列根目录到选中目标约 4.91 秒，返回文件大小正确。无账户凭据试验取得地址，最终传输返回 HTTP 403。 |
| 百度官方网页到客户端流程 | 隔离浏览器中选择同一文件的「普通下载」后出现登录页，提示可以通过已登录的官方客户端直接登录。未发生已认证文件交付。 |
| 同一公开文件的山大 HTTP 镜像 | Kownload 单连接 1.44 秒、curl 1.03 秒、aria2 最多四连接 4.05 秒。三份均与发布方 SHA-256 一致。各工具为单次先后测量，不能据此排名。 |

本次实测确认访客预览独立于下载权限。百度 403 的具体限制原因未经账号和接口对照确认。官方客户端、LinkSwift 加外部下载器、Kownload 的同账号下载完赛时间仍缺有权限的配对样本。 [公开样本探针](../../artifacts/netdisk-optimization-20261130/public-probe.txt) · [百度官方流程记录](../../artifacts/netdisk-optimization-20261130/official-flow.txt)

### 恢复、会话与架构选择

现有原任务恢复优先复用原 ID、保存路径和只对该文件生效的校验信息。过期直链、断点、队列限流、重启回执与同账号副本的验证覆盖继续保留。浏览器凭据留在内存，应用重启后需要来自浏览器的新授权。如需在重启后恢复会话，百度官方 OAuth 可以单独验证用系统凭据库保存可撤销的刷新令牌。浏览器授权继续由扩展在原来源或用户选定的资料中完成，缺少账号信息时不把另一个浏览器会话用于已转存副本。 [恢复测试覆盖](../../artifacts/netdisk-optimization-20261130/go-race.txt) · [恢复政策](../../NETDISK.md) · [百度权限与配额](https://pan.baidu.com/union/doc/使用入门/权限与配额/)

现阶段保留 Kownload 调度、HTTP 内核、文件身份校验和转存回执。LinkSwift 用于跟踪网页变化，Gopeed 扩展用于核对任务启动和过期处理，OpenList 用于用户已自管的可选 WebDAV 来源。正式更换提供商接口前，以应用实际开通的访问能力、授权续期、同账号端到端耗时和文件校验为准。 [LinkSwift 开发分支](https://github.com/hmjz100/LinkSwift/tree/dev) · [Gopeed 扩展开发](https://docs.gopeed.com/dev-extension.html) · [OpenList WebDAV](https://doc.oplist.org/guide/advanced/webdav)

### 隔离 macOS 预览

预览版以独立 Bundle ID 和空数据目录启动。内置 REST 注册九个提供商，百度和 123 云盘都在访客身份下进入发行目录，读到目标文件的正确大小。实际轻面板输入 123 云盘的带提取码链接后，直接进入目录。进两层目录并勾选 Linux 包，点击「登录后下载」才显示浏览器同步选项，保留原勾选。 [运行记录](../../artifacts/netdisk-optimization-20261130/preview-runtime.txt) · [界面验收](../../artifacts/netdisk-optimization-20261130/preview-gui.txt)

五个相关 Go 包的定向竞态检查、98 项 Flutter 测试及 252 项浏览器助手测试通过。原有全包 `go vet` 对 `pkg/download` 的锁值复制告警在基线也可复现。预览 App 签名和 DMG、浏览器助手、源码归档的 SHA-256 校验通过。 [Go 检查](../../artifacts/netdisk-optimization-20261130/go-race.txt) · [Flutter 检查](../../artifacts/netdisk-optimization-20261130/flutter-tests.txt) · [浏览器助手检查](../../artifacts/netdisk-optimization-20261130/browser-tests.txt) · [包校验](../../artifacts/netdisk-optimization-20261130/preview/SHA256SUMS.txt)

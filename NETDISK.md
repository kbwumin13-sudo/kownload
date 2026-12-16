# 内置网盘下载接口

2026-10-14。正在实现用户确认的 LinkSwift 整合。Main负责模型/service/client/netdisk Fetcher/REST。Provider worker只写 provider实现和测试；Browser worker只写 browser-media-extension；Flutter worker只写 Flutter界面相关文件。保留工作树原改动。

Provider IDs: `baidu aliyun mcloud tcloud xunlei quark uc 123pan guangya`。

公开模型：`pkg/protocol/netdisk/model.go`；provider契约：`internal/netdisk/provider_contract.go`；带cookiejar的API客户端：`internal/netdisk/client.go`。

## REST（助手forward path不带/api/v1）

- GET `/netdisk/providers` -> ProviderInfo[]（含可选 `capabilities`）。
- GET `/netdisk/accounts` -> AccountConnection[]（仅公开元数据，不含密文）；POST `/netdisk/accounts/{id}/verify` 在线核验；PUT `/netdisk/accounts/{id}/default` 设为默认；PUT `/netdisk/accounts/{id}/transfer-policy` 切换自动临时转存许可；DELETE `/netdisk/accounts/{id}` 删除钥匙串凭据并移除连接（保留任务与断点）。
- POST `/netdisk/browser/request` `{source,instanceId?,rememberAccount?,allowAutoTransfer?,reconnectAccountId?}` -> BrowserRequest。
- GET `/netdisk/browser/requests/{id}` -> BrowserRequest；DELETE同一路径取消。
- POST `/netdisk/browser/claim` `{requestId?,sourcePage,instanceId,browser,contextId}` -> null 或 `{request:BrowserRequest,nonce}`。
- POST `/netdisk/browser/capture` `{requestId?,nonce?,capture:Capture}` -> `{sessionId,source,files,accountConnection?}`。无requestId仅用于明确网页用户点击；等待App请求需要nonce及同一instance/context/share绑定。
- POST `/netdisk/list` `{source,sessionId?,accountConnectionId?,cursor?,proxy?}` -> Listing。无会话时优先使用已记住的默认/指定账号打开新分享，再回退到同一分享的内存会话或访客预览。百度与 123 云盘支持访客列目录，结果里的 `sessionId` 为空，下载前仍需浏览器授权。
- POST `/netdisk/prepare` `{source,sessionId?,accountConnectionId?,operationId?,allowTemporaryTransfer?,files,opts,proxy?}` -> `{batchId,operationId?,reqs:CreateTaskBatchItem[]}`。只能在用户确认所选文件后调用；单文件与目录分享统一先持久化批次清单再按槽位取链/转存，相同 `operationId` 幂等返回、意图冲突返回 `operation_conflict`。
- GET `/netdisk/operations/{id}` -> 已受理准备操作的只读查询。
- macOS 默认入口复用准备时的 `operationId`，通过同数据域的持久批次接口创建。响应丢失后按原 ID 查询。
- 新批次只有明确提供 `allowTemporaryTransfer: true` 且持有符合驱动身份要求的账号时才执行必要的转存。百度网页验证错误保留验证流程。
- GET `/netdisk/transfers` -> TransferReceipt[]；POST `/netdisk/transfers/{batchId}/reconcile` 只读核对中断的异步转存任务；POST `/netdisk/cleanup` `{batchId}` 重试完成批次清理。
- POST `/tasks/batch` `{reqs}` 创建prepare返回的任务。

REST标准返回 `{code:0,msg:"",data}`。网盘错误返回 `{code:1,msg:中文信息,data:{reasonCode:login_required|transfer_required|...}}`。不打印原始Cookie/token。Capture鉴权仅内存，公开file及task extra过滤临时认证信息。

App打开选定profile时只在来源URL添加公开相关标识`gopeed_request=<requestId>`，它不是认证或capture权限；nonce仍只在Native桥内返回。未配对请求只接受该标识对应的页面认领，之后绑定instance/context，同instance换document时旋转nonce。任务/来源URL去掉此标识，避免其他profile现有标签抢先认领。

分享默认用所选浏览器的当前个人资料同步。只有打开「选择其他个人资料」时才读取资料名称。同步状态查询遇到本机连接错误或超时时，在同一请求上有限重试。

## 网页选择进入App

捕获session后调用Native `create`（非silent），params：
`{req:{url:sourcePage,protocol:"netdisk",extra:{provider,source,sessionId,files:选中文件}},opts:{}}`。
Flutter以此显示网盘确认及保存位置，调用prepare及tasks/batch。

## Provider实现

`BuiltinProviders() []Provider` 提供全部九类。List支持parentId与cursor；Resolve只映射当前file，Download包括URL/Header/Cookies/File。Transfer返回实际创建ID、专用目录及映射后的Files。Cleanup只能删receipt创建的副本。无可用能力时返回明确错误，不返回假成功。临时转存全批成功才清理，暂停/失败保留；receipt持久化，认证不持久化。

上游固定源码保存在项目根 `artifacts/linkswift-2026-10-14/upstream/`，保留AGPL归属。开发版阿里getFilesUrl批量覆盖错配不可照搬。核心下载复用HTTP Fetcher，以netdisk协议保存原文件身份和断点状态，恢复后需要浏览器重新同步同一账号。


## 大目录准备与启动恢复

目录准备仅递归列举元数据、分页去重及校验路径。分享目录和手动选中的多个分享文件都先创建任务，取得下载槽位后再取链。夸克/UC 在同一内存会话内复用目录遍历学到的分享文件令牌，禁止将其写进任务或批次清单。

目录读取和取链遇到瞬时连接中断、网关不可用或短时限流时最多自动重试一次。HTTP 401 进入登录恢复流程。转存和删除仅沿用各自的回执与完成检查。

分享目录持久化原来源、账号和文件清单；某个成员确实需要转存时，写入转存意图并串行创建一次整批副本，校验 source_id、大小、hash、相对路径及专用目录后映射回原任务。整批成功才清理；转存失败、保存失败及不确定结果保留回执，禁止自动重复转存。批次转存保留原 Prepare 的五分钟操作预算，暂停仍可取消。

浏览器登录仅存在内存，因此启动自动继续仅用于普通下载；网盘任务等待界面重新同步原来源后继续，避免启动时产生大批登录失败。个人文件和分享原文件可以重新验证权限；副本和转存操作仍绑定原账号。现有目录深度 64、文件数 10000 的限制保留。

## 原文件恢复与副本账号

原始个人文件与分享原文件恢复时，以原来源、文件 ID、大小和可用 hash 重新核验，平台下载接口核对当前会话的文件权限。浏览器账号 ID 不可用时，瞬时 Cookie 指纹变化不会使原文件断点失效；只选用用户重新打开该来源同步的会话。转存副本和清理继续要求回执中的原账号，禁止用这一恢复分支处理副本。

本机实际夸克账号接口未直接返回 UID，仅返回 nickname、avatarUri、mobilekps、config；不把昵称或 mobilekps 当成账号 ID。未知稳定 UID 的副本在重新认证后可能需要额外的账号适配，清理保持拒绝状态。真实副本恢复与清理需按 NETDISK_PROVIDERS.md 补验。

## 百度本人分享与旧任务恢复

百度分享取链要求转存时，先用本次目录响应的分享者 ID 和已验证的账号 ID 核对归属。本人分享从个人盘原目录核实文件 ID、名称、路径、大小和可用的 MD5，再按个人文件取链。网页助手未提供路径时，只从相同分享的列表按文件 ID 补全。文件不匹配时停止，禁止按名称猜测或转存。百度返回 -20 时仍须在网页完成验证。

旧版手动转存失败的任务可在原账号重新取到本人原件的下载链接后解除该文件的副本关联。保留旧回执，不重放转存或删除旧目录。已有副本、远端异步任务或未持久化结果时继续原有核对流程。

登录与转存授权分开。确认下载时只显示本批次的临时转存选项，切换登录后重置。历史账号偏好保留在存储中，不代替本次许可。

百度网页登录的个人文件和已确认副本在有远端路径时，先用 `/api/filemetas` 核对身份，再通过固定 HTTPS PCS 下载接口读取这个路径。旧签名接口曾实测返回已失效的地址（31360），元数据中的直链也遇到签名错误（31362），均不作为这一路径的下载依据。只保留文件 ID 的历史请求继续支持旧签名流程。HTTP 子任务在首次请求、跳转及分片请求中保持百度公开下载标识，跨域不传递原站登录信息。

## 日常下载与故障恢复（build 65）

- 日常粘贴分享时复用已连接账号。单个文件会自动选中，按回车确认。百度本人分享不显示转存选项。浏览器只提供文件 ID 和摘要时，从个人盘按原 ID 查询路径，核对文件再读数据。
- 已验证并记住的账号可在确认页选择「此账号以后默认勾选」。旧版登录选项不会开启此默认值，登录也不授予写入许可。新下载仍在确认页显示本次选择，可单独取消。设置中的账号菜单可撤销默认值。
- 预览会话失效时，只有明确绑定的账号可用于恢复。钥匙串不可读时在原窗口提示重新连接，核验原账号后重新加载。不得用其他默认账号替换原任务。
- 目录和取链请求对中断的响应体、暂时性网关错误最多自动补读一次。转存和清理不适用。准备请求丢失响应时只查原操作编号，校验状态、来源、账号和批次后再进入任务受理。
- 网盘任务的「重试」会读取当前数据集和原任务的恢复状态。仅明确点击才提交新的重试请求，不确定结果只查询原操作。登录、流量、转存、文件变化和网络故障分别提示处理方式。

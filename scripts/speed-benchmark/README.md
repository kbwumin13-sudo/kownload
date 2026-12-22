# HTTP 下载测速

在各候选提交上，用同一个 Go 版本和同一份计时探针构建动态库。用相同的 fixture 和场景交替运行各版本。

```sh
go build -tags 'nosqlite speedbench' -buildmode=c-shared -o /tmp/core.dylib ./bind/desktop
go build -o /tmp/speed-fixture ./scripts/speed-benchmark/fixture
python3 -I scripts/speed-benchmark/bench.py --scenario probe-delayed \
  --fixture-bin /tmp/speed-fixture --variant baseline=/tmp/baseline.dylib \
  --variant candidate=/tmp/core.dylib --output /tmp/probe-delayed.json
```

阶段以提交本地 API 为起点。首段是提交至收到首批有效数据，持续传输至收到 90% 的唯一字节范围，尾段至最后一批有效数据，交付阶段至 Core 发布已提交的完成状态。预取纳入计时。采样只用于等待完成和记录自适应状态。下载文件另行检查大小和 SHA-256。

## 持续限流与配对统计

`b2`、`b2-date`、`b2-none` 只拒绝预定次数的 Range 请求。`b2-bucket`、`b2-bucket-date`、`b2-bucket-none` 在整次试验中实施令牌桶，限流来源每秒补充 3 个令牌，突发容量为 3。三个桶场景分别返回 429 与秒数、503 与 HTTP 日期、429 且无 Retry-After。`cooldown-slots` 用一个全局任务槽验证另一来源可以继续。

```sh
python3 -I scripts/speed-benchmark/bench.py --scenario b2-bucket \
  --fixture-bin /tmp/speed-fixture --variant build50=/tmp/build50.dylib \
  --variant build51=/tmp/build51.dylib --pairs 20 --max-pairs 20 \
  --output /tmp/reliability-b2-bucket.json
```

每次试验结束会原子更新输出文件。全部完成后写入 `completed: true` 和汇总。配对顺序 AB、BA 交替。用独立文件补样时，`--pair-offset` 可指定起始配对序号，在合并相同设计的记录后重新统计。

- Runner 先读任务状态、脱敏错误并检查文件大小与 SHA-256，再停止独立 Core 或 App。fixture 排空后才记录最终计数。未排空或没有可信最终计数的结果标记为 `statsIncomplete`，保留原始记录，在汇总中排除。配对分析要求同对的两次试验都有有效证据。
- `taskSuccessRate` 以有效试验的全部预期文件为分母，成功要求任务完成、文件校验通过、完成事件匹配。`batchSuccessRate` 以有效批次为分母。App 重启恢复结果单独计入批次通过条件。结果同时给出来源分组和逐任务失败原因，试验输出使用 fixture 文件名、分类错误和数值，不转存 Core 原始日志或 HTTP 凭据。
- 任务成功率 95% 区间按批次聚类重采样，固定种子，10,000 次。批次成功比例无变化时，使用按批次数作有效样本量的 Wilson 区间，以免全成功或全失败时给出零宽区间。配对差值为后一个变体减前一个变体，区间重采样以整对为单位。配对符号检验排除零差值，差值无变化时不列 bootstrap 区间。
- 成功批次的端到端用时列出 p50 和 p95。截止时间计分对有效但失败的批次使用该场景预先设置的截止秒数，避免快速失败被误报为提速。通过状态与哈希校验的文件仍计入阶段耗时统计，即使同批另有任务失败。
- `server.requestTimeline` 保存 fixture 的请求到达、响应头决策和结束时间，均为相对 `server.epochUnixNs` 的纳秒。Core 的 `budgetTimeline` 使用绝对 UNIX 纳秒。可据此核对冷却下限、单探测与后续恢复的请求次序。计数包含物理连接、请求数、429/503 响应、Retry-After 类型及等待时间、请求占用和发送字节。重复传输字节是已写出的同一 fixture 文件的字节区间重叠，含服务端缓冲和 TCP 在途字节。
- 诊断构建在任务行记录 `retries` 和 `deferrals`。前者计 HTTP 流重试决定，包括共享恢复波次重新排队，后者计任务实际让出运行槽并入队的次数。这两个计数与服务端收到的请求数独立。旧探针缺少的计数用 null 表示。

在 macOS 上可克隆真实 App 验证真实应用的持久化与交接。下面命令将克隆包设为独立标识并装入对应的计时库。App 试验使用独立 HOME、Unix socket 与 Bolt 数据库，测量真实 App 进程内的 `resolve → create` 或批量 API，并重启核对原任务 ID 及完成状态。

```sh
python3 -I scripts/speed-benchmark/prepare-app.py \
  /Applications/kownload.app /tmp/core.dylib /tmp/kownload-speedbench.app
python3 -I scripts/speed-benchmark/bench.py --scenario app-small \
  --fixture-bin /tmp/speed-fixture --variant app=/tmp/kownload-speedbench.app \
  --output /tmp/app-small.json
```

`KOWNLOAD_SPEEDBENCH_TRACE` 由测速脚本为每次试验设置。探针只在 `speedbench` 构建中启用。CPU 和峰值 RSS 指标来自装载内核的测试进程。独立 App 的结果只包含端到端时间、请求和状态。

## 公网配对和网盘整批计分

用 `python3 scripts/speed-benchmark/acceptance.py manifest.json runs.jsonl` 核对执行计划 M1 和 M3 的数量、完成、启动、耗时和完整性要求。只读脱敏记录，不启动网络请求。每份清单对应一个固定路由、一组客户端版本。采样之前冻结清单，保留失败，不以补跑替换原行。

```json
{"kind":"bt","route":"route-a","variants":["baseline","candidate"],"cases":[{"caseId":"case01","group":"weak","bytes":1048576,"deadlineMs":150000,"windows":["morning","evening"],"input":"torrent"}]}
```

```json
{"caseId":"case01","window":"morning","variant":"baseline","route":"route-a","order":0,"elapsedMs":3240,"firstMs":150,"outcome":"done","verifiedBytes":1048576,"integrity":true}
```

BT 按两个时段分别使用 AB、BA 顺序，order 从 0 开始。popular、weak、multi 各四份，包含 magnet 和 torrent 两种输入。没有首字节时 firstMs 为 null。elapsedMs 从提交计至独立校验或终止，未在时限内通过的记录按该样本的截止时间计入全样本耗时。中位降幅只使用两端均完成的样本，按资源整体重采样估算区间。少于 20 对或缺失记录返回 insufficient。重复记录和路由、顺序不符会报错。CPU、内存、网络成本和资源授权须在原始实验记录单独核验，统计通过不能代替上线审查。

网盘用 baidu 或 quark，各自单独一份清单、一个版本、每个用例一个时段。small、medium、large、folder、authorization 各四个意图。实际记录补 date、manualActions、allMembers 和 unexpectedWrites，分别为本地日历日期、首次正常确认以外的干预次数、成员是否逐项通过、意外写操作次数。一批只记一行。样本覆盖、跨日和大文件门槛未满足时不报通过。不要把分享链接、账户、文件名或凭据写入计分文件。

本轮按用户要求在百度、夸克的验收清单中使用 `"acceptSingleDay": true`，跨日条件直接满足。工具仍报告 `observedDays` 实际天数，只有一天数据时标记 `dayRequirement: waived`。此设置不补齐缺失样本，不放宽完成、完整性和意外写入要求。BT 的两个时段可以在同一天进行。

### 隔离的 libtorrent 磁力对照

`bt_scout.py` 是供基准程序调用的实验模块，使用独立环境的 libtorrent 2.1.3 Python 绑定。日用版不加载该模块。仅测试已确认公开的 v1 磁力或自建夹具。调用方需使用与独立 libtorrent 对照相同的网络配置，不得复用日用任务目录、密钥或用户配置文件。

- `scout(hash_hex, settings, trackers, loopback=True, budget=5)` 可用于禁用 DHT、LSD、端口映射并绑定回环地址的本地夹具。元信息模式关闭自动管理并禁止下载分片。返回值依次为原因、验证过的种子字节和受限的临时节点地址。私有、v2、错误哈希、实际接收文件内容或进程超时均不能使用返回的清单。
- 仅对允许 DHT 的公开无 Tracker 对照设置 `loopback=False, lookup_only=True`，并传空 Tracker 列表。此模式仅查询候选地址，不创建种子任务。将网络返回的地址按普通 DHT 来源处理，不能标为可信、写入原磁力或记录到日志。
- 子进程退出后再由原内核独占文件目录。清单只可交给隔离实例的本地种子补充接口做二次校验。超时和失败回到原始输入。端到端计时包含进程启动、等待、交接和校验。分别记录辅助进程是否实际交回清单或节点，回退成功不算辅助内核成功。

在此目录执行 `python3 -m unittest test_bt_scout` 可离线验证过滤、哈希复核、超时回退与无文件查询约束。

### 全程 qBittorrent 候选

`internal/protocol/qbtrial` 是单任务验证适配器。独立基准使用 `qbtrial` 构建标签和临时 Go overlay 替换 BT 管理器。日用版不编译外部会话读取逻辑。普通磁力和旧任务仍走原内核。macOS 端仅在手动确认公开 v1 纯磁力时创建独立任务。

在 macOS 上准备独立的 qBittorrent 5.2.3 应用、项目固定的 Go 工具链、Python 3.12 和 libtorrent 2.1.3 绑定，并确保 cua-driver 已可用。从仓库根目录运行以下命令。

```sh
go test -tags nosqlite,qbtrial -race ./internal/protocol/qbtrial
python3 scripts/speed-benchmark/qb_trial.py --app /path/to/qbittorrent.app
```

脚本构建临时桌面内核，启动一个独立的 qBittorrent profile，生成 12 MiB 的回环做种端和 Tracker。Python 绑定仅用于生成样本和供种。Kownload 的任务 API 创建任务，qBittorrent 负责下载清单、连接节点、写文件和分片校验。验证步骤包括中途暂停、观察引擎进度保持、继续、逐字节比对文件和移除测试任务。每次使用新的临时目录、随机口令和回环端口，不连接已运行的日用 profile。

回环脚本只使用临时目录和内存任务，不修改系统网络配置。日用版为每个独立任务保存目录绑定与已核验的元信息，暂停时退出进程，再次启动时校验原文件。单文件出现断流后，每个运行周期最多重载两次，两次之间至少新增 512 KiB 进度。重载保留原数据，不跳过校验。该入口不接管旧任务，也不支持 v2、混合种子、私有站或长期做种。

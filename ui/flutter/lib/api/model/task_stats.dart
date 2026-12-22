/// Download diagnostics from `/api/v1/tasks/{id}/stats`.
///
/// Cores before 1.9.3-kownload.5 only send `connections`, and netdisk tasks
/// nest their HTTP transfer under `http`, so every field is optional and
/// parsing never throws on missing or unexpected values.
class TaskStats {
  final String? phase;
  final String? rangeState;
  final String? rangeReason;
  final int? activeStreams;
  final int? configuredStreams;
  final int? targetStreams;
  final int streamCount;
  final List<TaskConnectionStats> connections;
  final String? protocol;
  final int? newConnections;
  final int? reusedConnections;
  final int? requests;
  final int? rateLimits;
  final DateTime? cooldownUntil;
  final String? lastError;
  final Map<String, int> timings;
  final String? adaptivePhase;
  final int? adaptiveTarget;
  final BtTaskStats? bt;
  final Ed2kTaskStats? ed2k;
  final MediaTaskStats? media;
  final TaskSegmentMap? segmentMap;

  /// Netdisk tasks: the provider phase text and the latest link resolution time.
  final String? netdiskPhase;
  final int? linkMs;

  const TaskStats({
    this.phase,
    this.rangeState,
    this.rangeReason,
    this.activeStreams,
    this.configuredStreams,
    this.targetStreams,
    this.streamCount = 0,
    this.connections = const [],
    this.protocol,
    this.newConnections,
    this.reusedConnections,
    this.requests,
    this.rateLimits,
    this.cooldownUntil,
    this.lastError,
    this.timings = const {},
    this.adaptivePhase,
    this.adaptiveTarget,
    this.bt,
    this.ed2k,
    this.media,
    this.segmentMap,
    this.netdiskPhase,
    this.linkMs,
  });

  static String? _string(dynamic v) => v is String && v.isNotEmpty ? v : null;

  static int? _int(dynamic v) => v is num && v.isFinite ? v.toInt() : null;

  static TaskConnectionStats? _connection(int index, dynamic row) {
    if (row is! Map) return null;
    final downloaded = _int(row['downloaded']);
    if (downloaded == null || downloaded < 0) return null;
    return TaskConnectionStats(
      index: index + 1,
      downloaded: downloaded,
      completed: row['completed'] == true,
      failed: row['failed'] == true,
      retryTimes: _int(row['retryTimes']),
    );
  }

  factory TaskStats.fromJson(dynamic json) {
    if (json is! Map) return const TaskStats();
    final nested = json['http'];
    final segmentMap = TaskSegmentMap.fromJson(json['segmentMap']);
    if (nested is Map || json.containsKey('transfers')) {
      final http = TaskStats.fromJson(nested);
      final queue = _int(json['queueMs']);
      return http._withNetdisk(
          _string(json['phase']), _int(json['linkMs']), queue, segmentMap);
    }
    final connections = json['connections'];
    final timings = <String, int>{};
    final rawTimings = json['timings'];
    if (rawTimings is Map) {
      rawTimings.forEach((key, value) {
        final milliseconds = _int(value);
        if (key is String && milliseconds != null) {
          timings[key] = milliseconds;
        }
      });
    }
    final adaptive = json['adaptive'];
    final tracker = json['trackerAnnounces'];
    final ed2k = json['protocol'] == 'ed2k' ||
        (json.containsKey('totalWanted') &&
            json.containsKey('totalReceived') &&
            json.containsKey('totalPeers'));
    final peerAttempts = json['peerAttempts'];
    final cooldown = _string(json['cooldownUntil']);
    final downloaded = _int(json['downloaded']);
    final total = _int(json['total']);
    return TaskStats(
      phase: _string(json['phase']),
      rangeState: _string(json['rangeState']),
      rangeReason: _string(json['rangeReason']),
      activeStreams: _int(json['activeStreams']),
      configuredStreams: _int(json['configuredStreams']),
      targetStreams: _int(json['targetStreams']),
      streamCount: connections is List ? connections.length : 0,
      connections: connections is List
          ? [
              for (final (index, row) in connections.indexed)
                if (_connection(index, row) case final connection?) connection,
            ]
          : const [],
      protocol: _string(json['protocol']),
      newConnections: _int(json['newConnections']),
      reusedConnections: _int(json['reusedConnections']),
      requests: _int(json['requests']),
      rateLimits: _int(json['rateLimits']),
      cooldownUntil: cooldown == null ? null : DateTime.tryParse(cooldown),
      lastError: _string(json['lastError']),
      timings: timings,
      adaptivePhase: adaptive is Map ? _string(adaptive['phase']) : null,
      adaptiveTarget: adaptive is Map ? _int(adaptive['target']) : null,
      ed2k: ed2k ? Ed2kTaskStats.fromWire(json) : null,
      bt: !ed2k && _int(json['totalPeers']) != null
          ? BtTaskStats(
              metadataReady: json['metadataReady'] is bool
                  ? json['metadataReady'] as bool
                  : null,
              publicTrackerCount: _int(json['publicTrackerCount']) ?? 0,
              publicSearch: json['publicSearch'] == true,
              dhtReplies: _int(json['dhtReplies']),
              dhtCandidates: _int(json['dhtCandidates']),
              extraDhtLookups: _int(json['extraDhtLookups']),
              recentPeers: _int(json['recentPeers']),
              lastPayloadSeconds: _int(json['lastPayloadSeconds']),
              redundantBytes: _int(json['redundantBytes']),
              uncoveredPieces: _int(json['uncoveredPieces']),
              trackerPeers: _int(json['trackerPeers']),
              dhtPeers: _int(json['dhtPeers']),
              pexPeers: _int(json['pexPeers']),
              retryingSource: json['retryingSource'] == true,
              usefulBytes: _int(json['usefulBytes']),
              wastedChunks: _int(json['wastedChunks']),
              waitingForSlot: json['waitingForSlot'] == true,
              idlePayload: json['idlePayload'] == true,
              discoveryQueued: json['discoveryQueued'] == true,
              totalPeers: _int(json['totalPeers']) ?? 0,
              activePeers: _int(json['activePeers']) ?? 0,
              connectedSeeders: _int(json['connectedSeeders']),
              connectingPeers: _int(json['connectingPeers']),
              totalPieces: _int(json['totalPieces']),
              verifiedPieces: _int(json['verifiedPieces']),
              availablePieces: _int(json['availablePieces']),
              trackerSucceeded:
                  tracker is Map ? _int(tracker['succeeded']) : null,
              trackerFailed: tracker is Map ? _int(tracker['failed']) : null,
              trackerFailure:
                  tracker is Map ? _string(tracker['lastFailure']) : null,
              peerAttempts: peerAttempts is Map
                  ? BtPeerAttempts(
                      dialFailed: _int(peerAttempts['dialFailed']) ?? 0,
                      lastDialFailure: _string(peerAttempts['lastDialFailure']),
                      handshakeFailed:
                          _int(peerAttempts['handshakeFailed']) ?? 0,
                      lastHandshakeFailure:
                          _string(peerAttempts['lastHandshakeFailure']),
                      limited: peerAttempts['limited'] == true,
                    )
                  : null,
            )
          : null,
      media: downloaded != null || total != null
          ? MediaTaskStats(
              phase: _string(json['phase']),
              downloaded: downloaded,
              total: total,
              format: _string(json['format']),
            )
          : null,
      segmentMap: segmentMap,
    );
  }

  TaskStats _withNetdisk(String? phaseText, int? link, int? queueMs,
      TaskSegmentMap? outerSegmentMap) {
    final merged = Map<String, int>.from(timings);
    if (queueMs != null) merged['queueMs'] = queueMs;
    return TaskStats(
      phase: phase,
      rangeState: rangeState,
      rangeReason: rangeReason,
      activeStreams: activeStreams,
      configuredStreams: configuredStreams,
      targetStreams: targetStreams,
      streamCount: streamCount,
      connections: connections,
      protocol: protocol,
      newConnections: newConnections,
      reusedConnections: reusedConnections,
      requests: requests,
      rateLimits: rateLimits,
      cooldownUntil: cooldownUntil,
      lastError: lastError,
      timings: merged,
      adaptivePhase: adaptivePhase,
      adaptiveTarget: adaptiveTarget,
      segmentMap: outerSegmentMap ?? segmentMap,
      netdiskPhase: phaseText,
      linkMs: link,
    );
  }

  /// Streams running now; older cores only report the connections list.
  int? get runningStreams =>
      activeStreams ?? (streamCount > 0 ? streamCount : null);

  /// The task's stream limit, or what the source currently grants it.
  int? get streamLimit => targetStreams ?? configuredStreams;

  bool get coolingDown => phase == 'cooldown' || phase == 'deferred';

  static const _phases = {
    'resolving': '解析中',
    'waiting': '等待开始',
    'connecting': '连接中',
    'transferring': '传输中',
    'cooldown': '源站限流，等待中',
    'deferred': '源站限流，稍后继续',
    'paused': '已暂停',
    'done': '已完成',
    'error': '出错',
  };

  static const _ranges = {
    'declared': '支持分段',
    'probed': '支持分段（探测确认）',
    'resumed': '支持分段（续传校验通过）',
    'unsupported': '不支持分段',
    'probeFailed': '分段探测失败',
    'notProbed': '未探测分段',
  };

  static const _reasons = {
    'singleStream': '连接数设为 1',
    'small': '文件小于 1 MiB',
    'unknownSize': '文件大小未知',
    'method': '非 GET 请求',
    'requestBody': '请求带有正文',
    'presetRange': '请求已指定范围',
    'status': '服务器返回异常状态',
    'declaredNone': '服务器声明不支持',
    'contentRange': '服务器返回的范围无效',
    'compressed': '响应经过压缩',
    'sourceBusy': '源站正在限流',
    'ignored': '服务器忽略了分段请求',
    'redirect': '跳转地址发生变化',
    'representation': '文件版本不一致',
    'body': '探测响应长度异常',
    'network': '网络错误',
    'timeout': '探测超时',
  };

  String? get phaseLabel => phase == null ? null : (_phases[phase] ?? phase);

  String? get rangeLabel {
    if (rangeState == null) return null;
    final label = _ranges[rangeState] ?? rangeState!;
    final reason =
        rangeReason == null ? null : (_reasons[rangeReason] ?? rangeReason);
    return reason == null ? label : '$label：$reason';
  }
}

/// A positional transfer snapshot. All offsets share the same zero-based
/// coordinate space (bytes or piece indices). Ends are exclusive. Gaps carry
/// no positional data and stay unfilled on the track.
class TaskSegmentMap {
  final int length;
  final List<TaskSegmentProgress> segments;

  const TaskSegmentMap._(this.length, this.segments);

  static TaskSegmentMap? fromJson(Object? value) {
    if (value is! Map) return null;
    final length = value['length'];
    final rows = value['segments'];
    if (length is! int || length <= 0 || rows is! List || rows.isEmpty) {
      return null;
    }

    final segments = <TaskSegmentProgress>[];
    for (final row in rows) {
      if (row is! Map) return null;
      final start = row['start'];
      final end = row['end'];
      final downloaded = row['downloaded'];
      if (start is! int ||
          end is! int ||
          downloaded is! int ||
          start < 0 ||
          end <= start ||
          end > length ||
          downloaded < 0 ||
          downloaded > end - start) {
        return null;
      }
      segments.add(TaskSegmentProgress._(start, end, downloaded));
    }
    segments.sort((a, b) => a.start.compareTo(b.start));
    for (var i = 1; i < segments.length; i++) {
      if (segments[i].start < segments[i - 1].end) return null;
    }
    return TaskSegmentMap._(length, List.unmodifiable(segments));
  }
}

class TaskSegmentProgress {
  final int start;
  final int end;

  /// Length of the contiguous downloaded prefix beginning at [start].
  final int downloaded;

  const TaskSegmentProgress._(this.start, this.end, this.downloaded);
}

class TaskConnectionStats {
  final int index;
  final int downloaded;
  final bool completed;
  final bool failed;
  final int? retryTimes;

  const TaskConnectionStats({
    required this.index,
    required this.downloaded,
    required this.completed,
    required this.failed,
    this.retryTimes,
  });
}

class MediaTaskStats {
  final String? phase;
  final int? downloaded;
  final int? total;
  final String? format;

  const MediaTaskStats({this.phase, this.downloaded, this.total, this.format});
}

class Ed2kTaskStats {
  final String state;
  final int totalPeers, activePeers, totalReceived, totalDone;
  final int? exchangeAdded,
      awaitingSlot,
      exchangeRequests,
      exchangeReplies,
      exchangeSources,
      lowIdOffers,
      lowIdBlocked,
      callbackRequests,
      callbackMatched,
      callbackFailed,
      callbackPending,
      kadCallbacks;
  final int? serversReady,
      serversKnown,
      kadLive,
      kadKnown,
      kadSearches,
      kadReplies,
      serverSearches,
      serverReplies,
      serverSources,
      kadSources,
      linkSources,
      dialing,
      queued,
      bestRank,
      supplying;
  final bool lowId;

  Ed2kTaskStats.fromWire(Map m)
      : state = TaskStats._string(m['state']) ?? '',
        lowId = m['lowId'] == true,
        totalPeers = TaskStats._int(m['totalPeers']) ?? 0,
        activePeers = TaskStats._int(m['activePeers']) ?? 0,
        totalReceived = TaskStats._int(m['totalReceived']) ?? 0,
        totalDone = TaskStats._int(m['totalDone']) ?? 0,
        exchangeAdded = TaskStats._int(m['exchangeAdded']),
        awaitingSlot = TaskStats._int(m['awaitingSlot']),
        exchangeRequests = TaskStats._int(m['exchangeRequests']),
        exchangeReplies = TaskStats._int(m['exchangeReplies']),
        exchangeSources = TaskStats._int(m['exchangeSources']),
        lowIdOffers = TaskStats._int(m['lowIdOffers']),
        lowIdBlocked = TaskStats._int(m['lowIdBlocked']),
        callbackRequests = TaskStats._int(m['callbackRequests']),
        callbackMatched = TaskStats._int(m['callbackMatched']),
        callbackFailed = TaskStats._int(m['callbackFailed']),
        callbackPending = TaskStats._int(m['callbackPending']),
        kadCallbacks = TaskStats._int(m['kadCallbacks']),
        serversReady = TaskStats._int(m['serversReady']),
        serversKnown = TaskStats._int(m['serversKnown']),
        kadLive = TaskStats._int(m['kadLive']),
        kadKnown = TaskStats._int(m['kadKnown']),
        kadSearches = TaskStats._int(m['kadSearches']),
        kadReplies = TaskStats._int(m['kadReplies']),
        serverSearches = TaskStats._int(m['serverSearches']),
        serverReplies = TaskStats._int(m['serverReplies']),
        serverSources = TaskStats._int(m['serverSources']),
        kadSources = TaskStats._int(m['kadSources']),
        linkSources = TaskStats._int(m['linkSources']),
        dialing = TaskStats._int(m['dialing']),
        queued = TaskStats._int(m['queued']),
        bestRank = TaskStats._int(m['bestRank']),
        supplying = TaskStats._int(m['supplying']);

  String? get activityLabel {
    if (state == 'VERIFYING') return '正在校验分块';
    if (state == 'FINISHED' || state == 'PAUSED' || (supplying ?? 0) > 0)
      return null;
    if ((queued ?? 0) > 0 && queued == activePeers)
      return (bestRank ?? 0) > 0 ? '对端排队 · 第 $bestRank 位' : '等待对端放行';
    if ((callbackPending ?? 0) > 0 && activePeers == 0) return '等待低 ID 来源回连';
    if ((awaitingSlot ?? 0) > 0) return '已确认文件，等待对端放行';
    if (activePeers > 0) return '已连接，等待供数';
    if (totalPeers == 0 && (lowIdBlocked ?? 0) > 0)
      return lowId ? '双方均为低 ID，继续搜源' : '入站能力未确认，继续搜源';
    if ((dialing ?? 0) > 0) return '正在连接来源';
    if (totalPeers > 0) return '已发现来源，等待重连';
    if (serversReady == 0 && kadReplies == 0 && (kadSearches ?? 0) > 0)
      return '等待 Kad 查询回复';
    if (serversReady == 0 && kadLive == 0) return '正在连接服务器和 Kad';
    return '正在查找文件来源';
  }
}

class BtTaskStats {
  final int publicTrackerCount;
  final bool publicSearch;
  final int? dhtReplies, dhtCandidates;
  String? get discoveryHint {
    if (discoveryQueued || metadataReady != false || activePeers > 0 ||
        totalPeers > 0 || (connectingPeers ?? 0) > 0) {
      return null;
    }
    if (publicSearch) return '正在通过额外的 HTTPS Tracker 搜源';
    if ((dhtCandidates ?? 0) > 0) return 'DHT 返回过地址，尚未连上可用节点';
    if ((dhtReplies ?? 0) > 0) return 'DHT 已回复，暂未返回节点地址';
    if (dhtReplies == 0 && (extraDhtLookups ?? 0) > 0) {
      return 'DHT 暂无回复，可检查代理或网络是否允许 UDP';
    }
    return null;
  }
  final int? extraDhtLookups;
  final int? recentPeers,
      lastPayloadSeconds,
      redundantBytes,
      uncoveredPieces,
      trackerPeers,
      dhtPeers,
      pexPeers;
  final bool retryingSource;

  String? get activityLabel {
    if (idlePayload && !waitingForSlot) return '继续搜源，已让出下载名额';
    if (discoveryQueued ||
        waitingForSlot ||
        metadataReady != true ||
        recentPeers == null) return null;
    if (retryingSource && activePeers == 0) return '正在重连原供数节点';
    if ((lastPayloadSeconds ?? 15) < 15 || recentPeers! > 0) return null;
    if (activePeers == 0) {
      if ((connectingPeers ?? 0) > 0) return '正在连接候选节点';
      if (totalPeers == 0 && (trackerFailed ?? 0) > 0 && trackerSucceeded == 0)
        return 'Tracker 未响应，仍在搜源';
      return totalPeers == 0 ? '尚未发现节点，继续搜源' : '等待可用节点';
    }
    if ((uncoveredPieces ?? 0) > 0) return '当前节点缺少部分分片';
    return '已连接，等待有效数据';
  }

  final bool? metadataReady;
  final int? usefulBytes;
  final int? wastedChunks;
  final bool idlePayload;
  final bool waitingForSlot;
  final bool discoveryQueued;
  final int totalPeers;
  final int activePeers;
  final int? connectedSeeders;
  final int? connectingPeers;
  final int? totalPieces;
  final int? verifiedPieces;
  final int? availablePieces;
  final int? trackerSucceeded;
  final int? trackerFailed;
  final String? trackerFailure;
  final BtPeerAttempts? peerAttempts;

  const BtTaskStats({
    this.publicTrackerCount = 0,
    this.publicSearch = false,
    this.dhtReplies,
    this.dhtCandidates,
    this.extraDhtLookups,
    this.retryingSource = false,
    this.recentPeers,
    this.lastPayloadSeconds,
    this.redundantBytes,
    this.uncoveredPieces,
    this.trackerPeers,
    this.dhtPeers,
    this.pexPeers,
    required this.metadataReady,
    this.usefulBytes,
    this.wastedChunks,
    this.idlePayload = false,
    this.waitingForSlot = false,
    this.discoveryQueued = false,
    required this.totalPeers,
    required this.activePeers,
    this.connectedSeeders,
    this.connectingPeers,
    this.totalPieces,
    this.verifiedPieces,
    this.availablePieces,
    this.trackerSucceeded,
    this.trackerFailed,
    this.trackerFailure,
    this.peerAttempts,
  });
}

class BtPeerAttempts {
  final int dialFailed;
  final String? lastDialFailure;
  final int handshakeFailed;
  final String? lastHandshakeFailure;
  final bool limited;

  const BtPeerAttempts({
    required this.dialFailed,
    required this.lastDialFailure,
    required this.handshakeFailed,
    required this.lastHandshakeFailure,
    required this.limited,
  });

  String? get dialLabel => _label(dialFailed, lastDialFailure);
  String? get handshakeLabel => _label(handshakeFailed, lastHandshakeFailure);

  static String? _label(int count, String? code) {
    if (count <= 0) return null;
    final reason = switch (code) {
      'timeout' => '超时',
      'refused' => '连接被拒绝',
      'closed' => '连接中断',
      'dns' => '域名解析失败',
      'unreachable' => '网络不可达',
      'proxyAuth' => '代理要求身份验证',
      'proxyRejected' => '代理拒绝建立隧道',
      _ => '原因未知',
    };
    return '$count 次，最近一次$reason';
  }
}

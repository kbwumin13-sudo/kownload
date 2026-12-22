import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/model/task_stats.dart';

void main() {
  test('ED2K sources, connection, queue and payload are separate', () {
    Ed2kTaskStats stats(Map<String, dynamic> values) {
      final s = TaskStats.fromJson({
        'protocol': 'ed2k',
        'totalPeers': 0,
        'activePeers': 0,
        'totalReceived': 0,
        'totalDone': 0,
        ...values
      });
      expect(s.bt, isNull);
      return s.ed2k!;
    }

    expect(
        stats({
          'serversReady': 0,
          'kadLive': 44,
          'kadSearches': 1,
          'kadReplies': 0
        }).activityLabel,
        contains('等待 Kad'));
    expect(stats({'serversReady': 1, 'kadLive': 55}).activityLabel,
        contains('查找'));
    expect(
        stats({'totalPeers': 1, 'dialing': 1}).activityLabel, contains('连接'));
    expect(
        stats({'totalPeers': 1, 'activePeers': 1, 'queued': 1, 'bestRank': 3})
            .activityLabel,
        contains('第 3 位'));
    expect(
        stats({'totalPeers': 1, 'activePeers': 1, 'supplying': 1})
            .activityLabel,
        isNull);
    expect(stats({'state': 'VERIFYING', 'supplying': 1}).activityLabel,
        contains('校验'));
    expect(
        TaskStats.fromJson(
                {'totalPeers': 2, 'totalReceived': 4, 'totalWanted': 5})
            .ed2k
            ?.serversReady,
        isNull);
    expect(
        TaskStats.fromJson(
                {'totalPeers': 2, 'metadataReady': false, 'extraDhtLookups': 3})
            .bt
            ?.extraDhtLookups,
        3);
  });
}

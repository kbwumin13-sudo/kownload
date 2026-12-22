import 'package:flutter_test/flutter_test.dart';
import 'package:gopeed/api/model/task_stats.dart';

void main() {
  test('differentiate idle, re-dial, partial coverage and web seeds', () {
    BtTaskStats parse(Map<String, dynamic> extras) => TaskStats.fromJson({
          'metadataReady': true,
          'totalPeers': 0,
          'activePeers': 0,
          'recentPeers': 0,
          ...extras
        }).bt!;
    expect(parse({'recentPeers': null}).activityLabel, isNull);
    expect(parse({'metadataReady': false}).activityLabel, isNull);
    expect(parse({'retryingSource': true}).activityLabel, contains('重连'));
    expect(parse({'activePeers': 3, 'uncoveredPieces': 2}).activityLabel,
        contains('缺少'));
    expect(parse({'activePeers': 1, 'recentPeers': 1}).activityLabel, isNull);
    expect(parse({'lastPayloadSeconds': 1}).activityLabel, isNull);
    expect(
        parse({
          'trackerAnnounces': {'succeeded': 0, 'failed': 2}
        }).activityLabel,
        contains('Tracker'));
    expect(parse({'idlePayload': true}).activityLabel, contains('让出'));
    expect(parse({'waitingForSlot': true}).activityLabel, isNull);
    expect(parse({'activePeers': 1, 'lastPayloadSeconds': 61}).activityLabel,
        contains('等待有效数据'));
  });
}

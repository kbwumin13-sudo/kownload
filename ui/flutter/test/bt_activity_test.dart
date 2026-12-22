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
  test('discovery separates no response, empty replies and returned addresses',
      () {
    BtTaskStats read(Map<String, dynamic> extra) => TaskStats.fromJson({
          'metadataReady': false,
          'activePeers': 0,
          'totalPeers': 0,
          'extraDhtLookups': 1,
          ...extra,
        }).bt!;
    expect(read({}).discoveryHint, isNull);
    expect(read({'dhtReplies': 0}).discoveryHint, contains('UDP'));
    expect(read({'dhtReplies': 4}).discoveryHint, contains('暂未返回'));
    expect(read({'dhtReplies': 4, 'dhtCandidates': 3}).discoveryHint,
        contains('返回过地址'));
    expect(read({'publicSearch': true}).discoveryHint, contains('HTTPS'));
    expect(read({'publicTrackerCount': 25}).publicTrackerCount, 25);
    for (final key in ['metadataReady', 'discoveryQueued']) {
      expect(read({key: true, 'dhtReplies': 0}).discoveryHint, isNull);
    }
    expect(read({'activePeers': 1, 'dhtReplies': 0}).discoveryHint, isNull);
  });
}

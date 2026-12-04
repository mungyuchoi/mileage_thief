import 'package:flutter_test/flutter_test.dart';
import 'package:mileage_thief/models/community_label_model.dart';
import 'package:mileage_thief/services/community_label_service.dart';

void main() {
  test('active labels round trip and deduplicate', () {
    final branch = CommunityLabel.branch(branchId: 'central', name: '중앙');
    final gift = CommunityLabel.giftcard(giftcardId: 'shinsegae', name: '신세계');
    final labels = [branch, gift, CommunityLabel.giftcardCalculator(), branch];
    expect(CommunityLabel.dedupe(labels).length, 3);
    expect(CommunityLabel.fromMap(branch.toMap()).key, branch.key);
    final payload = CommunityLabelPayload.fromLabels(labels);
    expect(payload.entityRefs['branchId'], 'central');
    expect(payload.entityRefs['giftcardId'], 'shinsegae');
  });

  test(
      'legacy card and hotel labels are ignored instead of opening removed routes',
      () {
    final legacy = [
      {
        'key': 'card:old',
        'type': 'card',
        'targetId': 'old',
        'displayName': 'old',
        'linkValue': 'card:old'
      },
      {
        'key': 'feature:point_stay',
        'type': 'feature',
        'targetId': 'point_stay',
        'displayName': 'old',
        'linkValue': 'feature:point_stay'
      },
    ];
    expect(CommunityLabel.dedupe(legacy.map(CommunityLabel.fromMap)), isEmpty);
    final payload =
        CommunityLabelPayload.fromLabels(legacy.map(CommunityLabel.fromMap));
    expect(payload.entityRefs, isEmpty);
  });

  test('label search still finds branch and giftcard names', () {
    final labels = [
      CommunityLabel.branch(branchId: 'central', name: '중앙상품권'),
      CommunityLabel.giftcard(giftcardId: 'ssg', name: '신세계')
    ];
    expect(
        CommunityLabelService.filterCandidates(labels, '중 앙').single.targetId,
        'central');
  });
}

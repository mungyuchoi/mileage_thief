import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/community_label_model.dart';
import '../utils/async_value_cache.dart';

class CommunityLabelService {
  CommunityLabelService({
    FirebaseFirestore? firestore,
  }) : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;
  static final _browseCache = AsyncValueCache<CommunityLabelBrowseData>(
      ttl: const Duration(minutes: 5));

  Future<List<CommunityLabel>> search(String rawQuery) async {
    final query = rawQuery.trim();

    if (query.isEmpty) {
      return const <CommunityLabel>[];
    }

    final browseData = await browse();
    return filterBrowseItems(flattenBrowseData(browseData), query)
        .map((item) => item.label)
        .take(30)
        .toList(growable: false);
  }

  Future<CommunityLabelBrowseData> browse({bool forceRefresh = false}) =>
      _browseCache.get(_fetchBrowse, forceRefresh: forceRefresh);

  Future<CommunityLabelBrowseData> _fetchBrowse() async {
    final branchItemsFuture = _loadBranchItems();
    final giftcardItemsFuture = _loadGiftcardItems();
    final results = await Future.wait<Object>([
      branchItemsFuture,
      giftcardItemsFuture,
    ]);

    return CommunityLabelBrowseData(
      branchItems: results[0] as List<CommunityLabelBrowseItem>,
      giftcardItems: results[1] as List<CommunityLabelBrowseItem>,
    );
  }

  static List<CommunityLabel> filterCandidates(
    Iterable<CommunityLabel> candidates,
    String rawQuery,
  ) {
    final query = _normalize(rawQuery);
    final unique = CommunityLabel.dedupe(candidates);
    if (query.isEmpty) return unique;

    final matched = unique.where((label) {
      final haystack = _normalize(
        '${label.displayName} ${label.subtitle} ${label.targetId} '
        '${label.type} ${label.key}',
      );
      return haystack.contains(query);
    }).toList();

    matched.sort((a, b) {
      final aName = _normalize(a.displayName);
      final bName = _normalize(b.displayName);
      final aStarts = aName.startsWith(query);
      final bStarts = bName.startsWith(query);
      if (aStarts != bStarts) return aStarts ? -1 : 1;

      final typeRank = _typeRank(a.type).compareTo(_typeRank(b.type));
      if (typeRank != 0) return typeRank;

      return a.displayName.compareTo(b.displayName);
    });

    return matched;
  }

  static List<CommunityLabelBrowseItem> filterBrowseItems(
    Iterable<CommunityLabelBrowseItem> candidates,
    String rawQuery,
  ) {
    final query = _normalize(rawQuery);
    final unique = _dedupeItems(candidates);
    if (query.isEmpty) return unique;

    final matched = unique.where((item) {
      final label = item.label;
      final haystack = _normalize(
        '${label.displayName} ${label.subtitle} ${label.targetId} '
        '${label.type} ${label.key} ${item.description} ${item.groupName}',
      );
      return haystack.contains(query);
    }).toList();

    matched.sort((a, b) {
      final aLabel = a.label;
      final bLabel = b.label;
      final aName = _normalize(aLabel.displayName);
      final bName = _normalize(bLabel.displayName);
      final aStarts = aName.startsWith(query);
      final bStarts = bName.startsWith(query);
      if (aStarts != bStarts) return aStarts ? -1 : 1;

      final typeRank = _typeRank(aLabel.type).compareTo(_typeRank(bLabel.type));
      if (typeRank != 0) return typeRank;

      return aLabel.displayName.compareTo(bLabel.displayName);
    });

    return matched;
  }

  static List<CommunityLabelBrowseItem> flattenBrowseData(
    CommunityLabelBrowseData data,
  ) {
    return [
      ...data.branchItems,
      ...data.giftcardItems,
    ];
  }

  static CommunityLabelBrowseItem branchItemFromData({
    required String branchId,
    required Map<String, dynamic> data,
  }) {
    final name = (data['name'] ?? data['title'] ?? branchId).toString();
    final address = (data['address'] ?? '').toString().trim();
    return CommunityLabelBrowseItem(
      label: CommunityLabel.branch(branchId: branchId, name: name),
      description: address,
    );
  }

  static CommunityLabelBrowseItem giftcardItemFromData({
    required String giftcardId,
    required Map<String, dynamic> data,
  }) {
    final sortOrder = (data['sortOrder'] as num?)?.toInt() ?? 9999;
    return CommunityLabelBrowseItem(
      label: CommunityLabel.giftcard(
        giftcardId: giftcardId,
        name: (data['name'] ?? giftcardId).toString(),
      ),
      description: '상품권 브랜드',
      sortOrder: sortOrder,
    );
  }

  Future<List<CommunityLabelBrowseItem>> _loadBranchItems() async {
    final snap = await _firestore.collection('branches').get();
    final items = snap.docs
        .map(
          (doc) => branchItemFromData(
            branchId: doc.id,
            data: doc.data(),
          ),
        )
        .toList();
    items.sort(
      (a, b) => a.label.displayName.compareTo(b.label.displayName),
    );
    return items;
  }

  Future<List<CommunityLabelBrowseItem>> _loadGiftcardItems() async {
    final snap = await _firestore.collection('giftcards').get();
    final items = snap.docs
        .map(
          (doc) => giftcardItemFromData(
            giftcardId: doc.id,
            data: doc.data(),
          ),
        )
        .toList();
    items.sort((a, b) {
      final order = a.sortOrder.compareTo(b.sortOrder);
      if (order != 0) return order;
      return a.label.displayName.compareTo(b.label.displayName);
    });
    return items;
  }

  static List<CommunityLabelBrowseItem> _dedupeItems(
    Iterable<CommunityLabelBrowseItem> items,
  ) {
    final seen = <String>{};
    final result = <CommunityLabelBrowseItem>[];
    for (final item in items) {
      if (!item.label.isValid) continue;
      if (!seen.add(item.label.key)) continue;
      result.add(item);
    }
    return result;
  }

  static int _typeRank(String type) {
    switch (type) {
      case 'branch':
        return 0;
      case 'giftcard':
        return 1;
      case 'calculator':
        return 3;
      default:
        return 9;
    }
  }

  static String _normalize(String value) {
    return value.toLowerCase().replaceAll(RegExp(r'\s+'), '');
  }
}

class CommunityLabelBrowseData {
  final List<CommunityLabelBrowseItem> branchItems;
  final List<CommunityLabelBrowseItem> giftcardItems;

  const CommunityLabelBrowseData({
    required this.branchItems,
    required this.giftcardItems,
  });
}

class CommunityLabelBrowseItem {
  final CommunityLabel label;
  final String description;
  final String groupId;
  final String groupName;
  final int sortOrder;

  const CommunityLabelBrowseItem({
    required this.label,
    this.description = '',
    this.groupId = '',
    this.groupName = '',
    this.sortOrder = 9999,
  });
}

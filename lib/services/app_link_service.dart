import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';

import '../main.dart';
import '../screen/branch/branch_detail_screen.dart';
import '../screen/community_detail_screen.dart';
import '../screen/community_screen.dart';
import '../screen/contest_detail_screen.dart';
import '../screen/giftcard_deals_screen.dart';
import '../screen/giftcard_rates_screen.dart';
import '../screen/giftcard_settlement_screen.dart';
import '../screen/login_screen.dart';
import '../travel/trip_links.dart';

import 'analytics_service.dart';
import 'app_link_channel.dart';
import 'milecatch_link.dart';

class AppLinkService {
  AppLinkService._();
  static final instance = AppLinkService._();
  late final _channel = AppLinkChannel(_open);

  Future<void> initialize() => _channel.initialize();

  // Resolve legacy web links only. Current shares always carry the date.
  Future<String?> _resolvePostDate(MilecatchLink link) async {
    if (link.date != null) return link.date;
    final snapshot = await FirebaseFirestore.instance
        .collectionGroup('posts')
        .where('isDeleted', isEqualTo: false)
        .where('postId', isEqualTo: link.id)
        .limit(2)
        .get();
    if (snapshot.docs.length != 1) return null;
    final post = snapshot.docs.single;
    final day = post.reference.parent.parent;
    if (post.id != link.id ||
        day == null ||
        day.parent.path != 'posts' ||
        !MilecatchLink.validDate(day.id)) {
      return null;
    }
    return day.id;
  }

  Future<void> _open(MilecatchLink link) async {
    final navigator = navigatorKey.currentState;
    if (navigator == null) return;
    final destination = link.destination;
    unawaited(AnalyticsService.instance.logAction('deep_link_open', params: {
      'source': 'milecatch',
      'destination': destination.name,
      if (link.id != null) 'entity_id': link.id,
      if (destination == LinkDestination.post) 'post_id': link.id,
      if (link.boardId != null) 'board_id': link.boardId,
      if (destination == LinkDestination.giftcardDeal) 'deal_id': link.id,
    }));

    try {
      if (destination == LinkDestination.post) {
        if (FirebaseAuth.instance.currentUser == null) {
          final loggedIn = await navigator.push<bool>(MaterialPageRoute(
            builder: (_) => const LoginScreen(returnToPreviousOnSuccess: true),
          ));
          if (loggedIn != true ||
              !navigator.mounted ||
              FirebaseAuth.instance.currentUser == null) {
            return;
          }
        }
      }

      switch (destination) {
        case LinkDestination.app:
          // Bringing the app to the foreground must not discard a draft.
          return;
        case LinkDestination.post:
          final date = await _resolvePostDate(link);
          if (date == null) {
            Fluttertoast.showToast(msg: '게시글을 찾을 수 없습니다.');
            return;
          }
          _navigateToPost(link.id!, date, link.boardId!,
              _communityBoardNameFor(link.boardId!, null), link.commentId);
        case LinkDestination.trips:
          await TripLinks.openLibrary();
        case LinkDestination.trip:
          await TripLinks.open(link.id);
        case LinkDestination.contest:
          _navigateToContest(link.id!);
        case LinkDestination.giftcardDeal:
          _navigateToGiftcardDeal(link.id!);
      }
    } catch (_) {
      Fluttertoast.showToast(msg: '공유 링크를 열지 못했어요. 잠시 후 다시 시도해 주세요.');
    }
  }

  bool openInternalDeepLinkValue(
    String linkValue, {
    BuildContext? context,
  }) {
    final value = linkValue.trim();
    if (value.isEmpty) return false;
    if (MilecatchLink.parse(value) != null) {
      unawaited(_channel.receive(value));
      return true;
    }
    // The aliases below are only for existing in-app labels and banners.
    if (value.startsWith('https://') || value.startsWith('http://')) {
      return false;
    }

    if (value.startsWith('branch:')) {
      final branchId = value.substring('branch:'.length).trim();
      if (branchId.isEmpty) return false;
      _logInternalDeepLinkOpen('branch', entityId: branchId);
      _navigateToBranch(branchId, context: context);
      return true;
    }

    final giftcardRateId = _giftcardRateIdFromLinkValue(value);
    if (giftcardRateId != null) {
      _logInternalDeepLinkOpen('giftcard_rate', entityId: giftcardRateId);
      _navigateToGiftcardRate(giftcardRateId, context: context);
      return true;
    }

    if (_isGiftcardCalculatorDestination(value)) {
      _logInternalDeepLinkOpen('giftcard_calculator');
      _navigateToGiftcardCalculator(context: context);
      return true;
    }

    final giftcardDealId = _giftcardDealIdFromLinkValue(value);
    if (giftcardDealId != null) {
      _logInternalDeepLinkOpen('giftcard_deal', entityId: giftcardDealId);
      _navigateToGiftcardDeal(giftcardDealId, context: context);
      return true;
    }

    if (_isGiftcardDealDestination(value)) {
      _logInternalDeepLinkOpen('giftcard_deal_list');
      _navigateToGiftcardDealList(context: context);
      return true;
    }

    final communityBoardId = _communityBoardIdFromLinkValue(value);
    if (communityBoardId != null) {
      _logInternalDeepLinkOpen('community_board', entityId: communityBoardId);
      _navigateToCommunityBoard(communityBoardId, context: context);
      return true;
    }

    return false;
  }

  void _logInternalDeepLinkOpen(String destination, {String? entityId}) {
    AnalyticsService.instance.logAction('deep_link_open', params: {
      'source': 'internal_value',
      'destination': destination,
      if (entityId != null) 'entity_id': entityId,
    });
  }

  bool _isGiftcardDealDestination(String? value) {
    if (value == null) return false;
    final normalized =
        value.trim().toLowerCase().replaceAll('_', '-').replaceAll(' ', '-');
    return normalized == 'giftcard-deal' ||
        normalized == 'giftcard-deals' ||
        normalized == 'giftcard-deal-list' ||
        normalized == 'giftcard/special' ||
        normalized == 'giftcard/deals' ||
        normalized == '/giftcard/deals' ||
        normalized == '/giftcard/special';
  }

  bool _isGiftcardCalculatorDestination(String? value) {
    if (value == null) return false;
    final normalized =
        value.trim().toLowerCase().replaceAll('_', '-').replaceAll(' ', '-');
    return normalized == 'calculator:giftcard' ||
        normalized == 'giftcard-calculator' ||
        normalized == 'giftcard/calculator' ||
        normalized == '/giftcard/calculator' ||
        normalized == '/giftcard/settlement' ||
        normalized == 'giftcard-settlement';
  }

  bool _isCommunityDestination(String? value) {
    if (value == null) return false;
    final normalized =
        value.trim().toLowerCase().replaceAll('_', '-').replaceAll(' ', '-');
    return normalized == 'community' ||
        normalized == 'community-board' ||
        normalized == 'community/board' ||
        normalized == '/community' ||
        normalized == '/community/board';
  }

  String? _communityBoardIdFromLinkValue(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    if (_isCommunityDestination(trimmed)) return 'all';
    final normalized = trimmed.toLowerCase().replaceAll('_', '-');

    const prefixes = [
      'community:',
      'community-board:',
      'community/board:',
      '/community/board/',
    ];
    for (final prefix in prefixes) {
      if (normalized.startsWith(prefix)) {
        final boardId = trimmed.substring(prefix.length).trim();
        return boardId.isEmpty ? 'all' : boardId;
      }
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    String? boardIdFromQuery() {
      final boardId = uri.queryParameters['boardId'] ??
          uri.queryParameters['board'] ??
          uri.queryParameters['tab'] ??
          uri.queryParameters['id'];
      return boardId?.trim().isNotEmpty == true ? boardId!.trim() : null;
    }

    if (host == 'community' || host == 'community-board') {
      final queryBoardId = boardIdFromQuery();
      if (queryBoardId != null) return queryBoardId;
      final segments = uri.pathSegments;
      if (segments.length >= 2 && segments.first.toLowerCase() == 'board') {
        return segments[1].trim().isEmpty ? 'all' : segments[1].trim();
      }
      return 'all';
    }
    if (path == '/community' || path == '/community/board') {
      return boardIdFromQuery() ?? 'all';
    }
    if (uri.pathSegments.length >= 3 &&
        uri.pathSegments[0].toLowerCase() == 'community' &&
        uri.pathSegments[1].toLowerCase() == 'board') {
      final queryBoardId = boardIdFromQuery();
      if (queryBoardId != null) return queryBoardId;
      final board = uri.pathSegments[2].trim();
      return board.isEmpty ? 'all' : board;
    }
    return null;
  }

  String? _giftcardDealIdFromLinkValue(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final normalized = trimmed.toLowerCase().replaceAll('_', '-');

    const prefixes = [
      'giftcard-deal:',
      'giftcard-deals:',
      'giftcard/deal:',
      '/giftcard/deal/',
    ];
    for (final prefix in prefixes) {
      if (normalized.startsWith(prefix)) {
        final dealId = trimmed.substring(prefix.length).trim();
        return dealId.isEmpty ? null : dealId;
      }
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    if (host == 'giftcard-deal' || host == 'giftcard-deals') {
      final dealId = uri.queryParameters['dealId'] ??
          uri.queryParameters['giftcardDealId'] ??
          uri.queryParameters['id'];
      return dealId?.trim().isNotEmpty == true ? dealId!.trim() : null;
    }
    if (path == '/giftcard/deal' || path == '/giftcard/deals/detail') {
      final dealId = uri.queryParameters['dealId'] ??
          uri.queryParameters['giftcardDealId'] ??
          uri.queryParameters['id'];
      return dealId?.trim().isNotEmpty == true ? dealId!.trim() : null;
    }
    return null;
  }

  String? _giftcardRateIdFromLinkValue(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final normalized = trimmed.toLowerCase().replaceAll('_', '-');

    const prefixes = [
      'giftcard-rate:',
      'giftcard:',
      'rate:',
      'giftcard/rate:',
      '/giftcard/rate/',
    ];
    for (final prefix in prefixes) {
      if (normalized.startsWith(prefix)) {
        final giftcardId = trimmed.substring(prefix.length).trim();
        return giftcardId.isEmpty ? null : giftcardId;
      }
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    if (host == 'giftcard' || host == 'giftcard-rate' || host == 'rate') {
      final giftcardId = uri.queryParameters['giftcardId'] ??
          uri.queryParameters['id'] ??
          (uri.pathSegments.isNotEmpty ? uri.pathSegments.last : null);
      return giftcardId?.trim().isNotEmpty == true ? giftcardId!.trim() : null;
    }
    if (path == '/giftcard/rate' || path == '/giftcard/rates/detail') {
      final giftcardId =
          uri.queryParameters['giftcardId'] ?? uri.queryParameters['id'];
      return giftcardId?.trim().isNotEmpty == true ? giftcardId!.trim() : null;
    }
    return null;
  }

  /// 게시글로 이동
  void _navigateToPost(String postId, String dateString, String boardId,
      String boardName, String? scrollToCommentId) {
    if (navigatorKey.currentState != null) {
      navigatorKey.currentState!.push(
        MaterialPageRoute(
          builder: (context) => CommunityDetailScreen(
            postId: postId,
            dateString: dateString,
            boardId: boardId,
            boardName: boardName,
            scrollToCommentId: scrollToCommentId,
            fromShare: true,
          ),
        ),
      );
    }
  }

  void _navigateToBranch(
    String branchId, {
    BuildContext? context,
  }) {
    final screen = BranchDetailScreen(branchId: branchId);
    if (context != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => screen),
      );
      return;
    }
    navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => screen),
    );
  }

  void _navigateToGiftcardRate(
    String giftcardId, {
    BuildContext? context,
  }) {
    final screen = GiftcardBrandRatesPage(
      giftcardId: giftcardId,
      giftcardName: giftcardId,
    );
    if (context != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => screen),
      );
      return;
    }
    navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => screen),
    );
  }

  void _navigateToGiftcardCalculator({
    BuildContext? context,
  }) {
    final screen = Scaffold(
      backgroundColor: const Color(0xFFF7F7FA),
      appBar: AppBar(
        title: const Text('상품권 계산'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        elevation: 0.5,
      ),
      body: const SafeArea(child: GiftcardSettlementScreen()),
    );
    if (context != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => screen),
      );
      return;
    }
    navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => screen),
    );
  }

  void _navigateToGiftcardDeal(
    String dealId, {
    BuildContext? context,
  }) {
    final screen = GiftcardDealDetailScreen(dealId: dealId);
    if (context != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => screen),
      );
      return;
    }
    navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => screen),
    );
  }

  void _navigateToGiftcardDealList({
    BuildContext? context,
  }) {
    final screen = Scaffold(
      backgroundColor: const Color(0xFFF7F7FA),
      appBar: AppBar(
        title: const Text('상품권 특가'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        elevation: 0.5,
      ),
      body: const SafeArea(child: GiftcardDealsScreen()),
    );
    if (context != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => screen),
      );
      return;
    }
    navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => screen),
    );
  }

  String _communityBoardNameFor(String boardId, String? providedName) {
    final trimmedName = providedName?.trim();
    if (trimmedName != null && trimmedName.isNotEmpty) return trimmedName;

    const names = {
      'all': '전체글',
      'free': '자유게시판',
      'deal': '커뮤니티',
      'milecatch_guide': '마일캐치 사용법',
      'hotdeal': '커뮤니티',
      'hot_deal': '커뮤니티',
      'question': '마일리지',
      'seats': '오늘의 좌석',
      'news': '오늘의 뉴스',
      'aeroroute_news': '커뮤니티',
      'secretflying_news': '커뮤니티',
      'workingholiday_news': '커뮤니티',
      'suggestion': '건의사항',
      'notice': '운영 공지사항',
    };
    return names[boardId] ?? boardId;
  }

  void _navigateToCommunityBoard(
    String boardId, {
    String? boardName,
    BuildContext? context,
  }) {
    final trimmedBoardId = boardId.trim();
    final normalizedBoardId = trimmedBoardId.isEmpty
        ? 'all'
        : trimmedBoardId == 'hot_deal'
            ? 'free'
            : trimmedBoardId;
    final screen = CommunityScreen(
      initialBoardId: normalizedBoardId,
      initialBoardName: _communityBoardNameFor(normalizedBoardId, boardName),
    );

    if (context != null) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => screen),
      );
      return;
    }
    navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => screen),
    );
  }

  /// 콘테스트로 이동
  void _navigateToContest(String contestId) {
    if (navigatorKey.currentState != null) {
      navigatorKey.currentState!.push(
        MaterialPageRoute(
          builder: (context) => ContestDetailScreen(
            contestId: contestId,
          ),
        ),
      );
    }
  }
}

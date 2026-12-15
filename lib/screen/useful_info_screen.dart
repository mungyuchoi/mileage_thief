import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../const/colors.dart';
import '../models/card_product_model.dart';
import '../models/radar_item_model.dart';
import '../services/branch_service.dart';
import '../services/analytics_service.dart';
import '../services/card_catalog_service.dart';
import '../services/category_service.dart';
import '../services/giftcard_deal_service.dart';
import '../services/radar_service.dart';
import '../utils/community_access_level.dart';
import 'cancellation_notification_screen.dart';
import 'card_catalog_screen.dart';
import 'card_hub_screen.dart';
import 'community_chat_screen.dart';
import 'community_detail_screen.dart';
import 'deals/deals_screen.dart';
import 'deals/flight_deals_screen.dart';
import 'gift/gift_buy_screen.dart';
import 'gift/gift_sell_screen.dart';
import 'giftcard_deals_screen.dart';
import 'korean_air_award_dashboard_screen.dart';
import 'mock_exam/mock_exam_list_screen.dart';
import 'point_stay_screen.dart';

typedef _PostDocs = List<QueryDocumentSnapshot<Map<String, dynamic>>>;
typedef _BoardDocs = List<Map<String, dynamic>>;
typedef _GuideAds = List<Map<String, dynamic>>;
typedef OpenCommunityCallback = void Function({
  String? boardId,
  String? boardName,
});

const String _chatQuickActionIconAsset = 'asset/icon/quick_chat.png';
const String _koreanAirQuickActionIconAsset = 'asset/img/app_dan.png';
const String _dealsQuickActionIconAsset = 'asset/icon/quick_deals.png';
const String _cardQuickActionIconAsset = 'asset/icon/quick_card.png';
const String _giftcardQuickActionIconAsset = 'asset/icon/quick_giftcard.png';
const String _hotelQuickActionIconAsset = 'asset/icon/quick_hotel.png';
const String _examQuickActionIconAsset = 'asset/icon/quick_exam.png';
const int _pointStayMinimumRank = 2;
const String _gradeGuidePostId = 'e466cdbe-2ab6-48c5-8060-c0950f6b84f6';
const String _gradeGuidePostDateString = '20250825';
const String _gradeGuideBoardId = 'notice';

const Map<String, String> _boardNameById = {
  'question': '마일리지',
  'deal': '적립/카드 혜택',
  'seat_share': '좌석 공유',
  'review': '항공 리뷰',
  'free': '자유게시판',
  'seats': '오늘의 좌석',
  'news': '오늘의 뉴스',
  'error_report': '오류 신고',
  'suggestion': '건의사항',
  'notice': '운영 공지사항',
  'aeroroute_news': 'AeroRoutes',
  'secretflying_news': 'SecretFlying',
  'workingholiday_news': '워킹홀리데이',
};

String _displayBoardName(Map<String, dynamic> data) {
  final boardId = (data['boardId'] as String?)?.trim();
  final boardName = (data['boardName'] as String?)?.trim();

  if (boardId != null && _boardNameById.containsKey(boardId)) {
    return _boardNameById[boardId]!;
  }
  if (boardName != null && boardName.isNotEmpty) {
    return boardName;
  }
  if (boardId != null && boardId.isNotEmpty) {
    return boardId;
  }
  return '커뮤니티';
}

int _postViewsCount(Map<String, dynamic> data) {
  final views = data['viewsCount'] ?? data['viewCount'];
  return (views as num?)?.toInt() ?? 0;
}

int _postCommentCount(Map<String, dynamic> data) {
  final comments = data['commentCount'] ?? data['commentsCount'];
  return (comments as num?)?.toInt() ?? 0;
}

String? _extractFirstImageUrl(String htmlString) {
  if (htmlString.isEmpty) return null;

  final imgTag =
      RegExp('<img[^>]+src=["\']([^"\']+)["\']', caseSensitive: false)
          .firstMatch(htmlString);
  if (imgTag != null && imgTag.groupCount >= 1) {
    return imgTag.group(1);
  }
  return null;
}

class _CacheEntry<T> {
  T? data;
  DateTime? fetchedAt;
  Future<T>? inFlight;
}

class _UsefulInfoMemoryCache {
  static const Duration ttl = Duration(minutes: 10);
  static final Map<String, _CacheEntry<dynamic>> _entries = {};

  static T? peek<T>(String key) {
    return _entries[key]?.data as T?;
  }

  static bool isFresh(String key) {
    final fetchedAt = _entries[key]?.fetchedAt;
    return fetchedAt != null && DateTime.now().difference(fetchedAt) < ttl;
  }

  static void put<T>(String key, T data) {
    final entry = _entries.putIfAbsent(key, () => _CacheEntry<T>());
    final typedEntry = entry as _CacheEntry<T>;
    typedEntry
      ..data = data
      ..fetchedAt = DateTime.now();
  }

  static Future<T> get<T>(
    String key,
    Future<T> Function() loader, {
    bool force = false,
  }) async {
    final entry = _entries.putIfAbsent(key, () => _CacheEntry<T>());
    final typedEntry = entry as _CacheEntry<T>;
    final cachedData = typedEntry.data;
    final fetchedAt = typedEntry.fetchedAt;
    final cacheFresh =
        fetchedAt != null && DateTime.now().difference(fetchedAt) < ttl;

    if (!force && cachedData != null) {
      if (!cacheFresh && typedEntry.inFlight == null) {
        _refreshInBackground(key, loader);
      }
      return cachedData;
    }

    if (!force && typedEntry.inFlight != null) {
      return typedEntry.inFlight!;
    }

    final future = loader();
    typedEntry.inFlight = future;
    try {
      final data = await future;
      typedEntry
        ..data = data
        ..fetchedAt = DateTime.now();
      return data;
    } finally {
      typedEntry.inFlight = null;
    }
  }

  static void _refreshInBackground<T>(
    String key,
    Future<T> Function() loader,
  ) {
    get<T>(key, loader, force: true);
  }
}

class _PersistentCacheResult<T> {
  final T data;
  final DateTime fetchedAt;

  const _PersistentCacheResult({
    required this.data,
    required this.fetchedAt,
  });
}

class _UsefulInfoPersistentCache {
  static const String _guideAdsKey = 'guide_ads_cache_v1';
  static const String _rateTableKeyPrefix = 'guide_giftcard_rates_cache_v1_';
  static const Duration maxAge = Duration(hours: 24);

  static Future<_PersistentCacheResult<_GuideAds>?> loadGuideAds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_guideAdsKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final fetchedAt = _decodeFetchedAt(decoded);
      if (fetchedAt == null || _isExpired(fetchedAt)) return null;
      final items = decoded['items'];
      if (items is! List) return null;

      final now = DateTime.now();
      final ads = items
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .map(_decodeGuideAd)
          .whereType<Map<String, dynamic>>()
          .where((ad) => _isGuideAdActive(ad, now))
          .toList();
      return _PersistentCacheResult(data: ads, fetchedAt: fetchedAt);
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveGuideAds(_GuideAds ads) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = <String, dynamic>{
        'fetchedAtMillis': DateTime.now().millisecondsSinceEpoch,
        'items': ads.map(_encodeGuideAd).toList(),
      };
      await prefs.setString(_guideAdsKey, jsonEncode(payload));
    } catch (_) {}
  }

  static Future<_PersistentCacheResult<_GiftcardRateTableData>?> loadRateTable(
      String userKey) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_rateTableKey(userKey));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final fetchedAt = _decodeFetchedAt(decoded);
      if (fetchedAt == null || _isExpired(fetchedAt)) return null;
      final data = decoded['data'];
      if (data is! Map<String, dynamic>) return null;
      return _PersistentCacheResult(
        data: _GiftcardRateTableData.fromJson(data),
        fetchedAt: fetchedAt,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveRateTable(
    String userKey,
    _GiftcardRateTableData data,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = <String, dynamic>{
        'fetchedAtMillis': DateTime.now().millisecondsSinceEpoch,
        'data': data.toJson(),
      };
      await prefs.setString(_rateTableKey(userKey), jsonEncode(payload));
    } catch (_) {}
  }

  static DateTime? _decodeFetchedAt(Map<String, dynamic> payload) {
    final fetchedAtMillis = payload['fetchedAtMillis'];
    if (fetchedAtMillis is! int) return null;
    return DateTime.fromMillisecondsSinceEpoch(fetchedAtMillis);
  }

  static bool _isExpired(DateTime fetchedAt) {
    return DateTime.now().difference(fetchedAt) > maxAge;
  }

  static String _rateTableKey(String userKey) {
    return '$_rateTableKeyPrefix${base64Url.encode(utf8.encode(userKey))}';
  }

  static Map<String, dynamic> _encodeGuideAd(Map<String, dynamic> ad) {
    return <String, dynamic>{
      'id': (ad['id'] ?? '').toString(),
      'imageUrl': (ad['imageUrl'] ?? '').toString(),
      'linkType': (ad['linkType'] ?? 'web').toString(),
      'linkValue': (ad['linkValue'] ?? '').toString(),
      'priority': (ad['priority'] as num?)?.toInt(),
      'startAtMillis': _timestampMillis(ad['startAt']),
      'endAtMillis': _timestampMillis(ad['endAt']),
    };
  }

  static Map<String, dynamic>? _decodeGuideAd(Map<String, dynamic> data) {
    final id = (data['id'] ?? '').toString();
    final imageUrl = (data['imageUrl'] ?? '').toString();
    if (id.isEmpty && imageUrl.isEmpty) return null;
    return <String, dynamic>{
      'id': id,
      'imageUrl': imageUrl,
      'linkType': (data['linkType'] ?? 'web').toString(),
      'linkValue': (data['linkValue'] ?? '').toString(),
      'priority': data['priority'],
      if (data['startAtMillis'] is int)
        'startAt': Timestamp.fromDate(
          DateTime.fromMillisecondsSinceEpoch(data['startAtMillis'] as int),
        ),
      if (data['endAtMillis'] is int)
        'endAt': Timestamp.fromDate(
          DateTime.fromMillisecondsSinceEpoch(data['endAtMillis'] as int),
        ),
    };
  }

  static int? _timestampMillis(dynamic value) {
    if (value is Timestamp) return value.millisecondsSinceEpoch;
    if (value is DateTime) return value.millisecondsSinceEpoch;
    if (value is int) return value;
    return null;
  }

  static bool _isGuideAdActive(Map<String, dynamic> ad, DateTime now) {
    final startAt = (ad['startAt'] as Timestamp?)?.toDate();
    final endAt = (ad['endAt'] as Timestamp?)?.toDate();
    final startOk = startAt == null || !startAt.isAfter(now);
    final endOk = endAt == null || !endAt.isBefore(now);
    return startOk && endOk;
  }
}

class UsefulInfoScreen extends StatefulWidget {
  final OpenCommunityCallback onOpenCommunity;
  final VoidCallback onOpenGiftcard;
  final VoidCallback onOpenProfile;

  const UsefulInfoScreen({
    super.key,
    required this.onOpenCommunity,
    required this.onOpenGiftcard,
    required this.onOpenProfile,
  });

  @override
  State<UsefulInfoScreen> createState() => _UsefulInfoScreenState();
}

class _UsefulInfoScreenState extends State<UsefulInfoScreen> {
  static const double _bottomFloatingNavClearance = 176;

  final CategoryService _categoryService = CategoryService();

  Future<_PostDocs> _bestPostsFuture = Future.value(const []);
  Future<_PostDocs> _popularPostsFuture = Future.value(const []);
  Future<_PostDocs> _newsPostsFuture = Future.value(const []);
  Future<_PostDocs> _aeroRoutesNewsFuture = Future.value(const []);
  Future<_PostDocs> _secretFlyingNewsFuture = Future.value(const []);
  Future<_PostDocs> _workingHolidayNewsFuture = Future.value(const []);
  Future<_PostDocs> _benefitPostsFuture = Future.value(const []);
  Future<_PostDocs> _noticePostsFuture = Future.value(const []);
  Future<_BoardDocs> _boardsFuture = Future.value(const []);
  Future<_GuideAds> _guideAdsFuture = Future.value(const []);
  Future<RadarTravelProfile> _radarProfileFuture =
      Future.value(RadarTravelProfile.defaults());
  Future<List<RadarItem>> _radarItemsFuture = Future.value(const []);
  Future<double?> _radarAverageCostFuture = Future.value(null);
  bool _guideAdsRefreshInFlight = false;

  @override
  void initState() {
    super.initState();
    unawaited(AnalyticsService.instance.logScreenView(
      'guide',
      screenClass: 'UsefulInfoScreen',
      source: 'screen_init',
    ));
    CardCatalogService().warmProducts();
    _loadSections();
  }

  void _loadSections({bool force = false}) {
    _bestPostsFuture = _cached(
      'bestPosts',
      () => _loadPostsCacheFirst(
        'bestPosts',
        (s) => _fetchBestPosts(source: s),
        (docs) => _bestPostsFuture = Future.value(docs),
      ),
      force: force,
    );
    _popularPostsFuture = _cached(
      'popularPosts',
      () => _loadPostsCacheFirst(
        'popularPosts',
        (s) => _fetchPopularPosts(source: s),
        (docs) => _popularPostsFuture = Future.value(docs),
      ),
      force: force,
    );
    _newsPostsFuture = _cached(
      'newsPosts',
      () => _loadPostsCacheFirst(
        'newsPosts',
        (s) => _fetchPostsByBoard('news', limit: 8, source: s),
        (docs) => _newsPostsFuture = Future.value(docs),
      ),
      force: force,
    );
    _aeroRoutesNewsFuture = _cached(
      'aeroRoutesNewsPosts',
      () => _loadPostsCacheFirst(
        'aeroRoutesNewsPosts',
        (s) => _fetchPostsByBoard('aeroroute_news', limit: 8, source: s),
        (docs) => _aeroRoutesNewsFuture = Future.value(docs),
      ),
      force: force,
    );
    _secretFlyingNewsFuture = _cached(
      'secretFlyingNewsPosts',
      () => _loadPostsCacheFirst(
        'secretFlyingNewsPosts',
        (s) => _fetchPostsByBoard('secretflying_news', limit: 8, source: s),
        (docs) => _secretFlyingNewsFuture = Future.value(docs),
      ),
      force: force,
    );
    _workingHolidayNewsFuture = _cached(
      'workingHolidayNewsPosts',
      () => _loadPostsCacheFirst(
        'workingHolidayNewsPosts',
        (s) => _fetchPostsByBoard('workingholiday_news', limit: 8, source: s),
        (docs) => _workingHolidayNewsFuture = Future.value(docs),
      ),
      force: force,
    );
    _benefitPostsFuture = _cached(
      'benefitPosts',
      () => _loadPostsCacheFirst(
        'benefitPosts',
        (s) => _fetchPostsByBoard('deal', limit: 8, source: s),
        (docs) => _benefitPostsFuture = Future.value(docs),
      ),
      force: force,
    );
    _noticePostsFuture = _cached(
      'noticePosts',
      () => _loadPostsCacheFirst(
        'noticePosts',
        (s) => _fetchPostsByBoard('notice', limit: 6, source: s),
        (docs) => _noticePostsFuture = Future.value(docs),
      ),
      force: force,
    );
    _boardsFuture = _cached(
      'boards',
      _categoryService.getBoards,
      force: force,
    );
    _guideAdsFuture = _loadGuideAds(force: force);
    _loadRadar(force: force);
  }

  Future<void> _refresh() async {
    setState(() => _loadSections(force: true));
    await Future.wait<dynamic>([
      _bestPostsFuture,
      _popularPostsFuture,
      _newsPostsFuture,
      _aeroRoutesNewsFuture,
      _secretFlyingNewsFuture,
      _workingHolidayNewsFuture,
      _benefitPostsFuture,
      _noticePostsFuture,
      _boardsFuture,
      _guideAdsFuture,
      _radarProfileFuture,
      _radarItemsFuture,
      _radarAverageCostFuture,
    ]);
  }

  void _loadRadar({bool force = false}) {
    _radarProfileFuture = _cached(
      'radarProfile',
      RadarService.getTravelProfile,
      force: force,
    );
    _radarAverageCostFuture = _cached(
      'radarAverageCost',
      RadarService.loadAverageCostPerMile,
      force: force,
    );
    _radarItemsFuture = _cached(
      'radarItems',
      () async {
        final profile = await _radarProfileFuture;
        return RadarService.loadRadarItems(profile: profile);
      },
      force: force,
    );
  }

  Future<T> _cached<T>(
    String key,
    Future<T> Function() loader, {
    bool force = false,
  }) {
    return _UsefulInfoMemoryCache.get<T>(key, loader, force: force);
  }

  // 진행 중인 섹션별 서버 백그라운드 갱신 추적 (중복 호출 방지).
  final Set<String> _postSectionRefreshInFlight = {};

  // 게시글 섹션 cache-first 로더 — 커뮤니티 탭과 동일한 전략.
  // 1) Firestore 디스크 캐시(Source.cache)에서 즉시 표시해 네트워크 대기를 없앤다.
  // 2) 캐시가 있으면 서버에서 최신 데이터를 백그라운드로 받아 화면을 갱신한다.
  // 3) 캐시가 없으면(첫 진입) 서버에서 받아 그대로 표시한다.
  Future<_PostDocs> _loadPostsCacheFirst(
    String sectionKey,
    Future<_PostDocs> Function(Source source) run,
    void Function(_PostDocs docs) assign,
  ) async {
    try {
      final cached = await run(Source.cache);
      if (cached.isNotEmpty) {
        unawaited(_refreshPostSectionFromServer(sectionKey, run, assign));
        return cached;
      }
    } catch (_) {
      // 캐시에 해당 쿼리 결과가 없음 — 서버 로드로 진행.
    }
    return run(Source.server);
  }

  Future<void> _refreshPostSectionFromServer(
    String sectionKey,
    Future<_PostDocs> Function(Source source) run,
    void Function(_PostDocs docs) assign,
  ) async {
    if (_postSectionRefreshInFlight.contains(sectionKey)) return;
    _postSectionRefreshInFlight.add(sectionKey);
    try {
      final fresh = await run(Source.server);
      _UsefulInfoMemoryCache.put<_PostDocs>(sectionKey, fresh);
      if (!mounted) return;
      setState(() => assign(fresh));
    } catch (_) {
      // 캐시가 이미 화면에 있으므로 백그라운드 갱신 실패는 조용히 무시한다.
    } finally {
      _postSectionRefreshInFlight.remove(sectionKey);
    }
  }

  Future<_GuideAds> _loadGuideAds({bool force = false}) async {
    if (!force) {
      final memoryCache = _UsefulInfoMemoryCache.peek<_GuideAds>('guideAds');
      if (memoryCache != null) {
        if (!_UsefulInfoMemoryCache.isFresh('guideAds')) {
          unawaited(_refreshGuideAdsInBackground());
        }
        return memoryCache;
      }

      final diskCache = await _UsefulInfoPersistentCache.loadGuideAds();
      if (diskCache != null) {
        final cachedAds = diskCache.data;
        _UsefulInfoMemoryCache.put<_GuideAds>('guideAds', cachedAds);
        unawaited(_refreshGuideAdsInBackground());
        return cachedAds;
      }
    }

    final ads = await _fetchGuideAds();
    _UsefulInfoMemoryCache.put<_GuideAds>('guideAds', ads);
    unawaited(_UsefulInfoPersistentCache.saveGuideAds(ads));
    return ads;
  }

  Future<void> _refreshGuideAdsInBackground() async {
    if (_guideAdsRefreshInFlight) return;
    _guideAdsRefreshInFlight = true;
    try {
      final ads = await _fetchGuideAds();
      _UsefulInfoMemoryCache.put<_GuideAds>('guideAds', ads);
      unawaited(_UsefulInfoPersistentCache.saveGuideAds(ads));
      if (!mounted) return;
      setState(() {
        _guideAdsFuture = Future.value(ads);
      });
    } catch (_) {
      // 캐시가 이미 화면에 있으므로 백그라운드 갱신 실패는 조용히 무시합니다.
    } finally {
      _guideAdsRefreshInFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(
          0,
          0,
          0,
          _bottomFloatingNavClearance,
        ),
        children: [
          _GuideAdBannerSection(
            future: _guideAdsFuture,
            initialAds: _UsefulInfoMemoryCache.peek<_GuideAds>('guideAds'),
            onTapAd: _handleAdTap,
          ),
          const _GiftcardRateTableSection(),
          _QuickActionsSection(
            actions: [
              _QuickAction(
                icon: Icons.video_camera_back_outlined,
                title: '여행영상',
                subtitle: '구글 포토 앨범으로 만들기',
                onTap: () => _trackQuickAction(
                  action: 'travel_reel',
                  targetScreen: 'travel_reel_creator',
                  open: _openTravelReel,
                ),
              ),
              _QuickAction(
                icon: Icons.airplane_ticket_outlined,
                assetIcon: _koreanAirQuickActionIconAsset,
                title: '대한항공',
                subtitle: '보너스석',
                onTap: () => _trackQuickAction(
                  action: 'korean_air_award_dashboard',
                  targetScreen: 'korean_air_award_dashboard',
                  open: () => _push(const KoreanAirAwardDashboardScreen()),
                ),
              ),
              _QuickAction(
                icon: Icons.quiz_outlined,
                assetIcon: _examQuickActionIconAsset,
                title: '마일고사',
                subtitle: '랭킹 도전',
                onTap: () => _trackQuickAction(
                  action: 'mock_exam',
                  targetScreen: 'mock_exam_list',
                  open: _openMockExam,
                ),
              ),
              _QuickAction(
                icon: Icons.hotel_outlined,
                assetIcon: _hotelQuickActionIconAsset,
                title: '포숙',
                subtitle: '포인트 숙박',
                onTap: () => _trackQuickAction(
                  action: 'point_stay',
                  targetScreen: 'point_stay',
                  open: () => unawaited(_openPointStayWithAccessGate()),
                ),
              ),
              _QuickAction(
                icon: Icons.credit_card_outlined,
                assetIcon: _cardQuickActionIconAsset,
                title: '카드',
                subtitle: '혜택 DB',
                onTap: () => _trackQuickAction(
                  action: 'card',
                  targetScreen: 'card_hub',
                  open: () => _push(CardHubScreen(
                    onRequireLogin: _openProfileTabForLogin,
                  )),
                ),
              ),
              _QuickAction(
                icon: Icons.forum_outlined,
                assetIcon: _chatQuickActionIconAsset,
                title: '채팅',
                subtitle: '실시간 정보',
                onTap: () => _trackQuickAction(
                  action: 'chat',
                  targetScreen: 'community_chat',
                  open: () => _push(const CommunityChatScreen()),
                ),
              ),
              _QuickAction(
                icon: Icons.card_giftcard,
                assetIcon: _giftcardQuickActionIconAsset,
                title: '상품권',
                subtitle: '시세/지도',
                onTap: () => _trackQuickAction(
                  action: 'giftcard',
                  targetScreen: 'giftcard',
                  open: widget.onOpenGiftcard,
                ),
              ),
              _QuickAction(
                icon: Icons.flight_takeoff,
                assetIcon: _dealsQuickActionIconAsset,
                title: '특가',
                subtitle: '항공권',
                onTap: () => _trackQuickAction(
                  action: 'deals',
                  targetScreen: 'deals',
                  open: () => _push(const DealsScreen()),
                ),
              ),
              _QuickAction(
                icon: Icons.shopping_cart_outlined,
                title: '구매 등록',
                subtitle: '상품권',
                onTap: () => _trackQuickAction(
                  action: 'gift_buy',
                  targetScreen: 'gift_buy',
                  open: () {
                    unawaited(AnalyticsService.instance.logAction(
                      'gift_buy_started',
                      params: {'mode': 'create', 'source': 'guide'},
                    ));
                    _push(const GiftBuyScreen());
                  },
                ),
              ),
              _QuickAction(
                icon: Icons.attach_money_outlined,
                title: '판매 등록',
                subtitle: '상품권',
                onTap: () => _trackQuickAction(
                  action: 'gift_sell',
                  targetScreen: 'gift_sell',
                  open: () {
                    unawaited(AnalyticsService.instance.logAction(
                      'gift_sell_started',
                      params: {'mode': 'create', 'source': 'guide'},
                    ));
                    _push(const GiftSellScreen());
                  },
                ),
              ),
              _QuickAction(
                icon: Icons.person_outline,
                title: '프로필',
                subtitle: '내 활동',
                onTap: () => _trackQuickAction(
                  action: 'profile',
                  targetScreen: 'profile',
                  open: widget.onOpenProfile,
                ),
              ),
            ],
          ),
          _PostSection(
            title: '베스트 게시글',
            icon: Icons.local_fire_department_outlined,
            future: _bestPostsFuture,
            initialPosts: _UsefulInfoMemoryCache.peek<_PostDocs>('bestPosts'),
            emptyText: '아직 베스트 게시글이 없습니다.',
            onSeeAll: () => widget.onOpenCommunity(),
            onTapPost: _openPost,
            showThumbnail: true,
          ),
          _RadarSection(
            profileFuture: _radarProfileFuture,
            itemsFuture: _radarItemsFuture,
            onRefresh: () => setState(() => _loadRadar(force: true)),
            onEditProfile: _openRadarProfileSheet,
            onTapItem: _handleRadarTap,
            onShareItem: _openRadarShareSheet,
            onSubscribe: _saveRadarSubscription,
            onCalculate: _openRadarCalculator,
          ),
          _PostSection(
            title: '인기 게시글',
            icon: Icons.trending_up,
            future: _popularPostsFuture,
            initialPosts:
                _UsefulInfoMemoryCache.peek<_PostDocs>('popularPosts'),
            emptyText: '인기 게시글을 불러오지 못했습니다.',
            onSeeAll: () => widget.onOpenCommunity(),
            onTapPost: _openPost,
            showThumbnail: true,
          ),
          _PostSection(
            title: 'AeroRoutes',
            icon: Icons.public,
            future: _aeroRoutesNewsFuture,
            initialPosts:
                _UsefulInfoMemoryCache.peek<_PostDocs>('aeroRoutesNewsPosts'),
            emptyText: 'AeroRoutes 뉴스가 준비되는 중입니다.',
            onSeeAll: () => widget.onOpenCommunity(
              boardId: 'aeroroute_news',
              boardName: 'AeroRoutes',
            ),
            onTapPost: _openPost,
          ),
          _PostSection(
            title: 'SecretFlying',
            icon: Icons.public,
            future: _secretFlyingNewsFuture,
            initialPosts:
                _UsefulInfoMemoryCache.peek<_PostDocs>('secretFlyingNewsPosts'),
            emptyText: 'SecretFlying 뉴스가 준비되는 중입니다.',
            onSeeAll: () => widget.onOpenCommunity(
              boardId: 'secretflying_news',
              boardName: 'SecretFlying',
            ),
            onTapPost: _openPost,
          ),
          _PostSection(
            title: '워킹홀리데이',
            icon: Icons.public,
            future: _workingHolidayNewsFuture,
            initialPosts: _UsefulInfoMemoryCache.peek<_PostDocs>(
              'workingHolidayNewsPosts',
            ),
            emptyText: '워킹홀리데이 뉴스가 준비되는 중입니다.',
            onSeeAll: () => widget.onOpenCommunity(
              boardId: 'workingholiday_news',
              boardName: '워킹홀리데이',
            ),
            onTapPost: _openPost,
          ),
          _PostSection(
            title: '오늘의 뉴스',
            icon: Icons.newspaper_outlined,
            future: _newsPostsFuture,
            initialPosts: _UsefulInfoMemoryCache.peek<_PostDocs>('newsPosts'),
            emptyText: '등록된 뉴스가 없습니다.',
            onSeeAll: () => widget.onOpenCommunity(
              boardId: 'news',
              boardName: '오늘의 뉴스',
            ),
            onTapPost: _openPost,
          ),
          _PostSection(
            title: '적립/카드혜택',
            icon: Icons.credit_card_outlined,
            future: _benefitPostsFuture,
            initialPosts:
                _UsefulInfoMemoryCache.peek<_PostDocs>('benefitPosts'),
            emptyText: '등록된 혜택 글이 없습니다.',
            onSeeAll: () => widget.onOpenCommunity(
              boardId: 'deal',
              boardName: '적립/카드 혜택',
            ),
            onTapPost: _openPost,
          ),
          _FeatureLinkSection(
            title: '핫딜',
            icon: Icons.local_offer_outlined,
            items: [
              _FeatureLink(
                title: '특가 항공권',
                subtitle: '여행사 특가 모아보기',
                icon: Icons.flight,
                onTap: () => _push(const FlightDealsScreen()),
              ),
              _FeatureLink(
                title: '쇼핑몰 적립',
                subtitle: '땅콩 적립 바로가기',
                icon: Icons.shopping_bag_outlined,
                onTap: () => _push(const DealsScreen()),
              ),
            ],
          ),
          _PopularBoardSection(
            title: '인기 게시판',
            icon: Icons.dashboard_outlined,
            boardsFuture: _boardsFuture,
            postsFuture: _popularPostsFuture,
            initialBoards: _UsefulInfoMemoryCache.peek<_BoardDocs>('boards'),
            initialPosts:
                _UsefulInfoMemoryCache.peek<_PostDocs>('popularPosts'),
            onOpenCommunity: widget.onOpenCommunity,
          ),
          _PostSection(
            title: '운영 공지사항',
            icon: Icons.campaign_outlined,
            future: _noticePostsFuture,
            initialPosts: _UsefulInfoMemoryCache.peek<_PostDocs>('noticePosts'),
            emptyText: '새 공지사항이 없습니다.',
            onSeeAll: () => widget.onOpenCommunity(
              boardId: 'notice',
              boardName: '운영 공지사항',
            ),
            onTapPost: _openPost,
          ),
        ],
      ),
    );
  }

  Future<_PostDocs> _fetchBestPosts({Source source = Source.serverAndCache}) async {
    final getOptions = GetOptions(source: source);
    final metaDoc = await FirebaseFirestore.instance
        .collection('meta')
        .doc('bestPosts')
        .get(getOptions);
    final List<dynamic> idsDynamic = metaDoc.data()?['postIds'] ?? [];
    final postIds = idsDynamic.map((e) => e.toString()).take(10).toList();
    if (postIds.isEmpty) return [];

    final snapshot = await FirebaseFirestore.instance
        .collectionGroup('posts')
        .where('postId', whereIn: postIds)
        .where('isDeleted', isEqualTo: false)
        .get(getOptions);

    final docs = snapshot.docs.where(_isVisiblePost).toList()
      ..sort((a, b) =>
          postIds.indexOf(_postId(a)).compareTo(postIds.indexOf(_postId(b))));
    return docs;
  }

  Future<_PostDocs> _fetchPopularPosts(
      {Source source = Source.serverAndCache}) async {
    final snapshot = await FirebaseFirestore.instance
        .collectionGroup('posts')
        .where('isDeleted', isEqualTo: false)
        .orderBy('likesCount', descending: true)
        .limit(10)
        .get(GetOptions(source: source));
    return snapshot.docs.where(_isVisiblePost).toList();
  }

  Future<_PostDocs> _fetchPostsByBoard(
    String boardId, {
    int limit = 8,
    Source source = Source.serverAndCache,
  }) async {
    final snapshot = await FirebaseFirestore.instance
        .collectionGroup('posts')
        .where('boardId', isEqualTo: boardId)
        .where('isDeleted', isEqualTo: false)
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .get(GetOptions(source: source));
    return snapshot.docs.where(_isVisiblePost).toList();
  }

  Future<_GuideAds> _fetchGuideAds() async {
    final now = DateTime.now();
    final snap = await FirebaseFirestore.instance
        .collection('bottom_sheet_ads')
        .where('isActive', isEqualTo: true)
        .orderBy('priority', descending: false)
        .limit(12)
        .get();

    return snap.docs
        .map<Map<String, dynamic>>(
      (doc) => <String, dynamic>{'id': doc.id, ...doc.data()},
    )
        .where((ad) {
      final Timestamp? startTs = ad['startAt'] as Timestamp?;
      final Timestamp? endTs = ad['endAt'] as Timestamp?;
      final startAt = startTs?.toDate();
      final endAt = endTs?.toDate();
      final startOk = startAt == null || !startAt.isAfter(now);
      final endOk = endAt == null || !endAt.isBefore(now);
      return startOk && endOk;
    }).toList();
  }

  bool _isVisiblePost(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data();
    return data['isHidden'] != true;
  }

  String _postId(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    return (doc.data()['postId'] as String?) ?? doc.id;
  }

  void _openPost(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data();
    final dateString = doc.reference.parent.parent?.id;
    if (dateString == null) return;
    unawaited(AnalyticsService.instance.logAction(
      'guide_section_post_open',
      params: {
        'post_id': _postId(doc),
        'board_id': (data['boardId'] as String?) ?? 'free',
        'source': 'guide',
      },
    ));

    Navigator.push(
      context,
      MaterialPageRoute(
        settings: const RouteSettings(name: 'community_detail'),
        builder: (_) => CommunityDetailScreen(
          postId: _postId(doc),
          boardId: (data['boardId'] as String?) ?? 'free',
          boardName: _displayBoardName(data),
          dateString: dateString,
        ),
      ),
    );
  }

  void _push(Widget screen) {
    Navigator.push(
      context,
      MaterialPageRoute(
        settings:
            RouteSettings(name: AnalyticsService.screenNameForWidget(screen)),
        builder: (_) => screen,
      ),
    );
  }

  Future<void> _openPointStayWithAccessGate() async {
    final profile = await _loadCurrentUserProfile();
    if (!mounted) return;

    final rank = CommunityAccessLevel.userRank(profile);
    if (rank >= _pointStayMinimumRank) {
      _push(const PointStayScreen());
      return;
    }

    unawaited(AnalyticsService.instance.logAction(
      'point_stay_access_blocked',
      params: {
        'source': 'guide_quick_action',
        'required_rank': _pointStayMinimumRank,
        'user_rank': rank,
      },
    ));

    final openGuide = await _showPointStayAccessDialog();
    if (!mounted || openGuide != true) return;
    await _openGradeGuidePost();
  }

  void _openMockExam() {
    if (FirebaseAuth.instance.currentUser == null) {
      Fluttertoast.showToast(msg: '마일고사는 로그인 후 이용할 수 있습니다.');
      _openProfileTabForLogin();
      return;
    }
    _push(MockExamListScreen(onRequireLogin: _openProfileTabForLogin));
  }

  Future<Map<String, dynamic>?> _loadCurrentUserProfile() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return null;

    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .get();
      return doc.data();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _showPointStayAccessDialog() async {
    if (!mounted) return false;

    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            title: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: const BoxDecoration(
                    color: Colors.black,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.lock_outline_rounded,
                    color: Colors.white,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    '포숙 입장 조건',
                    style: TextStyle(
                      color: Colors.black,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            content: const Text(
              '포인트 숙박은 이코노미 Lv.2 이상부터 이용할 수 있습니다.\n\n'
              '등급 안내 게시글에서 레벨업 조건을 확인해 주세요.',
              style: TextStyle(
                color: Colors.black87,
                fontSize: 14,
                height: 1.5,
              ),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text(
                  '닫기',
                  style: TextStyle(
                    color: Colors.black54,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.black,
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: const Text(
                  '등급 안내 보기',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _openGradeGuidePost() async {
    unawaited(AnalyticsService.instance.logAction(
      'grade_guide_open',
      params: {'source': 'point_stay_access_dialog'},
    ));

    try {
      await FirebaseFirestore.instance
          .collection('posts')
          .doc(_gradeGuidePostDateString)
          .collection('posts')
          .doc(_gradeGuidePostId)
          .update({
        'viewsCount': FieldValue.increment(1),
      });
    } catch (_) {
      // 조회수 업데이트 실패는 안내 글 진입을 막지 않습니다.
    }

    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        settings: const RouteSettings(name: 'community_detail'),
        builder: (_) => CommunityDetailScreen(
          postId: _gradeGuidePostId,
          boardId: _gradeGuideBoardId,
          boardName: _boardNameById[_gradeGuideBoardId] ?? '운영 공지사항',
          dateString: _gradeGuidePostDateString,
        ),
      ),
    );
  }

  Future<void> _openTravelReel() async {
    final uri = Uri.https('milecatch.com', '/travel', {'reel': 'new'});
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The device may not have a browser that handles HTTPS links.
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('여행 영상 페이지를 열 수 없어요. 브라우저를 확인해 주세요.')),
    );
  }

  void _trackQuickAction({
    required String action,
    required String targetScreen,
    required VoidCallback open,
  }) {
    unawaited(AnalyticsService.instance.logAction(
      'guide_quick_action_clicked',
      params: {
        'action': action,
        'target_screen': targetScreen,
      },
    ));
    open();
  }

  void _openProfileTabForLogin() {
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
    widget.onOpenProfile();
  }

  Future<void> _openRadarProfileSheet() async {
    final initial = await _radarProfileFuture.catchError(
      (_) => RadarTravelProfile.defaults(),
    );
    if (!mounted) return;

    final profile = await showModalBottomSheet<RadarTravelProfile>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _RadarProfileSheet(initial: initial),
    );
    if (profile == null || !mounted) return;

    try {
      await RadarService.saveTravelProfile(profile);
      if (!mounted) return;
      setState(() => _loadRadar(force: true));
      Fluttertoast.showToast(msg: '레이더 조건을 저장했습니다.');
    } on StateError {
      Fluttertoast.showToast(msg: '로그인 후 레이더 조건을 저장할 수 있습니다.');
    } catch (_) {
      Fluttertoast.showToast(msg: '레이더 조건 저장에 실패했습니다.');
    }
  }

  Future<void> _handleRadarTap(RadarItem item) async {
    unawaited(AnalyticsService.instance.logAction(
      'radar_item_open',
      params: {
        'item_type': item.itemType,
        'entity_id': item.id,
        'source': 'guide_radar',
      },
    ));
    if (item.itemType == RadarItemType.valueCalculator ||
        item.itemType == RadarItemType.cardCalculator) {
      await _openRadarCalculator(item);
      return;
    }

    if (_isGiftcardDealRadarItem(item)) {
      final dealId = item.payload['giftcardDealId']?.toString() ?? '';
      if (dealId.isNotEmpty) {
        _push(GiftcardDealDetailScreen(dealId: dealId));
      } else {
        widget.onOpenGiftcard();
      }
      return;
    }

    final link = item.deepLink.trim();
    final uri = Uri.tryParse(link);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }

    switch (item.itemType) {
      case RadarItemType.flightDeal:
        _push(const FlightDealsScreen());
        break;
      case RadarItemType.giftcard:
        widget.onOpenGiftcard();
        break;
      case RadarItemType.cancelAlert:
      case RadarItemType.mileageSeat:
        _push(const CancellationNotificationScreen());
        break;
      case RadarItemType.benefitNews:
        _openRadarPost(item);
        break;
      default:
        widget.onOpenCommunity();
        break;
    }
  }

  void _openRadarPost(RadarItem item) {
    final postId = item.payload['postId']?.toString() ?? '';
    final boardId = item.payload['boardId']?.toString() ?? 'free';
    final boardName = item.payload['boardName']?.toString() ?? '커뮤니티';
    final dateString = item.payload['dateString']?.toString() ?? '';
    if (postId.isEmpty || dateString.isEmpty) {
      widget.onOpenCommunity();
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => CommunityDetailScreen(
          postId: postId,
          boardId: boardId,
          boardName: boardName,
          dateString: dateString,
        ),
      ),
    );
  }

  Future<void> _openRadarValueCalculator(RadarItem item) async {
    final averageCost = item.costPerMile ??
        await _radarAverageCostFuture.catchError((_) => null);
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _RadarValueCalculatorSheet(
        item: item,
        averageCostPerMile: averageCost,
      ),
    );
  }

  Future<void> _openRadarCalculator(RadarItem item) async {
    if (item.itemType == RadarItemType.cardCalculator) {
      await _openRadarCardCalculator(item);
      return;
    }
    await _openRadarValueCalculator(item);
  }

  Future<void> _openRadarCardCalculator(RadarItem item) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _RadarCardCalculatorSheet(
        item: item,
        onOpenCard: (product) {
          Navigator.of(sheetContext).pop();
          _push(CardProductDetailScreen(
            cardId: product.id,
            onRequireLogin: _openProfileTabForLogin,
          ));
        },
        onOpenHub: () {
          Navigator.of(sheetContext).pop();
          _push(CardHubScreen(
            onRequireLogin: _openProfileTabForLogin,
          ));
        },
      ),
    );
  }

  Future<void> _openRadarShareSheet(RadarItem item) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _RadarShareSheet(item: item),
    );
  }

  Future<void> _saveRadarSubscription(RadarItem item) async {
    unawaited(AnalyticsService.instance.logAction(
      'radar_subscribe_start',
      params: {
        'item_type': item.itemType,
        'entity_id': item.id,
      },
    ));
    if (_isGiftcardDealRadarItem(item)) {
      await _openGiftcardDealAlertSheet(item);
      return;
    }

    try {
      await RadarService.saveRadarSubscription(item);
      unawaited(AnalyticsService.instance.logAction(
        'radar_subscribe_success',
        params: {
          'item_type': item.itemType,
          'entity_id': item.id,
        },
      ));
      Fluttertoast.showToast(msg: '레이더 알림 조건을 저장했습니다.');
    } on StateError {
      Fluttertoast.showToast(msg: '로그인 후 레이더 알림을 저장할 수 있습니다.');
    } catch (_) {
      Fluttertoast.showToast(msg: '레이더 알림 저장에 실패했습니다.');
    }
  }

  bool _isGiftcardDealRadarItem(RadarItem item) {
    return item.itemType == RadarItemType.giftcard &&
        item.payload['giftcardRadarKind'] == 'deal';
  }

  Future<void> _openGiftcardDealAlertSheet(RadarItem item) async {
    final dealId = item.payload['giftcardDealId']?.toString() ?? '';
    if (dealId.isEmpty) {
      Fluttertoast.showToast(msg: '상품권 특가 정보를 찾을 수 없습니다.');
      return;
    }
    try {
      final deal = await GiftcardDealService.loadDeal(dealId);
      if (!mounted) return;
      if (deal == null) {
        Fluttertoast.showToast(msg: '상품권 특가 정보를 찾을 수 없습니다.');
        return;
      }
      await showGiftcardDealAlertEditor(context, deal: deal);
    } catch (_) {
      Fluttertoast.showToast(msg: '상품권 특가 알림 설정을 열지 못했습니다.');
    }
  }

  void _handleAdTap(Map<String, dynamic> ad) {
    final linkType = (ad['linkType'] as String?) ?? 'web';
    final linkValue = (ad['linkValue'] as String?) ?? '';

    if (linkValue.isEmpty) return;
    unawaited(AnalyticsService.instance.logAction(
      'guide_ad_clicked',
      params: {
        'ad_id': (ad['id'] ?? '').toString(),
        'link_type': linkType,
      },
    ));

    if (linkType == 'web') {
      unawaited(AnalyticsService.instance.logAction(
        'external_link_open',
        params: {
          'screen': 'guide',
          'entity_type': 'guide_ad',
          'entity_id': (ad['id'] ?? '').toString(),
        },
      ));
      launchUrl(Uri.parse(linkValue), mode: LaunchMode.externalApplication);
      return;
    }

    if (linkType == 'deeplink') {
      final handled = BranchService().openInternalDeepLinkValue(
        linkValue,
        context: context,
      );
      if (!handled) {
        Fluttertoast.showToast(msg: '지원하지 않는 딥링크입니다.');
      }
    }
  }
}

class _GuideAdBannerSection extends StatelessWidget {
  final Future<_GuideAds> future;
  final _GuideAds? initialAds;
  final ValueChanged<Map<String, dynamic>> onTapAd;

  const _GuideAdBannerSection({
    required this.future,
    required this.initialAds,
    required this.onTapAd,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_GuideAds>(
      future: future,
      initialData: initialAds,
      builder: (context, snapshot) {
        final ads = snapshot.data ?? const <Map<String, dynamic>>[];
        if (ads.isEmpty) return const SizedBox.shrink();

        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _GuideAdBannerCarousel(
            ads: ads,
            onTapAd: onTapAd,
          ),
        );
      },
    );
  }
}

class _GuideAdBannerCarousel extends StatefulWidget {
  final _GuideAds ads;
  final ValueChanged<Map<String, dynamic>> onTapAd;

  const _GuideAdBannerCarousel({
    required this.ads,
    required this.onTapAd,
  });

  @override
  State<_GuideAdBannerCarousel> createState() => _GuideAdBannerCarouselState();
}

class _GuideAdBannerCarouselState extends State<_GuideAdBannerCarousel> {
  late final PageController _pageController;
  Timer? _timer;
  int _currentPage = 0;

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
    _startAutoScroll();
  }

  @override
  void didUpdateWidget(covariant _GuideAdBannerCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ads.length != widget.ads.length) {
      _timer?.cancel();
      _currentPage = 0;
      if (_pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
      _startAutoScroll();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  void _startAutoScroll() {
    if (widget.ads.length <= 1) return;

    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!_pageController.hasClients) return;
      final nextPage = ((_pageController.page?.round() ?? _currentPage) + 1) %
          widget.ads.length;
      _pageController.animateToPage(
        nextPage,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeInOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 16 / 8,
      child: ClipRRect(
        borderRadius: BorderRadius.zero,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PageView.builder(
              controller: _pageController,
              itemCount: widget.ads.length,
              onPageChanged: (index) => setState(() => _currentPage = index),
              itemBuilder: (context, index) {
                final ad = widget.ads[index];
                final imageUrl = (ad['imageUrl'] as String?) ?? '';
                return Material(
                  color: const Color(0xFFEDEEF2),
                  child: InkWell(
                    onTap: () => widget.onTapAd(ad),
                    child: imageUrl.isEmpty
                        ? const Center(
                            child: Text(
                              '이미지가 없습니다',
                              style: TextStyle(color: Colors.black54),
                            ),
                          )
                        : Image.network(
                            imageUrl,
                            fit: BoxFit.cover,
                            alignment: Alignment.center,
                            loadingBuilder: (context, child, progress) {
                              if (progress == null) return child;
                              return const Center(
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              );
                            },
                            errorBuilder: (context, error, stackTrace) {
                              return const Center(
                                child: Text(
                                  '이미지를 불러오지 못했습니다',
                                  style: TextStyle(color: Colors.black54),
                                ),
                              );
                            },
                          ),
                  ),
                );
              },
            ),
            if (widget.ads.length > 1)
              Positioned(
                right: 14,
                bottom: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.36),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${_currentPage + 1}/${widget.ads.length}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.normal,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RadarSection extends StatelessWidget {
  final Future<RadarTravelProfile> profileFuture;
  final Future<List<RadarItem>> itemsFuture;
  final VoidCallback onRefresh;
  final VoidCallback onEditProfile;
  final ValueChanged<RadarItem> onTapItem;
  final ValueChanged<RadarItem> onShareItem;
  final ValueChanged<RadarItem> onSubscribe;
  final ValueChanged<RadarItem> onCalculate;

  const _RadarSection({
    required this.profileFuture,
    required this.itemsFuture,
    required this.onRefresh,
    required this.onEditProfile,
    required this.onTapItem,
    required this.onShareItem,
    required this.onSubscribe,
    required this.onCalculate,
  });

  @override
  Widget build(BuildContext context) {
    return _SectionShell(
      title: '마일캐치 레이더',
      icon: Icons.radar_outlined,
      child: FutureBuilder<RadarTravelProfile>(
        future: profileFuture,
        initialData: RadarTravelProfile.defaults(),
        builder: (context, profileSnapshot) {
          final profile = profileSnapshot.data ?? RadarTravelProfile.defaults();
          return Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE1E7EF)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE8F0FE),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.radar_outlined,
                        color: Color(0xFF1A56DB),
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '오늘 잡을 액션',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.normal,
                              color: Color(0xFF111827),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            profile.summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.normal,
                              color: Color(0xFF64748B),
                            ),
                          ),
                        ],
                      ),
                    ),
                    _RadarIconButton(
                      icon: Icons.refresh_rounded,
                      tooltip: '새로고침',
                      onTap: onRefresh,
                    ),
                    const SizedBox(width: 6),
                    _RadarIconButton(
                      icon: Icons.tune_rounded,
                      tooltip: '조건',
                      onTap: onEditProfile,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                FutureBuilder<List<RadarItem>>(
                  future: itemsFuture,
                  builder: (context, snapshot) {
                    final items = snapshot.data ?? const <RadarItem>[];
                    if (items.isEmpty &&
                        snapshot.connectionState == ConnectionState.waiting) {
                      return const _RadarLoadingStrip();
                    }
                    if (items.isEmpty) {
                      return _RadarEmptyState(onRefresh: onRefresh);
                    }
                    return SizedBox(
                      height: 232,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 10),
                        itemBuilder: (context, index) {
                          final item = items[index];
                          return _RadarItemCard(
                            item: item,
                            onTap: () => onTapItem(item),
                            onShare: () => onShareItem(item),
                            onSubscribe: () => onSubscribe(item),
                            onCalculate: () => onCalculate(item),
                          );
                        },
                      ),
                    );
                  },
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _RadarItemCard extends StatelessWidget {
  final RadarItem item;
  final VoidCallback onTap;
  final VoidCallback onShare;
  final VoidCallback onSubscribe;
  final VoidCallback onCalculate;

  const _RadarItemCard({
    required this.item,
    required this.onTap,
    required this.onShare,
    required this.onSubscribe,
    required this.onCalculate,
  });

  @override
  Widget build(BuildContext context) {
    final accent = _radarAccentColor(item.itemType);
    final metrics = [
      item.priceLabel,
      item.milesLabel,
      item.costPerMileLabel ?? item.cashValueLabel,
      if (item.urgency.isNotEmpty) item.urgency,
    ].whereType<String>().take(3).toList();
    final canSubscribe = item.itemType != RadarItemType.valueCalculator &&
        item.itemType != RadarItemType.cardCalculator;

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          width: 252,
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE2E8F0)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x0A000000),
                blurRadius: 12,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      _radarIcon(item.itemType),
                      color: accent,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.typeLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.normal,
                        color: accent,
                      ),
                    ),
                  ),
                  Text(
                    item.updatedAtLabel,
                    style: const TextStyle(
                      fontSize: 10,
                      color: Color(0xFF94A3B8),
                      fontWeight: FontWeight.normal,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  height: 1.16,
                  fontWeight: FontWeight.normal,
                  color: Color(0xFF0F172A),
                ),
              ),
              if (item.subtitle.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  item.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.normal,
                    color: Color(0xFF64748B),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                item.reason,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  height: 1.24,
                  color: Color(0xFF334155),
                  fontWeight: FontWeight.normal,
                ),
              ),
              const Spacer(),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: metrics
                    .map((metric) => _RadarMetricChip(text: metric))
                    .toList(),
              ),
              const SizedBox(height: 9),
              Row(
                children: [
                  _RadarTextButton(
                    icon: Icons.calculate_outlined,
                    label: '계산',
                    onTap: onCalculate,
                  ),
                  if (canSubscribe) ...[
                    const SizedBox(width: 6),
                    _RadarTextButton(
                      icon: Icons.notifications_active_outlined,
                      label: '알림',
                      onTap: onSubscribe,
                    ),
                  ],
                  const Spacer(),
                  _RadarIconButton(
                    icon: Icons.ios_share,
                    tooltip: '공유',
                    onTap: onShare,
                    compact: true,
                  ),
                  const SizedBox(width: 4),
                  _RadarIconButton(
                    icon: Icons.arrow_forward_rounded,
                    tooltip: '열기',
                    onTap: onTap,
                    compact: true,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RadarMetricChip extends StatelessWidget {
  final String text;

  const _RadarMetricChip({required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.normal,
          color: Color(0xFF334155),
        ),
      ),
    );
  }
}

class _RadarIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool compact;

  const _RadarIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final size = compact ? 30.0 : 34.0;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Icon(icon, size: compact ? 17 : 19, color: Colors.black87),
        ),
      ),
    );
  }
}

class _RadarTextButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _RadarTextButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(
          color: McColors.accent,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 15),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RadarLoadingStrip extends StatelessWidget {
  const _RadarLoadingStrip();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 116,
      child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
    );
  }
}

class _RadarEmptyState extends StatelessWidget {
  final VoidCallback onRefresh;

  const _RadarEmptyState({required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        children: [
          const Icon(Icons.radar_outlined, color: Color(0xFF64748B)),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              '아직 잡힌 레이더 카드가 없습니다.',
              style: TextStyle(
                color: Color(0xFF475569),
                fontWeight: FontWeight.normal,
              ),
            ),
          ),
          TextButton(
            onPressed: onRefresh,
            child: const Text('새로고침'),
          ),
        ],
      ),
    );
  }
}

class _RadarProfileSheet extends StatefulWidget {
  final RadarTravelProfile initial;

  const _RadarProfileSheet({required this.initial});

  @override
  State<_RadarProfileSheet> createState() => _RadarProfileSheetState();
}

class _RadarProfileSheetState extends State<_RadarProfileSheet> {
  late final TextEditingController _airportsController;
  late final TextEditingController _regionsController;
  late final TextEditingController _dateFlexController;
  late final TextEditingController _budgetController;
  late final TextEditingController _koreanAirController;
  late final TextEditingController _asianaController;
  late bool _giftcardEnabled;
  late Set<String> _cabins;

  @override
  void initState() {
    super.initState();
    _airportsController = TextEditingController(
      text: widget.initial.homeAirports.join(', '),
    );
    _regionsController = TextEditingController(
      text: widget.initial.targetRegions.join(', '),
    );
    _dateFlexController = TextEditingController(
      text: widget.initial.dateFlexibility.toString(),
    );
    _budgetController = TextEditingController(
      text: widget.initial.maxCashBudget?.toString() ?? '',
    );
    _koreanAirController = TextEditingController(
      text: (widget.initial.mileageBalances['대한항공'] ?? 0).toString(),
    );
    _asianaController = TextEditingController(
      text: (widget.initial.mileageBalances['아시아나'] ?? 0).toString(),
    );
    _giftcardEnabled = widget.initial.giftcardEnabled;
    _cabins = widget.initial.preferredCabins.toSet();
  }

  @override
  void dispose() {
    _airportsController.dispose();
    _regionsController.dispose();
    _dateFlexController.dispose();
    _budgetController.dispose();
    _koreanAirController.dispose();
    _asianaController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _RadarSheetFrame(
      title: '레이더 조건',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _RadarSheetTextField(
            controller: _airportsController,
            label: '선호 출발 공항',
            hint: 'ICN, GMP, PUS',
          ),
          const SizedBox(height: 12),
          const ColoredBox(
            color: Colors.white,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '선호 좌석',
                style: TextStyle(
                  fontWeight: FontWeight.normal,
                  color: Colors.black,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: ['이코노미', '비즈니스', '퍼스트'].map((cabin) {
              return FilterChip(
                label: Text(cabin),
                selected: _cabins.contains(cabin),
                onSelected: (selected) {
                  setState(() {
                    if (selected) {
                      _cabins.add(cabin);
                    } else {
                      _cabins.remove(cabin);
                    }
                  });
                },
                backgroundColor: Colors.white,
                selectedColor: const Color(0xFFE8F0FE),
                checkmarkColor: const Color(0xFF1A56DB),
              );
            }).toList(),
          ),
          const SizedBox(height: 12),
          _RadarSheetTextField(
            controller: _regionsController,
            label: '관심 지역',
            hint: '미주, 유럽, 일본',
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _RadarSheetTextField(
                  controller: _dateFlexController,
                  label: '날짜 유연성',
                  hint: '90',
                  keyboardType: TextInputType.number,
                  suffix: '일',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _RadarSheetTextField(
                  controller: _budgetController,
                  label: '현금 예산',
                  hint: '1500000',
                  keyboardType: TextInputType.number,
                  suffix: '원',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _RadarSheetTextField(
                  controller: _koreanAirController,
                  label: '대한항공',
                  hint: '0',
                  keyboardType: TextInputType.number,
                  suffix: '마일',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _RadarSheetTextField(
                  controller: _asianaController,
                  label: '아시아나',
                  hint: '0',
                  keyboardType: TextInputType.number,
                  suffix: '마일',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SwitchListTile(
            value: _giftcardEnabled,
            contentPadding: EdgeInsets.zero,
            activeThumbColor: Colors.white,
            activeTrackColor: Colors.black,
            inactiveThumbColor: Colors.black,
            inactiveTrackColor: Colors.white,
            trackOutlineColor: WidgetStateProperty.all(Colors.black),
            title: const Text(
              '상품권 시세/특가 포함',
              style: TextStyle(fontWeight: FontWeight.normal),
            ),
            onChanged: (value) => setState(() => _giftcardEnabled = value),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.black,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text(
                '조건 저장',
                style: TextStyle(fontWeight: FontWeight.normal),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _save() {
    final profile = RadarTravelProfile(
      homeAirports: _commaList(_airportsController.text, fallback: ['ICN'])
          .map((value) => value.toUpperCase())
          .toList(),
      preferredCabins:
          _cabins.isEmpty ? ['비즈니스'] : _cabins.toList(growable: false),
      targetRegions: _commaList(
        _regionsController.text,
        fallback: ['미주', '유럽', '일본'],
      ),
      dateFlexibility: _parseInt(_dateFlexController.text) ?? 90,
      mileageBalances: {
        '대한항공': _parseInt(_koreanAirController.text) ?? 0,
        '아시아나': _parseInt(_asianaController.text) ?? 0,
      },
      maxCashBudget: _parseInt(_budgetController.text),
      giftcardEnabled: _giftcardEnabled,
    );
    Navigator.of(context).pop(profile);
  }
}

class _RadarCardCalculatorSheet extends StatefulWidget {
  final RadarItem item;
  final ValueChanged<CatalogCardProduct> onOpenCard;
  final VoidCallback onOpenHub;

  const _RadarCardCalculatorSheet({
    required this.item,
    required this.onOpenCard,
    required this.onOpenHub,
  });

  @override
  State<_RadarCardCalculatorSheet> createState() =>
      _RadarCardCalculatorSheetState();
}

class _RadarCardCalculatorSheetState extends State<_RadarCardCalculatorSheet> {
  final CardCatalogService _service = CardCatalogService();
  late final TextEditingController _monthlyController;
  late final TextEditingController _giftcardController;
  late final TextEditingController _mileValueController;
  late String _airline;
  late bool _usesOverseas;
  late bool _wantsLounge;
  bool _loadingProfile = false;

  @override
  void initState() {
    super.initState();
    final defaults = CardPreferenceProfile.defaults();
    _airline =
        widget.item.payload['preferredAirline']?.toString().trim().isNotEmpty ==
                true
            ? widget.item.payload['preferredAirline'].toString().trim()
            : defaults.preferredAirline;
    _usesOverseas = defaults.usesOverseas;
    _wantsLounge = defaults.wantsLounge;
    _monthlyController =
        TextEditingController(text: defaults.monthlySpendKRW.toString());
    _giftcardController = TextEditingController(
      text: (defaults.spendCategories['giftcard'] ?? 0).toString(),
    );
    _mileValueController =
        TextEditingController(text: defaults.mileValueKRW.toString());
    _loadSavedProfile();
  }

  @override
  void dispose() {
    _monthlyController.dispose();
    _giftcardController.dispose();
    _mileValueController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedProfile() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    setState(() => _loadingProfile = true);
    try {
      final profile = await _service.loadCardPreferenceProfile(uid: uid);
      if (!mounted) return;
      setState(() {
        _airline = profile.preferredAirline;
        _usesOverseas = profile.usesOverseas;
        _wantsLounge = profile.wantsLounge;
        _monthlyController.text = profile.monthlySpendKRW.toString();
        _giftcardController.text =
            (profile.spendCategories['giftcard'] ?? 0).toString();
        _mileValueController.text = profile.mileValueKRW.toString();
      });
    } catch (_) {
      // 저장된 선호값이 없어도 기본값 계산기는 그대로 사용할 수 있다.
    } finally {
      if (mounted) setState(() => _loadingProfile = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final monthlySpend = _parseInt(_monthlyController.text) ?? 0;
    final giftcardSpend = _parseInt(_giftcardController.text) ?? 0;
    final mileValue = _parseInt(_mileValueController.text) ?? 15;

    return _RadarSheetFrame(
      title: '카드 손익 계산기',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.item.title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.normal,
              color: Colors.black,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '월 소비 기준으로 예상 마일, 연 가치, 연회비 차감 순가치를 비교합니다.',
            style: TextStyle(
              color: Color(0xFF64748B),
              height: 1.35,
              fontWeight: FontWeight.normal,
            ),
          ),
          if (_loadingProfile) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(minHeight: 2),
          ],
          const SizedBox(height: 14),
          const Text(
            '선호 항공사',
            style: TextStyle(fontWeight: FontWeight.normal),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: ['대한항공', '아시아나', 'LCC/외항사', '상관없음'].map((airline) {
              final selected = _airline == airline;
              return ChoiceChip(
                label: Text(airline),
                selected: selected,
                selectedColor: const Color(0xFFE6FFFA),
                checkmarkColor: const Color(0xFF0F766E),
                labelStyle: TextStyle(
                  color: selected ? const Color(0xFF0F766E) : Colors.black,
                  fontWeight: FontWeight.normal,
                ),
                onSelected: (_) => setState(() => _airline = airline),
              );
            }).toList(),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _RadarSheetTextField(
                  controller: _monthlyController,
                  label: '월 사용액',
                  hint: '1000000',
                  suffix: '원',
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _RadarSheetTextField(
                  controller: _giftcardController,
                  label: '상테크 금액',
                  hint: '0',
                  suffix: '원',
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _RadarSheetTextField(
            controller: _mileValueController,
            label: '1마일 가치',
            hint: '15',
            suffix: '원',
            keyboardType: TextInputType.number,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            value: _usesOverseas,
            contentPadding: EdgeInsets.zero,
            title: const Text(
              '해외/여행 소비 반영',
              style: TextStyle(fontWeight: FontWeight.normal),
            ),
            onChanged: (value) => setState(() => _usesOverseas = value),
          ),
          SwitchListTile(
            value: _wantsLounge,
            contentPadding: EdgeInsets.zero,
            title: const Text(
              '라운지 혜택 선호',
              style: TextStyle(fontWeight: FontWeight.normal),
            ),
            onChanged: (value) => setState(() => _wantsLounge = value),
          ),
          const SizedBox(height: 10),
          StreamBuilder<List<CatalogCardProduct>>(
            stream: _service.watchProducts(),
            initialData: _service.peekProducts(),
            builder: (context, snapshot) {
              final products = snapshot.data ?? const <CatalogCardProduct>[];
              if (products.isEmpty &&
                  snapshot.connectionState == ConnectionState.waiting) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                );
              }
              if (products.isEmpty) {
                return _RadarCardCalculatorEmptyState(
                  message: snapshot.hasError
                      ? '카드 DB를 불러오지 못했습니다.'
                      : '비교할 카드 데이터가 아직 없습니다.',
                  onOpenHub: widget.onOpenHub,
                );
              }
              final results = _buildRadarCardCalculatorResults(
                products: products,
                monthlySpendKRW: monthlySpend,
                giftcardSpendKRW: giftcardSpend,
                mileValueKRW: mileValue <= 0 ? 15 : mileValue,
                preferredAirline: _airline,
                usesOverseas: _usesOverseas,
                wantsLounge: _wantsLounge,
              );
              if (results.isEmpty) {
                return _RadarCardCalculatorEmptyState(
                  message: '조건에 맞는 카드 계산 결과가 없습니다.',
                  onOpenHub: widget.onOpenHub,
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _RadarCardCalculatorTopSummary(result: results.first),
                  const SizedBox(height: 10),
                  for (final result in results.take(6)) ...[
                    _RadarCardCalculatorTile(
                      result: result,
                      onOpenCard: () => widget.onOpenCard(result.product),
                    ),
                    const SizedBox(height: 8),
                  ],
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: widget.onOpenHub,
                      icon: const Icon(Icons.compare_arrows_outlined),
                      label: const Text('카드 허브에서 비교'),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _RadarCardCalculatorTopSummary extends StatelessWidget {
  final _RadarCardCalculatorResult result;

  const _RadarCardCalculatorTopSummary({required this.result});

  @override
  Widget build(BuildContext context) {
    final won = NumberFormat('#,###');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF0FDFA),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF99F6E4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '현재 조건 대표 카드',
            style: TextStyle(fontWeight: FontWeight.normal),
          ),
          const SizedBox(height: 8),
          Text(
            result.product.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 17, color: Colors.black),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _RadarCardMiniMetric(
                  label: '연 순가치',
                  value: result.estimatedAnnualNetValueKRW == null
                      ? '검증 필요'
                      : '${won.format(result.estimatedAnnualNetValueKRW)}원',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _RadarCardMiniMetric(
                  label: '월 예상',
                  value: result.estimatedMonthlyMiles == null
                      ? '검증 필요'
                      : '${won.format(result.estimatedMonthlyMiles)}마일',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RadarCardCalculatorTile extends StatelessWidget {
  final _RadarCardCalculatorResult result;
  final VoidCallback onOpenCard;

  const _RadarCardCalculatorTile({
    required this.result,
    required this.onOpenCard,
  });

  @override
  Widget build(BuildContext context) {
    final won = NumberFormat('#,###');
    final product = result.product;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      product.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        color: Colors.black,
                        fontWeight: FontWeight.normal,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      product.issuerName,
                      style: const TextStyle(
                        color: Color(0xFF64748B),
                        fontSize: 12,
                        fontWeight: FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: onOpenCard,
                child: const Text('상세'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _RadarMetricChip(
                text: result.perMileKRW == null
                    ? '적립률 검증 필요'
                    : '${won.format(result.perMileKRW)}원/마일',
              ),
              _RadarMetricChip(
                text: result.annualFeeKRW == null
                    ? '연회비 검증 필요'
                    : '연회비 ${won.format(result.annualFeeKRW)}원',
              ),
              if (result.airlineMatch) const _RadarMetricChip(text: '항공사 일치'),
            ],
          ),
          const SizedBox(height: 10),
          _RadarResultRow(
            label: '예상 월 마일',
            value: result.estimatedMonthlyMiles == null
                ? '검증 필요'
                : '${won.format(result.estimatedMonthlyMiles)}마일',
          ),
          _RadarResultRow(
            label: '연 마일 가치',
            value: result.estimatedAnnualValueKRW == null
                ? '검증 필요'
                : '${won.format(result.estimatedAnnualValueKRW)}원',
          ),
          _RadarResultRow(
            label: '연 순가치',
            value: result.estimatedAnnualNetValueKRW == null
                ? '검증 필요'
                : '${won.format(result.estimatedAnnualNetValueKRW)}원',
            color: (result.estimatedAnnualNetValueKRW ?? 0) >= 0
                ? const Color(0xFF047857)
                : const Color(0xFFB91C1C),
          ),
          _RadarResultRow(
            label: '손익분기 월 사용액',
            value: result.breakEvenMonthlySpendKRW == null
                ? '검증 필요'
                : '${won.format(result.breakEvenMonthlySpendKRW)}원',
          ),
        ],
      ),
    );
  }
}

class _RadarCardMiniMetric extends StatelessWidget {
  final String label;
  final String value;

  const _RadarCardMiniMetric({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFCCFBF1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: Color(0xFF64748B),
              fontSize: 12,
              fontWeight: FontWeight.normal,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.black,
              fontWeight: FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }
}

class _RadarCardCalculatorEmptyState extends StatelessWidget {
  final String message;
  final VoidCallback onOpenHub;

  const _RadarCardCalculatorEmptyState({
    required this.message,
    required this.onOpenHub,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            message,
            style: const TextStyle(
              color: Color(0xFF475569),
              fontWeight: FontWeight.normal,
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: onOpenHub,
            icon: const Icon(Icons.credit_card_outlined),
            label: const Text('카드 허브 열기'),
          ),
        ],
      ),
    );
  }
}

class _RadarCardCalculatorResult {
  final CatalogCardProduct product;
  final int? perMileKRW;
  final int? annualFeeKRW;
  final int? estimatedMonthlyMiles;
  final int? estimatedAnnualValueKRW;
  final int? estimatedAnnualNetValueKRW;
  final int? breakEvenMonthlySpendKRW;
  final bool airlineMatch;
  final int sortScore;

  const _RadarCardCalculatorResult({
    required this.product,
    required this.perMileKRW,
    required this.annualFeeKRW,
    required this.estimatedMonthlyMiles,
    required this.estimatedAnnualValueKRW,
    required this.estimatedAnnualNetValueKRW,
    required this.breakEvenMonthlySpendKRW,
    required this.airlineMatch,
    required this.sortScore,
  });
}

List<_RadarCardCalculatorResult> _buildRadarCardCalculatorResults({
  required List<CatalogCardProduct> products,
  required int monthlySpendKRW,
  required int giftcardSpendKRW,
  required int mileValueKRW,
  required String preferredAirline,
  required bool usesOverseas,
  required bool wantsLounge,
}) {
  final safeMonthlySpend = monthlySpendKRW <= 0 ? 1000000 : monthlySpendKRW;
  final safeMileValue = mileValueKRW <= 0 ? 15 : mileValueKRW;
  final results =
      products.where((product) => product.status != 'hidden').map((product) {
    final perMile = _cardCalculatorPerMileKRW(product);
    final annualFee = _cardCalculatorAnnualFeeKRW(product);
    final monthlyMiles =
        perMile == null ? null : (safeMonthlySpend / perMile).round();
    final annualValue =
        monthlyMiles == null ? null : monthlyMiles * 12 * safeMileValue;
    final annualNet = annualValue == null || annualFee == null
        ? null
        : annualValue - annualFee;
    final breakEven = annualFee == null || perMile == null
        ? null
        : (annualFee * perMile / (12 * safeMileValue)).round();
    final searchable = product.searchableText;
    final airlineMatch = _cardCalculatorAirlineMatches(
      searchable,
      preferredAirline,
    );
    var sortScore = annualNet ?? annualValue ?? -100000000;
    if (airlineMatch) sortScore += 25000;
    if (usesOverseas && product.isTravelCard) sortScore += 12000;
    if (wantsLounge &&
        (product.loungeSummaryText.isNotEmpty || searchable.contains('라운지'))) {
      sortScore += 12000;
    }
    if (giftcardSpendKRW > 0 &&
        (searchable.contains('상품권') ||
            searchable.contains('상테크') ||
            searchable.contains('실적'))) {
      sortScore += 10000;
    }
    sortScore += product.likesCount * 120 + product.commentsCount * 250;
    sortScore += product.viewsCount.clamp(0, 5000).toInt();
    return _RadarCardCalculatorResult(
      product: product,
      perMileKRW: perMile,
      annualFeeKRW: annualFee,
      estimatedMonthlyMiles: monthlyMiles,
      estimatedAnnualValueKRW: annualValue,
      estimatedAnnualNetValueKRW: annualNet,
      breakEvenMonthlySpendKRW: breakEven,
      airlineMatch: airlineMatch,
      sortScore: sortScore,
    );
  }).toList();
  results.sort((a, b) {
    final aComplete = a.perMileKRW != null && a.annualFeeKRW != null;
    final bComplete = b.perMileKRW != null && b.annualFeeKRW != null;
    if (aComplete != bComplete) return aComplete ? -1 : 1;
    final scoreCompare = b.sortScore.compareTo(a.sortScore);
    if (scoreCompare != 0) return scoreCompare;
    return a.product.name.compareTo(b.product.name);
  });
  return results;
}

bool _cardCalculatorAirlineMatches(String searchable, String preferredAirline) {
  if (preferredAirline == '상관없음') return false;
  if (preferredAirline.contains('대한')) {
    return searchable.contains('대한') ||
        searchable.contains('skypass') ||
        searchable.contains('스카이패스');
  }
  if (preferredAirline.contains('아시아나')) {
    return searchable.contains('아시아나') || searchable.contains('asiana');
  }
  return searchable.contains('마일') || searchable.contains('mileage');
}

int? _cardCalculatorPerMileKRW(CatalogCardProduct product) {
  for (final value in [
    product.raw['mileRuleUsedPerMileKRW'],
    product.raw['creditPerMileKRW'],
    product.raw['checkPerMileKRW'],
    product.raw['perMileKRW'],
    product.raw['milePerKRW'],
  ]) {
    final parsed = _firstPositiveInt(value);
    if (parsed != null) return parsed;
  }
  final haystack = [
    product.rewardProgram,
    product.detailSummary,
    ...product.primaryBenefits.map(displayValue),
  ].whereType<String>().join(' ');
  final match = RegExp(r'([0-9,]+)\s*원당\s*([0-9,]+)\s*마일').firstMatch(haystack);
  if (match != null) {
    final krw = int.tryParse(match.group(1)!.replaceAll(',', '')) ?? 0;
    final miles = int.tryParse(match.group(2)!.replaceAll(',', '')) ?? 0;
    if (krw > 0 && miles > 0) return (krw / miles).round();
  }
  return null;
}

int? _cardCalculatorAnnualFeeKRW(CatalogCardProduct product) {
  for (final value in [
    product.annualFee['amountKRW'],
    product.annualFee['domesticKRW'],
    product.annualFee['overseasKRW'],
    product.annualFee['localKRW'],
    product.annualFee['summary'],
    product.annualFee['domestic'],
    product.annualFee['overseas'],
    product.raw['annualFeeKRW'],
  ]) {
    final parsed = _firstPositiveInt(value);
    if (parsed != null) return parsed;
  }
  return _firstPositiveInt(product.annualFee);
}

int? _firstPositiveInt(dynamic value) {
  if (value is num && value > 0) return value.round();
  if (value is String) {
    final normalized = value.replaceAll('만원', '0000');
    final match = RegExp(r'([0-9][0-9,]*)').firstMatch(normalized);
    if (match == null) return null;
    final parsed = int.tryParse(match.group(1)!.replaceAll(',', ''));
    return parsed != null && parsed > 0 ? parsed : null;
  }
  if (value is Map) {
    for (final entry in value.values) {
      final parsed = _firstPositiveInt(entry);
      if (parsed != null) return parsed;
    }
  }
  if (value is Iterable) {
    for (final entry in value) {
      final parsed = _firstPositiveInt(entry);
      if (parsed != null) return parsed;
    }
  }
  return null;
}

class _RadarValueCalculatorSheet extends StatefulWidget {
  final RadarItem item;
  final double? averageCostPerMile;

  const _RadarValueCalculatorSheet({
    required this.item,
    required this.averageCostPerMile,
  });

  @override
  State<_RadarValueCalculatorSheet> createState() =>
      _RadarValueCalculatorSheetState();
}

class _RadarValueCalculatorSheetState
    extends State<_RadarValueCalculatorSheet> {
  late final TextEditingController _cashController;
  late final TextEditingController _milesController;
  late final TextEditingController _taxController;
  late final TextEditingController _costController;

  @override
  void initState() {
    super.initState();
    _cashController = TextEditingController(
      text: (widget.item.cashValue ?? widget.item.price)?.toString() ?? '',
    );
    _milesController = TextEditingController(
      text: widget.item.miles?.toString() ?? '',
    );
    _taxController = TextEditingController();
    _costController = TextEditingController(
      text: (widget.averageCostPerMile ?? widget.item.costPerMile ?? 10)
          .toStringAsFixed(1),
    );
  }

  @override
  void dispose() {
    _cashController.dispose();
    _milesController.dispose();
    _taxController.dispose();
    _costController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cash = _parseInt(_cashController.text) ?? 0;
    final miles = _parseInt(_milesController.text) ?? 0;
    final taxes = _parseInt(_taxController.text) ?? 0;
    final cost = _parseDouble(_costController.text) ?? 0;
    final valuePerMile = miles > 0 ? (cash - taxes) / miles : null;
    final mileOutlay = miles > 0 ? (miles * cost + taxes).round() : null;
    final difference = mileOutlay == null ? null : cash - mileOutlay;

    return _RadarSheetFrame(
      title: '발권 가치 계산기',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.item.title.isNotEmpty) ...[
            Text(
              widget.item.title,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.normal,
                color: Colors.black,
              ),
            ),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              Expanded(
                child: _RadarSheetTextField(
                  controller: _cashController,
                  label: '현금가',
                  hint: '1500000',
                  suffix: '원',
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _RadarSheetTextField(
                  controller: _milesController,
                  label: '필요 마일',
                  hint: '62500',
                  suffix: '마일',
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _RadarSheetTextField(
                  controller: _taxController,
                  label: '유류세/세금',
                  hint: '180000',
                  suffix: '원',
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _RadarSheetTextField(
                  controller: _costController,
                  label: '내 원가',
                  hint: '10.0',
                  suffix: '원/마일',
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _RadarCalculatorResult(
            valuePerMile: valuePerMile,
            mileOutlay: mileOutlay,
            difference: difference,
          ),
        ],
      ),
    );
  }
}

class _RadarCalculatorResult extends StatelessWidget {
  final double? valuePerMile;
  final int? mileOutlay;
  final int? difference;

  const _RadarCalculatorResult({
    required this.valuePerMile,
    required this.mileOutlay,
    required this.difference,
  });

  @override
  Widget build(BuildContext context) {
    final formatter = NumberFormat('#,###');
    final isBetter = (difference ?? 0) > 0;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '계산 결과',
            style: TextStyle(fontWeight: FontWeight.normal, fontSize: 15),
          ),
          const SizedBox(height: 10),
          _RadarResultRow(
            label: '발권 가치',
            value: valuePerMile == null
                ? '-'
                : '${valuePerMile!.toStringAsFixed(1)}원/마일',
          ),
          _RadarResultRow(
            label: '마일 사용 원가',
            value:
                mileOutlay == null ? '-' : '${formatter.format(mileOutlay)}원',
          ),
          _RadarResultRow(
            label: isBetter ? '현금가 대비 이득' : '현금가 대비 초과',
            value: difference == null
                ? '-'
                : '${formatter.format(difference!.abs())}원',
            color: isBetter ? const Color(0xFF047857) : const Color(0xFFB91C1C),
          ),
        ],
      ),
    );
  }
}

class _RadarResultRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;

  const _RadarResultRow({
    required this.label,
    required this.value,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                color: Color(0xFF64748B),
                fontWeight: FontWeight.normal,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              color: color ?? Colors.black,
              fontWeight: FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }
}

class _RadarShareSheet extends StatefulWidget {
  final RadarItem item;

  const _RadarShareSheet({required this.item});

  @override
  State<_RadarShareSheet> createState() => _RadarShareSheetState();
}

class _RadarShareSheetState extends State<_RadarShareSheet> {
  final GlobalKey _captureKey = GlobalKey();
  bool _isSharing = false;

  @override
  Widget build(BuildContext context) {
    return _RadarSheetFrame(
      title: '공유 카드',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: RepaintBoundary(
              key: _captureKey,
              child: _RadarShareCard(item: widget.item),
            ),
          ),
          const SizedBox(height: 14),
          ElevatedButton.icon(
            onPressed: _isSharing ? null : _share,
            icon: _isSharing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.ios_share),
            label: Text(_isSharing ? '공유 준비 중' : '이미지와 텍스트 공유'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _share() async {
    setState(() => _isSharing = true);
    try {
      final boundary = _captureKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = byteData?.buffer.asUint8List();
      if (bytes == null) return;

      final dir = await getTemporaryDirectory();
      final fileName =
          'milecatch_radar_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.png';
      final file =
          await File('${dir.path}/$fileName').writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(
        ShareParams(
          text: widget.item.shareText,
          files: [XFile(file.path)],
        ),
      );
    } catch (_) {
      Fluttertoast.showToast(msg: '공유 카드를 만들지 못했습니다.');
    } finally {
      if (mounted) setState(() => _isSharing = false);
    }
  }
}

class _RadarShareCard extends StatelessWidget {
  final RadarItem item;

  const _RadarShareCard({required this.item});

  @override
  Widget build(BuildContext context) {
    final formatter = NumberFormat('#,###');
    return Container(
      width: 320,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(_radarIcon(item.itemType), color: Colors.black, size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  item.typeLabel,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF334155),
                    fontWeight: FontWeight.normal,
                  ),
                ),
              ),
              const Text(
                'MileCatch',
                style: TextStyle(
                  fontSize: 12,
                  color: Color(0xFF64748B),
                  fontWeight: FontWeight.normal,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            item.title,
            style: const TextStyle(
              fontSize: 22,
              height: 1.12,
              color: Colors.black,
              fontWeight: FontWeight.normal,
            ),
          ),
          if (item.subtitle.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              item.subtitle,
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF475569),
                fontWeight: FontWeight.normal,
              ),
            ),
          ],
          const SizedBox(height: 16),
          _RadarShareLine(label: '노선', value: item.route),
          _RadarShareLine(label: '일정', value: item.dateRange),
          if (item.miles != null)
            _RadarShareLine(
              label: '필요 마일',
              value: '${formatter.format(item.miles)}마일',
            ),
          if (item.price != null)
            _RadarShareLine(
              label: '가격',
              value: '${formatter.format(item.price)}원',
            ),
          if (item.cashValue != null)
            _RadarShareLine(
              label: '현금가',
              value: '${formatter.format(item.cashValue)}원',
            ),
          if (item.costPerMile != null)
            _RadarShareLine(
              label: '기준 원가',
              value: '${item.costPerMile!.toStringAsFixed(1)}원/마일',
            ),
          const SizedBox(height: 12),
          Text(
            item.reason,
            style: const TextStyle(
              fontSize: 12,
              height: 1.28,
              color: Color(0xFF334155),
              fontWeight: FontWeight.normal,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '출처 ${item.source} · 갱신 ${item.updatedAtLabel}',
            style: const TextStyle(
              fontSize: 10,
              color: Color(0xFF94A3B8),
              fontWeight: FontWeight.normal,
            ),
          ),
        ],
      ),
    );
  }
}

class _RadarShareLine extends StatelessWidget {
  final String label;
  final String value;

  const _RadarShareLine({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    if (value.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 11,
                color: Color(0xFF64748B),
                fontWeight: FontWeight.normal,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 12,
                color: Colors.black,
                fontWeight: FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RadarSheetFrame extends StatelessWidget {
  final String title;
  final Widget child;

  const _RadarSheetFrame({
    required this.title,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.9,
        ),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 46,
                    height: 5,
                    decoration: BoxDecoration(
                      color: const Color(0xFFD1D5DB),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.normal,
                    color: Colors.black,
                  ),
                ),
                const SizedBox(height: 16),
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RadarSheetTextField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final String hint;
  final String? suffix;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;

  const _RadarSheetTextField({
    required this.controller,
    required this.label,
    required this.hint,
    this.suffix,
    this.keyboardType,
    this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      onChanged: onChanged,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixText: suffix,
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.black, width: 1.4),
        ),
      ),
    );
  }
}

IconData _radarIcon(String itemType) {
  switch (itemType) {
    case RadarItemType.mileageSeat:
      return Icons.airline_seat_recline_extra;
    case RadarItemType.cancelAlert:
      return Icons.notifications_active_outlined;
    case RadarItemType.flightDeal:
      return Icons.flight_takeoff;
    case RadarItemType.giftcard:
      return Icons.card_giftcard;
    case RadarItemType.valueCalculator:
      return Icons.calculate_outlined;
    case RadarItemType.cardCalculator:
      return Icons.credit_score_outlined;
    case RadarItemType.benefitNews:
    default:
      return Icons.newspaper_outlined;
  }
}

Color _radarAccentColor(String itemType) {
  switch (itemType) {
    case RadarItemType.flightDeal:
      return const Color(0xFF2563EB);
    case RadarItemType.giftcard:
      return const Color(0xFFB45309);
    case RadarItemType.cancelAlert:
    case RadarItemType.mileageSeat:
      return const Color(0xFFDC2626);
    case RadarItemType.valueCalculator:
      return const Color(0xFF047857);
    case RadarItemType.cardCalculator:
      return const Color(0xFF0F766E);
    case RadarItemType.benefitNews:
    default:
      return const Color(0xFF475569);
  }
}

List<String> _commaList(String value, {required List<String> fallback}) {
  final list = value
      .split(',')
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList();
  return list.isEmpty ? fallback : list;
}

int? _parseInt(String value) {
  final normalized = value.replaceAll(',', '').trim();
  if (normalized.isEmpty) return null;
  return int.tryParse(normalized);
}

double? _parseDouble(String value) {
  final normalized = value.replaceAll(',', '').trim();
  if (normalized.isEmpty) return null;
  return double.tryParse(normalized);
}

class _QuickActionsSection extends StatelessWidget {
  final List<_QuickAction> actions;

  const _QuickActionsSection({required this.actions});

  @override
  Widget build(BuildContext context) {
    return _SectionShell(
      title: '빠른 실행',
      icon: Icons.bolt_outlined,
      child: SizedBox(
        height: 82,
        child: ListView.separated(
          key: const PageStorageKey<String>('guide-quick-actions-reel'),
          scrollDirection: Axis.horizontal,
          itemCount: actions.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            final action = actions[index];
            return InkWell(
              onTap: action.onTap,
              borderRadius: BorderRadius.circular(14),
              child: Container(
                width: 78,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x0F000000),
                      blurRadius: 10,
                      offset: Offset(0, 3),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    action.assetIcon == null
                        ? Container(
                            width: 34,
                            height: 34,
                            decoration: const BoxDecoration(
                              color: Color(0xFFF5F1EC),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              action.icon,
                              color: const Color(0xFF74512D),
                              size: 19,
                            ),
                          )
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.asset(
                              action.assetIcon!,
                              width: 34,
                              height: 34,
                              fit: BoxFit.cover,
                            ),
                          ),
                    const SizedBox(height: 6),
                    Text(
                      action.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.normal,
                        color: Color(0xFF1D1D1F),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

const List<String> _giftcardRateDefaultGiftcardIds = [
  'lotte',
  'shinsegae',
  'hyundai',
  'galleria',
];

const Map<String, String> _giftcardRateDefaultNames = {
  'lotte': '롯데상품권',
  'shinsegae': '신세계상품권',
  'hyundai': '현대상품권',
  'galleria': '갤러리아상품권',
};

const double _giftcardRateNameColumnWidth = 76;
const double _giftcardRateBranchColumnWidth = 84;
const double _giftcardRateColumnWidthStep = 8;
const double _giftcardRateColumnWidthMinDelta = -16;
const double _giftcardRateColumnWidthMaxDelta = 56;

String _compactGiftcardRateName(String name) {
  return name.replaceAll('상품권', '').trim();
}

class _GiftcardRateTableSection extends StatefulWidget {
  const _GiftcardRateTableSection();

  @override
  State<_GiftcardRateTableSection> createState() =>
      _GiftcardRateTableSectionState();
}

class _GiftcardRateTableSectionState extends State<_GiftcardRateTableSection> {
  static const Duration _refreshTtl = Duration(minutes: 2);
  static final Map<String, _GiftcardRateTableData> _cacheByUserKey = {};
  static final Map<String, Future<_GiftcardRateTableData>> _inFlightByUserKey =
      {};

  final GlobalKey _captureKey = GlobalKey();
  late Future<_GiftcardRateTableData> _future;
  bool _isExporting = false;
  bool _isRefreshing = false;
  double _tableColumnWidthDelta = 0;

  bool get _canShrinkTable =>
      _tableColumnWidthDelta > _giftcardRateColumnWidthMinDelta;

  bool get _canExpandTable =>
      _tableColumnWidthDelta < _giftcardRateColumnWidthMaxDelta;

  void _shrinkTableColumns() {
    if (!_canShrinkTable) return;
    setState(() {
      _tableColumnWidthDelta =
          (_tableColumnWidthDelta - _giftcardRateColumnWidthStep)
              .clamp(_giftcardRateColumnWidthMinDelta,
                  _giftcardRateColumnWidthMaxDelta)
              .toDouble();
    });
  }

  void _expandTableColumns() {
    if (!_canExpandTable) return;
    setState(() {
      _tableColumnWidthDelta =
          (_tableColumnWidthDelta + _giftcardRateColumnWidthStep)
              .clamp(_giftcardRateColumnWidthMinDelta,
                  _giftcardRateColumnWidthMaxDelta)
              .toDouble();
    });
  }

  @override
  void initState() {
    super.initState();
    _future = _loadTableData();
  }

  Future<void> _refreshRates() async {
    if (_isRefreshing) return;
    final future = _loadTableData(force: true);
    setState(() {
      _isRefreshing = true;
      _future = future;
    });
    try {
      await future;
    } finally {
      if (mounted) {
        setState(() {
          _isRefreshing = false;
        });
      }
    }
  }

  Future<_GiftcardRateTableData> _loadTableData({bool force = false}) async {
    final userKey = FirebaseAuth.instance.currentUser?.uid ?? 'guest';
    if (!force) {
      final cached = _cacheByUserKey[userKey];
      if (cached != null) {
        if (_needsRefresh(cached)) {
          _refreshTableDataInBackground(userKey);
        }
        return cached;
      }

      final diskCache = await _UsefulInfoPersistentCache.loadRateTable(userKey);
      if (diskCache != null) {
        final cachedData = diskCache.data;
        _cacheByUserKey[userKey] = cachedData;
        if (_needsRefresh(cachedData)) {
          _refreshTableDataInBackground(userKey);
        }
        return cachedData;
      }
    }

    return _fetchAndCacheTableData(userKey);
  }

  bool _needsRefresh(_GiftcardRateTableData data) {
    return DateTime.now().difference(data.fetchedAt) >= _refreshTtl;
  }

  Future<_GiftcardRateTableData> _fetchAndCacheTableData(String userKey) {
    final inFlight = _inFlightByUserKey[userKey];
    if (inFlight != null) return inFlight;

    final future = _fetchTableData().then((data) {
      _cacheByUserKey[userKey] = data;
      unawaited(_UsefulInfoPersistentCache.saveRateTable(userKey, data));
      return data;
    });
    _inFlightByUserKey[userKey] = future;
    future.whenComplete(() {
      if (identical(_inFlightByUserKey[userKey], future)) {
        _inFlightByUserKey.remove(userKey);
      }
    });
    return future;
  }

  void _refreshTableDataInBackground(String userKey) {
    if (_inFlightByUserKey[userKey] != null) return;
    unawaited(
      _fetchAndCacheTableData(userKey).then((data) {
        if (!mounted || _isRefreshing) return;
        setState(() {
          _future = Future.value(data);
        });
      }).catchError((_) {}),
    );
  }

  Future<_GiftcardRateTableData> _fetchTableData() async {
    final firestore = FirebaseFirestore.instance;
    final user = FirebaseAuth.instance.currentUser;
    final branchesSnap = await firestore.collection('branches').get();
    final giftsSnap = await firestore.collection('giftcards').get();
    final Map<String, Map<String, dynamic>> branchesById = {
      for (final doc in branchesSnap.docs) doc.id: doc.data(),
    };
    final Map<String, String> giftNames = {
      ..._giftcardRateDefaultNames,
      for (final doc in giftsSnap.docs)
        doc.id: (doc.data()['name'] as String?) ??
            _giftcardRateDefaultNames[doc.id] ??
            doc.id,
    };
    final Set<String> knownGiftcardIds = giftNames.keys.toSet();

    final List<String> configuredBranchIds = [];
    final List<String> configuredGiftcardIds = [];
    if (user != null) {
      try {
        final config = await firestore
            .collection('users')
            .doc(user.uid)
            .collection('giftcard_meta')
            .doc('order')
            .get();
        final raw = config.data()?['branchIds'];
        if (raw is List) {
          configuredBranchIds.addAll(
            raw
                .map((e) => e.toString())
                .where((id) => id.isNotEmpty && branchesById.containsKey(id)),
          );
        }
        final giftRaw = config.data()?['giftcardIds'];
        if (giftRaw is List) {
          configuredGiftcardIds.addAll(
            giftRaw
                .map((e) => e.toString())
                .where((id) => id.isNotEmpty && knownGiftcardIds.contains(id)),
          );
        }
      } catch (_) {
        // 사용자 설정 로드 실패 시 기본값으로 진행합니다.
      }
    }

    final List<String> branchIds = configuredBranchIds.take(3).toList();
    if (branchIds.length < 3) {
      final defaults = await _loadDefaultBranchIds(branchesSnap.docs);
      for (final id in defaults) {
        if (branchIds.length >= 3) break;
        if (!branchIds.contains(id)) branchIds.add(id);
      }
    }

    final List<String> giftcardIds = configuredGiftcardIds.take(6).toList();
    if (giftcardIds.length < 3) {
      giftcardIds
        ..clear()
        ..addAll(
          _giftcardRateDefaultGiftcardIds
              .where((id) => knownGiftcardIds.contains(id))
              .take(6),
        );
    }

    final Map<String, Map<String, _GiftcardRateCell>> cells = {};
    for (final giftcardId in giftcardIds) {
      cells[giftcardId] = {};
    }

    for (final branchId in branchIds) {
      for (final giftcardId in giftcardIds) {
        final doc = await firestore
            .collection('branches')
            .doc(branchId)
            .collection('giftcardRates_current')
            .doc(giftcardId)
            .get();
        if (!doc.exists) continue;
        final data = doc.data();
        if (data == null) continue;
        cells[giftcardId]![branchId] = _GiftcardRateCell.fromMap(data);
      }
    }

    return _GiftcardRateTableData(
      branches: [
        for (final id in branchIds)
          _GiftcardRateBranch(
            id: id,
            name: (branchesById[id]?['name'] as String?) ?? id,
          ),
      ],
      giftcardIds: giftcardIds,
      giftcardNames: giftNames,
      cells: cells,
      fetchedAt: DateTime.now(),
    );
  }

  Future<List<String>> _loadDefaultBranchIds(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> branchDocs,
  ) async {
    final List<_GiftcardRateDefaultBranchCandidate> candidates = [];
    for (final branchDoc in branchDocs) {
      final rateDoc = await branchDoc.reference
          .collection('giftcardRates_current')
          .doc('lotte')
          .get();
      final data = rateDoc.data();
      final num? sellPrice = data?['sellPrice_general'] as num?;
      if (sellPrice == null) continue;
      candidates.add(
        _GiftcardRateDefaultBranchCandidate(
          branchId: branchDoc.id,
          branchName: (branchDoc.data()['name'] as String?) ?? branchDoc.id,
          sellPrice: sellPrice.toDouble(),
          sellFeeRate:
              (data?['sellFeeRate_general'] as num?)?.toDouble() ?? 999,
        ),
      );
    }

    candidates.sort((a, b) {
      final price = b.sellPrice.compareTo(a.sellPrice);
      if (price != 0) return price;
      final fee = a.sellFeeRate.compareTo(b.sellFeeRate);
      if (fee != 0) return fee;
      return a.branchName.compareTo(b.branchName);
    });
    return candidates.take(3).map((e) => e.branchId).toList();
  }

  Future<bool> _canEdit() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return false;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .get();
      final data = doc.data();
      final roles = data?['roles'];
      if (roles is List && roles.map((e) => e.toString()).contains('admin')) {
        return true;
      }
      final grade = (data?['grade'] ?? '').toString();
      final displayGrade = (data?['displayGrade'] ?? '').toString();
      return grade == '비즈니스' ||
          grade == '퍼스트' ||
          displayGrade.startsWith('비즈니스') ||
          displayGrade.startsWith('퍼스트');
    } catch (_) {
      return false;
    }
  }

  Future<void> _openEditScreen() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      Fluttertoast.showToast(msg: '로그인이 필요합니다.');
      return;
    }
    final allowed = await _canEdit();
    if (!allowed) {
      Fluttertoast.showToast(msg: '비즈니스 레벨 이상부터 편집할 수 있습니다.');
      return;
    }

    if (!mounted) return;
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => const GiftcardRateOrderEditScreen(),
      ),
    );
    if (changed == true) _refreshRates();
  }

  Future<Uint8List?> _captureImageBytes() async {
    final boundary = _captureKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final image = await boundary.toImage(pixelRatio: 3);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData?.buffer.asUint8List();
  }

  Future<File> _writeTempImage(Uint8List bytes) async {
    final dir = await getTemporaryDirectory();
    final fileName =
        'giftcard_rates_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.png';
    final file = File('${dir.path}/$fileName');
    return file.writeAsBytes(bytes, flush: true);
  }

  Future<void> _shareImage() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final bytes = await _captureImageBytes();
      if (bytes == null) {
        Fluttertoast.showToast(msg: '이미지를 만들지 못했습니다.');
        return;
      }
      final file = await _writeTempImage(bytes);
      await SharePlus.instance.share(
        ShareParams(
          text: '마일캐치 상품권 시세',
          files: [XFile(file.path)],
        ),
      );
    } catch (_) {
      Fluttertoast.showToast(msg: '공유 중 오류가 발생했습니다.');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _downloadImage() async {
    if (_isExporting) return;
    setState(() => _isExporting = true);
    try {
      final bytes = await _captureImageBytes();
      if (bytes == null) {
        Fluttertoast.showToast(msg: '이미지를 만들지 못했습니다.');
        return;
      }
      final fileName =
          'giftcard_rates_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.png';
      String? path;
      try {
        path = await FilePicker.platform.saveFile(
          dialogTitle: '상품권 시세 이미지 저장',
          fileName: fileName,
          type: FileType.image,
          bytes: bytes,
        );
      } catch (_) {
        final dir = await getApplicationDocumentsDirectory();
        final file = await File('${dir.path}/$fileName')
            .writeAsBytes(bytes, flush: true);
        path = file.path;
      }
      if (path != null) {
        Fluttertoast.showToast(msg: '상품권 시세 이미지를 저장했습니다.');
      }
    } catch (_) {
      Fluttertoast.showToast(msg: '다운로드 중 오류가 발생했습니다.');
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _SectionShell(
      title: '상품권 시세',
      icon: Icons.card_giftcard_outlined,
      showHeader: false,
      child: FutureBuilder<_GiftcardRateTableData>(
        future: _future,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            if (snapshot.hasError) {
              return _GiftcardRateTableFrame(
                child: _GiftcardRateEmptyState(
                  text: '상품권 시세를 불러오지 못했습니다.',
                  onRefresh: _refreshRates,
                ),
              );
            }
            return const _GiftcardRateTableFrame(
              child: SizedBox(
                height: 168,
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              ),
            );
          }

          final data = snapshot.data!;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RepaintBoundary(
                key: _captureKey,
                child: _GiftcardRateTableFrame(
                  child: _GiftcardRateTable(
                    data: data,
                    columnWidthDelta: _tableColumnWidthDelta,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  _GiftcardRateActionButton(
                    icon: Icons.refresh,
                    tooltip: '새로고침',
                    loading: _isRefreshing,
                    onTap: _isRefreshing ? null : _refreshRates,
                  ),
                  const SizedBox(width: 8),
                  _GiftcardRateActionButton(
                    icon: Icons.tune,
                    tooltip: '편집',
                    onTap: _openEditScreen,
                  ),
                  Expanded(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _GiftcardRateActionButton(
                          icon: Icons.add,
                          tooltip: '표 넓히기',
                          onTap: _canExpandTable ? _expandTableColumns : null,
                        ),
                        const SizedBox(width: 8),
                        _GiftcardRateActionButton(
                          icon: Icons.remove,
                          tooltip: '표 줄이기',
                          onTap: _canShrinkTable ? _shrinkTableColumns : null,
                        ),
                      ],
                    ),
                  ),
                  _GiftcardRateActionButton(
                    icon: Icons.ios_share,
                    tooltip: '공유',
                    onTap: _isExporting ? null : _shareImage,
                  ),
                  const SizedBox(width: 8),
                  _GiftcardRateActionButton(
                    icon: Icons.download_outlined,
                    tooltip: '다운로드',
                    onTap: _isExporting ? null : _downloadImage,
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _GiftcardRateTableFrame extends StatelessWidget {
  final Widget child;

  const _GiftcardRateTableFrame({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0D000000),
            blurRadius: 12,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: child,
    );
  }
}

class _GiftcardRateTable extends StatelessWidget {
  final _GiftcardRateTableData data;
  final double columnWidthDelta;

  const _GiftcardRateTable({
    required this.data,
    required this.columnWidthDelta,
  });

  @override
  Widget build(BuildContext context) {
    final timestamp = DateFormat('yyyy.MM.dd HH:mm').format(data.fetchedAt);
    final nameColumnWidth = _giftcardRateNameColumnWidth + columnWidthDelta;
    final branchColumnWidth = _giftcardRateBranchColumnWidth + columnWidthDelta;
    final tableWidth =
        nameColumnWidth + (data.branches.length * branchColumnWidth);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '상품권 시세',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.normal,
                  color: Color(0xFF1D1D1F),
                ),
              ),
            ),
            Text(
              '$timestamp 기준',
              style: const TextStyle(fontSize: 9, color: Colors.black45),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: tableWidth.toDouble(),
            child: Column(
              children: [
                _GiftcardRateTableRow(
                  isHeader: true,
                  label: '상품권',
                  nameColumnWidth: nameColumnWidth,
                  branchColumnWidth: branchColumnWidth,
                  branchCells: [
                    for (final branch in data.branches) branch.name,
                  ],
                ),
                for (final giftcardId in data.giftcardIds)
                  _GiftcardRateTableRow(
                    label: _compactGiftcardRateName(
                      data.giftcardNames[giftcardId] ??
                          _giftcardRateDefaultNames[giftcardId] ??
                          giftcardId,
                    ),
                    nameColumnWidth: nameColumnWidth,
                    branchColumnWidth: branchColumnWidth,
                    branchCells: [
                      for (final branch in data.branches)
                        data.cells[giftcardId]?[branch.id]?.displayText ?? '-',
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _GiftcardRateTableRow extends StatelessWidget {
  final bool isHeader;
  final String label;
  final List<String> branchCells;
  final double nameColumnWidth;
  final double branchColumnWidth;

  const _GiftcardRateTableRow({
    this.isHeader = false,
    required this.label,
    required this.branchCells,
    required this.nameColumnWidth,
    required this.branchColumnWidth,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: isHeader ? const Color(0xFFF6F6F6) : Colors.white,
        border: Border(
          bottom: BorderSide(
            color: isHeader ? Colors.black12 : const Color(0xFFEAEAEA),
          ),
        ),
      ),
      child: Row(
        children: [
          _GiftcardRateTableCell(
            text: label,
            width: nameColumnWidth,
            isHeader: isHeader,
            alignLeft: true,
          ),
          for (final cell in branchCells)
            _GiftcardRateTableCell(
              text: cell,
              width: branchColumnWidth,
              isHeader: isHeader,
            ),
        ],
      ),
    );
  }
}

class _GiftcardRateTableCell extends StatelessWidget {
  final String text;
  final double width;
  final bool isHeader;
  final bool alignLeft;

  const _GiftcardRateTableCell({
    required this.text,
    required this.width,
    this.isHeader = false,
    this.alignLeft = false,
  });

  @override
  Widget build(BuildContext context) {
    final parts = text.split('\n');
    return Container(
      width: width,
      constraints: BoxConstraints(minHeight: isHeader ? 42 : 50),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      alignment: alignLeft ? Alignment.centerLeft : Alignment.center,
      decoration: const BoxDecoration(
        border: Border(
          right: BorderSide(color: Color(0xFFE6E6E6), width: 0.7),
        ),
      ),
      child: parts.length == 2 && !isHeader
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: alignLeft
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Text(
                  parts[0],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.normal,
                    color: Color(0xFF1D1D1F),
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  parts[1],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Colors.black54,
                    fontWeight: FontWeight.normal,
                  ),
                ),
              ],
            )
          : Text(
              text,
              maxLines: isHeader ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              textAlign: alignLeft ? TextAlign.left : TextAlign.center,
              style: TextStyle(
                fontSize: isHeader ? 12 : 13,
                height: 1.2,
                fontWeight: FontWeight.normal,
                color: const Color(0xFF1D1D1F),
              ),
            ),
    );
  }
}

class _GiftcardRateActionButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool loading;

  const _GiftcardRateActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: onTap == null ? const Color(0xFFF3F3F3) : Colors.white,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.black12),
          ),
          child: loading
              ? const Center(
                  child: SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(Colors.black),
                    ),
                  ),
                )
              : Icon(
                  icon,
                  size: 19,
                  color:
                      onTap == null ? Colors.black26 : const Color(0xFF1D1D1F),
                ),
        ),
      ),
    );
  }
}

class _GiftcardRateEmptyState extends StatelessWidget {
  final String text;
  final VoidCallback onRefresh;

  const _GiftcardRateEmptyState({
    required this.text,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 128,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, style: const TextStyle(color: Colors.black54)),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('다시 불러오기'),
              style: TextButton.styleFrom(foregroundColor: Colors.black),
            ),
          ],
        ),
      ),
    );
  }
}

class GiftcardRateOrderEditScreen extends StatefulWidget {
  const GiftcardRateOrderEditScreen({super.key});

  @override
  State<GiftcardRateOrderEditScreen> createState() =>
      _GiftcardRateOrderEditScreenState();
}

class _GiftcardRateOrderEditScreenState
    extends State<GiftcardRateOrderEditScreen> {
  late final PageController _pageController;
  bool _loading = true;
  bool _saving = false;
  int _pageIndex = 0;
  List<_GiftcardRateBranch> _branches = [];
  List<_GiftcardRateGiftcard> _giftcards = [];
  List<String> _selectedBranchIds = [];
  List<String> _selectedGiftcardIds = [];

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
    _load();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      setState(() => _loading = false);
      return;
    }
    final branchesSnap =
        await FirebaseFirestore.instance.collection('branches').get();
    final branches = branchesSnap.docs
        .map(
          (doc) => _GiftcardRateBranch(
            id: doc.id,
            name: (doc.data()['name'] as String?) ?? doc.id,
          ),
        )
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    final giftsSnap =
        await FirebaseFirestore.instance.collection('giftcards').get();
    final Map<String, _GiftcardRateGiftcard> giftById = {
      for (final entry in _giftcardRateDefaultNames.entries)
        entry.key: _GiftcardRateGiftcard(
          id: entry.key,
          name: entry.value,
          sortOrder: _giftcardRateDefaultGiftcardIds.indexOf(entry.key),
        ),
    };
    for (final doc in giftsSnap.docs) {
      final data = doc.data();
      giftById[doc.id] = _GiftcardRateGiftcard(
        id: doc.id,
        name: (data['name'] as String?) ??
            _giftcardRateDefaultNames[doc.id] ??
            doc.id,
        sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 999,
      );
    }
    final giftcards = giftById.values.toList()
      ..sort((a, b) {
        final order = a.sortOrder.compareTo(b.sortOrder);
        if (order != 0) return order;
        return a.name.compareTo(b.name);
      });

    final config = await FirebaseFirestore.instance
        .collection('users')
        .doc(user.uid)
        .collection('giftcard_meta')
        .doc('order')
        .get();
    final raw = config.data()?['branchIds'];
    final selected = raw is List
        ? raw
            .map((e) => e.toString())
            .where((id) => branches.any((branch) => branch.id == id))
            .take(3)
            .toList()
        : <String>[];
    final giftRaw = config.data()?['giftcardIds'];
    final selectedGifts = giftRaw is List
        ? giftRaw
            .map((e) => e.toString())
            .where((id) => giftcards.any((giftcard) => giftcard.id == id))
            .take(6)
            .toList()
        : _giftcardRateDefaultGiftcardIds
            .where((id) => giftcards.any((giftcard) => giftcard.id == id))
            .take(6)
            .toList();

    if (!mounted) return;
    setState(() {
      _branches = branches;
      _giftcards = giftcards;
      _selectedBranchIds = selected;
      _selectedGiftcardIds = selectedGifts;
      _loading = false;
    });
  }

  void _toggleBranch(String branchId) {
    setState(() {
      if (_selectedBranchIds.contains(branchId)) {
        _selectedBranchIds.remove(branchId);
      } else {
        if (_selectedBranchIds.length >= 3) {
          Fluttertoast.showToast(msg: '최대 3개 지점까지 선택할 수 있습니다.');
          return;
        }
        _selectedBranchIds.add(branchId);
      }
    });
  }

  void _moveBranch(String branchId, int delta) {
    final index = _selectedBranchIds.indexOf(branchId);
    final next = index + delta;
    if (index < 0 || next < 0 || next >= _selectedBranchIds.length) return;
    setState(() {
      final item = _selectedBranchIds.removeAt(index);
      _selectedBranchIds.insert(next, item);
    });
  }

  void _toggleGiftcard(String giftcardId) {
    setState(() {
      if (_selectedGiftcardIds.contains(giftcardId)) {
        if (_selectedGiftcardIds.length <= 3) {
          Fluttertoast.showToast(msg: '상품권은 최소 3개 이상 선택해야 합니다.');
          return;
        }
        _selectedGiftcardIds.remove(giftcardId);
      } else {
        if (_selectedGiftcardIds.length >= 6) {
          Fluttertoast.showToast(msg: '상품권은 최대 6개까지 선택할 수 있습니다.');
          return;
        }
        _selectedGiftcardIds.add(giftcardId);
      }
    });
  }

  void _moveGiftcard(String giftcardId, int delta) {
    final index = _selectedGiftcardIds.indexOf(giftcardId);
    final next = index + delta;
    if (index < 0 || next < 0 || next >= _selectedGiftcardIds.length) return;
    setState(() {
      final item = _selectedGiftcardIds.removeAt(index);
      _selectedGiftcardIds.insert(next, item);
    });
  }

  Future<void> _save() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    if (_selectedGiftcardIds.length < 3) {
      Fluttertoast.showToast(msg: '상품권은 최소 3개 이상 선택해야 합니다.');
      return;
    }
    setState(() => _saving = true);
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('giftcard_meta')
          .doc('order')
          .set({
        'branchIds': _selectedBranchIds,
        'giftcardIds': _selectedGiftcardIds,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedByUid': user.uid,
      }, SetOptions(merge: true));
      Fluttertoast.showToast(msg: '상품권 시세 설정을 저장했습니다.');
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      Fluttertoast.showToast(msg: '저장 중 오류가 발생했습니다.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _reset() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    setState(() => _saving = true);
    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('giftcard_meta')
          .doc('order')
          .delete();
      Fluttertoast.showToast(msg: '기본 지점 순서로 초기화했습니다.');
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      Fluttertoast.showToast(msg: '초기화 중 오류가 발생했습니다.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom;

    return Scaffold(
      backgroundColor: const Color(0xFFF6F6F6),
      appBar: AppBar(
        title: const Text('상품권 시세 편집'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        actions: [
          TextButton(
            onPressed: _saving ? null : _reset,
            child: const Text(
              '초기화',
              style: TextStyle(color: Colors.black),
            ),
          ),
          TextButton(
            onPressed: _saving ? null : _save,
            child: const Text(
              '저장',
              style: TextStyle(
                color: Colors.black,
                fontWeight: FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Container(
                    height: 42,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.black12),
                    ),
                    child: Row(
                      children: [
                        _GiftcardRateEditPagerButton(
                          label: '지점',
                          selected: _pageIndex == 0,
                          onTap: () => _pageController.animateToPage(
                            0,
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                          ),
                        ),
                        _GiftcardRateEditPagerButton(
                          label: '상품권',
                          selected: _pageIndex == 1,
                          onTap: () => _pageController.animateToPage(
                            1,
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: PageView(
                    controller: _pageController,
                    onPageChanged: (index) {
                      setState(() => _pageIndex = index);
                    },
                    children: [
                      ListView(
                        padding:
                            EdgeInsets.fromLTRB(16, 12, 16, 40 + bottomInset),
                        children: [
                          _GiftcardRateEditPanel(
                            title: '선택한 지점',
                            child: _selectedBranchIds.isEmpty
                                ? const Padding(
                                    padding: EdgeInsets.all(16),
                                    child: Text(
                                      '선택한 지점이 없으면 롯데상품권 기준 상위 3개 지점이 표시됩니다.',
                                      style: TextStyle(
                                        color: Colors.black54,
                                        fontSize: 13,
                                      ),
                                    ),
                                  )
                                : Column(
                                    children: [
                                      for (final branchId in _selectedBranchIds)
                                        _SelectedBranchTile(
                                          rank: _selectedBranchIds
                                                  .indexOf(branchId) +
                                              1,
                                          branch: _branches.firstWhere(
                                            (branch) => branch.id == branchId,
                                            orElse: () => _GiftcardRateBranch(
                                              id: branchId,
                                              name: branchId,
                                            ),
                                          ),
                                          onMoveUp: () =>
                                              _moveBranch(branchId, -1),
                                          onMoveDown: () =>
                                              _moveBranch(branchId, 1),
                                          onRemove: () =>
                                              _toggleBranch(branchId),
                                        ),
                                    ],
                                  ),
                          ),
                          const SizedBox(height: 14),
                          _GiftcardRateEditPanel(
                            title: '지점 선택',
                            child: Column(
                              children: [
                                for (final branch in _branches)
                                  _BranchSelectTile(
                                    branch: branch,
                                    selected:
                                        _selectedBranchIds.contains(branch.id),
                                    onTap: () => _toggleBranch(branch.id),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      ListView(
                        padding:
                            EdgeInsets.fromLTRB(16, 12, 16, 40 + bottomInset),
                        children: [
                          _GiftcardRateEditPanel(
                            title: '선택한 상품권',
                            child: Column(
                              children: [
                                const Padding(
                                  padding: EdgeInsets.fromLTRB(14, 0, 14, 12),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      '최소 3개, 최대 6개까지 순서대로 표시됩니다.',
                                      style: TextStyle(
                                        color: Colors.black54,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ),
                                for (final giftcardId in _selectedGiftcardIds)
                                  _SelectedGiftcardTile(
                                    rank: _selectedGiftcardIds
                                            .indexOf(giftcardId) +
                                        1,
                                    giftcard: _giftcards.firstWhere(
                                      (giftcard) => giftcard.id == giftcardId,
                                      orElse: () => _GiftcardRateGiftcard(
                                        id: giftcardId,
                                        name: giftcardId,
                                        sortOrder: 999,
                                      ),
                                    ),
                                    onMoveUp: () =>
                                        _moveGiftcard(giftcardId, -1),
                                    onMoveDown: () =>
                                        _moveGiftcard(giftcardId, 1),
                                    onRemove: () => _toggleGiftcard(giftcardId),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          _GiftcardRateEditPanel(
                            title: '상품권 선택',
                            child: Column(
                              children: [
                                for (final giftcard in _giftcards)
                                  _GiftcardSelectTile(
                                    giftcard: giftcard,
                                    selected: _selectedGiftcardIds
                                        .contains(giftcard.id),
                                    onTap: () => _toggleGiftcard(giftcard.id),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _GiftcardRateEditPanel extends StatelessWidget {
  final String title;
  final Widget child;

  const _GiftcardRateEditPanel({
    required this.title,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.black12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
            child: Text(
              title,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.normal,
                color: Colors.black,
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _GiftcardRateEditPagerButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _GiftcardRateEditPagerButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? Colors.black : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.white : Colors.black,
              fontWeight: FontWeight.normal,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}

class _SelectedBranchTile extends StatelessWidget {
  final int rank;
  final _GiftcardRateBranch branch;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onRemove;

  const _SelectedBranchTile({
    required this.rank,
    required this.branch,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0xFFEAEAEA))),
      ),
      child: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '$rank',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.normal,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              branch.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.normal),
            ),
          ),
          IconButton(
            tooltip: '위로',
            icon: const Icon(Icons.keyboard_arrow_up),
            onPressed: onMoveUp,
          ),
          IconButton(
            tooltip: '아래로',
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: onMoveDown,
          ),
          IconButton(
            tooltip: '삭제',
            icon: const Icon(Icons.close),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}

class _SelectedGiftcardTile extends StatelessWidget {
  final int rank;
  final _GiftcardRateGiftcard giftcard;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onRemove;

  const _SelectedGiftcardTile({
    required this.rank,
    required this.giftcard,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0xFFEAEAEA))),
      ),
      child: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '$rank',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.normal,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              giftcard.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.normal),
            ),
          ),
          IconButton(
            tooltip: '위로',
            icon: const Icon(Icons.keyboard_arrow_up),
            onPressed: onMoveUp,
          ),
          IconButton(
            tooltip: '아래로',
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: onMoveDown,
          ),
          IconButton(
            tooltip: '삭제',
            icon: const Icon(Icons.close),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}

class _BranchSelectTile extends StatelessWidget {
  final _GiftcardRateBranch branch;
  final bool selected;
  final VoidCallback onTap;

  const _BranchSelectTile({
    required this.branch,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0xFFEAEAEA))),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                branch.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.black,
                  fontWeight: FontWeight.normal,
                ),
              ),
            ),
            Icon(
              selected ? Icons.check_circle : Icons.radio_button_unchecked,
              color: selected ? Colors.black : Colors.black26,
            ),
          ],
        ),
      ),
    );
  }
}

class _GiftcardSelectTile extends StatelessWidget {
  final _GiftcardRateGiftcard giftcard;
  final bool selected;
  final VoidCallback onTap;

  const _GiftcardSelectTile({
    required this.giftcard,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0xFFEAEAEA))),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                giftcard.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.black,
                  fontWeight: FontWeight.normal,
                ),
              ),
            ),
            Icon(
              selected ? Icons.check_circle : Icons.radio_button_unchecked,
              color: selected ? Colors.black : Colors.black26,
            ),
          ],
        ),
      ),
    );
  }
}

class _GiftcardRateTableData {
  final List<_GiftcardRateBranch> branches;
  final List<String> giftcardIds;
  final Map<String, String> giftcardNames;
  final Map<String, Map<String, _GiftcardRateCell>> cells;
  final DateTime fetchedAt;

  const _GiftcardRateTableData({
    required this.branches,
    required this.giftcardIds,
    required this.giftcardNames,
    required this.cells,
    required this.fetchedAt,
  });

  factory _GiftcardRateTableData.fromJson(Map<String, dynamic> json) {
    final rawBranches = json['branches'];
    final rawGiftcardIds = json['giftcardIds'];
    final rawGiftcardNames = json['giftcardNames'];
    final rawCells = json['cells'];
    final fetchedAtMillis = json['fetchedAtMillis'];

    return _GiftcardRateTableData(
      branches: rawBranches is List
          ? rawBranches
              .whereType<Map>()
              .map((item) => _GiftcardRateBranch.fromJson(
                    Map<String, dynamic>.from(item),
                  ))
              .toList()
          : const <_GiftcardRateBranch>[],
      giftcardIds: rawGiftcardIds is List
          ? rawGiftcardIds.map((id) => id.toString()).toList()
          : const <String>[],
      giftcardNames: rawGiftcardNames is Map
          ? rawGiftcardNames.map(
              (key, value) => MapEntry(key.toString(), value.toString()),
            )
          : const <String, String>{},
      cells: rawCells is Map
          ? rawCells.map((giftcardId, branchMap) {
              final typedBranchMap = branchMap is Map
                  ? branchMap.map((branchId, cell) {
                      return MapEntry(
                        branchId.toString(),
                        cell is Map
                            ? _GiftcardRateCell.fromJson(
                                Map<String, dynamic>.from(cell),
                              )
                            : const _GiftcardRateCell(
                                sellPrice: null,
                                sellFeeRate: null,
                              ),
                      );
                    })
                  : <String, _GiftcardRateCell>{};
              return MapEntry(giftcardId.toString(), typedBranchMap);
            })
          : const <String, Map<String, _GiftcardRateCell>>{},
      fetchedAt: fetchedAtMillis is int
          ? DateTime.fromMillisecondsSinceEpoch(fetchedAtMillis)
          : DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'branches': branches.map((branch) => branch.toJson()).toList(),
      'giftcardIds': giftcardIds,
      'giftcardNames': giftcardNames,
      'cells': cells.map(
        (giftcardId, branchCells) => MapEntry(
          giftcardId,
          branchCells.map(
            (branchId, cell) => MapEntry(branchId, cell.toJson()),
          ),
        ),
      ),
      'fetchedAtMillis': fetchedAt.millisecondsSinceEpoch,
    };
  }
}

class _GiftcardRateBranch {
  final String id;
  final String name;

  const _GiftcardRateBranch({
    required this.id,
    required this.name,
  });

  factory _GiftcardRateBranch.fromJson(Map<String, dynamic> json) {
    return _GiftcardRateBranch(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
    };
  }
}

class _GiftcardRateGiftcard {
  final String id;
  final String name;
  final int sortOrder;

  const _GiftcardRateGiftcard({
    required this.id,
    required this.name,
    required this.sortOrder,
  });
}

class _GiftcardRateCell {
  final int? sellPrice;
  final double? sellFeeRate;

  const _GiftcardRateCell({
    required this.sellPrice,
    required this.sellFeeRate,
  });

  factory _GiftcardRateCell.fromJson(Map<String, dynamic> json) {
    return _GiftcardRateCell(
      sellPrice: (json['sellPrice'] as num?)?.toInt(),
      sellFeeRate: (json['sellFeeRate'] as num?)?.toDouble(),
    );
  }

  factory _GiftcardRateCell.fromMap(Map<String, dynamic> data) {
    final num? price = data['sellPrice_general'] as num?;
    return _GiftcardRateCell(
      sellPrice: price?.toInt(),
      sellFeeRate: (data['sellFeeRate_general'] as num?)?.toDouble() ??
          _rateFromPrice(price),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'sellPrice': sellPrice,
      'sellFeeRate': sellFeeRate,
    };
  }

  String get displayText {
    if (sellPrice == null) return '-';
    final formatter = NumberFormat('#,###');
    final rateText =
        sellFeeRate == null ? '' : '\n(${sellFeeRate!.toStringAsFixed(2)}%)';
    return '${formatter.format(sellPrice)}$rateText';
  }

  static double? _rateFromPrice(num? price) {
    if (price == null) return null;
    return ((100000 - price.toDouble()) / 100000) * 100;
  }
}

class _GiftcardRateDefaultBranchCandidate {
  final String branchId;
  final String branchName;
  final double sellPrice;
  final double sellFeeRate;

  const _GiftcardRateDefaultBranchCandidate({
    required this.branchId,
    required this.branchName,
    required this.sellPrice,
    required this.sellFeeRate,
  });
}

class _PostSection extends StatelessWidget {
  final String title;
  final IconData icon;
  final Future<_PostDocs> future;
  final _PostDocs? initialPosts;
  final String emptyText;
  final VoidCallback onSeeAll;
  final ValueChanged<QueryDocumentSnapshot<Map<String, dynamic>>> onTapPost;
  final bool showThumbnail;

  const _PostSection({
    required this.title,
    required this.icon,
    required this.future,
    this.initialPosts,
    required this.emptyText,
    required this.onSeeAll,
    required this.onTapPost,
    this.showThumbnail = false,
  });

  @override
  Widget build(BuildContext context) {
    return _SectionShell(
      title: title,
      icon: icon,
      onTapHeader: onSeeAll,
      child: FutureBuilder<_PostDocs>(
        future: future,
        initialData: initialPosts,
        builder: (context, snapshot) {
          final posts = snapshot.data ?? [];
          if (posts.isEmpty &&
              snapshot.connectionState == ConnectionState.waiting) {
            return const SizedBox(
              height: 122,
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            );
          }

          if (posts.isEmpty) {
            return _EmptySectionText(text: emptyText);
          }

          return SizedBox(
            height: 136,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: posts.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final doc = posts[index];
                final data = doc.data();
                return _PostCard(
                  title: (data['title'] as String?) ?? '제목 없음',
                  boardName: _displayBoardName(data),
                  thumbnailUrl: showThumbnail
                      ? _extractFirstImageUrl(
                          (data['contentHtml'] as String?) ?? '',
                        )
                      : null,
                  likesCount: (data['likesCount'] as num?)?.toInt() ?? 0,
                  commentCount: _postCommentCount(data),
                  viewCount: _postViewsCount(data),
                  onTap: () => onTapPost(doc),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

class _FeatureLinkSection extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<_FeatureLink> items;

  const _FeatureLinkSection({
    required this.title,
    required this.icon,
    required this.items,
  });

  @override
  Widget build(BuildContext context) {
    return _SectionShell(
      title: title,
      icon: icon,
      onTapHeader: items.isEmpty ? null : items.first.onTap,
      child: SizedBox(
        height: 112,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: items.length,
          separatorBuilder: (_, __) => const SizedBox(width: 10),
          itemBuilder: (context, index) {
            final item = items[index];
            return InkWell(
              onTap: item.onTap,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: 184,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x0D000000),
                      blurRadius: 12,
                      offset: Offset(0, 3),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.normal),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                    ),
                    const Spacer(),
                    const Align(
                      alignment: Alignment.bottomRight,
                      child: Icon(Icons.chevron_right,
                          size: 18, color: Colors.black45),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PopularBoardSection extends StatelessWidget {
  final String title;
  final IconData icon;
  final Future<_BoardDocs> boardsFuture;
  final Future<_PostDocs> postsFuture;
  final _BoardDocs? initialBoards;
  final _PostDocs? initialPosts;
  final OpenCommunityCallback onOpenCommunity;

  const _PopularBoardSection({
    required this.title,
    required this.icon,
    required this.boardsFuture,
    required this.postsFuture,
    this.initialBoards,
    this.initialPosts,
    required this.onOpenCommunity,
  });

  @override
  Widget build(BuildContext context) {
    return _SectionShell(
      title: title,
      icon: icon,
      onTapHeader: () => onOpenCommunity(),
      child: FutureBuilder<List<Object>>(
        future: Future.wait<Object>([boardsFuture, postsFuture]),
        initialData: initialBoards != null && initialPosts != null
            ? <Object>[initialBoards!, initialPosts!]
            : null,
        builder: (context, snapshot) {
          final boards =
              (snapshot.data?[0] as List<Map<String, dynamic>>?) ?? [];
          final posts = (snapshot.data?[1] as _PostDocs?) ?? [];
          final popularBoards = _rankBoards(boards, posts);

          if (popularBoards.isEmpty &&
              snapshot.connectionState == ConnectionState.waiting) {
            return const SizedBox(
              height: 90,
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            );
          }

          if (popularBoards.isEmpty) {
            return const _EmptySectionText(text: '인기 게시판을 불러오지 못했습니다.');
          }

          return SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: popularBoards.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                final board = popularBoards[index];
                return InkWell(
                  onTap: () => onOpenCommunity(
                    boardId: board.boardId,
                    boardName: board.name,
                  ),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 136,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x0D000000),
                          blurRadius: 12,
                          offset: Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          board.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.normal),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '좋아요 ${board.likesCount} · 조회 ${board.viewCount}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              TextStyle(fontSize: 11, color: Colors.grey[600]),
                        ),
                        const Spacer(),
                        const Align(
                          alignment: Alignment.bottomRight,
                          child: Icon(Icons.chevron_right,
                              size: 18, color: Colors.black45),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }

  List<_PopularBoard> _rankBoards(
    List<Map<String, dynamic>> boards,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> posts,
  ) {
    final namesById = {
      for (final board in boards)
        (board['id'] ?? '').toString(): (board['name'] ?? '').toString(),
    };
    final Map<String, _PopularBoard> ranked = {};

    for (final post in posts) {
      final data = post.data();
      final boardId = (data['boardId'] ?? '').toString();
      if (boardId.isEmpty ||
          boardId == 'error_report' ||
          boardId == 'suggestion') {
        continue;
      }

      final current = ranked[boardId] ??
          _PopularBoard(
            boardId: boardId,
            name: namesById[boardId]?.isNotEmpty == true
                ? namesById[boardId]!
                : (data['boardName'] ?? boardId).toString(),
            likesCount: 0,
            viewCount: 0,
          );

      ranked[boardId] = current.copyWith(
        likesCount:
            current.likesCount + ((data['likesCount'] as num?)?.toInt() ?? 0),
        viewCount: current.viewCount + _postViewsCount(data),
      );
    }

    final list = ranked.values.toList()
      ..sort((a, b) {
        final scoreA = a.likesCount * 3 + a.viewCount;
        final scoreB = b.likesCount * 3 + b.viewCount;
        return scoreB.compareTo(scoreA);
      });
    return list.take(8).toList();
  }
}

class _PopularBoard {
  final String boardId;
  final String name;
  final int likesCount;
  final int viewCount;

  const _PopularBoard({
    required this.boardId,
    required this.name,
    required this.likesCount,
    required this.viewCount,
  });

  _PopularBoard copyWith({
    int? likesCount,
    int? viewCount,
  }) {
    return _PopularBoard(
      boardId: boardId,
      name: name,
      likesCount: likesCount ?? this.likesCount,
      viewCount: viewCount ?? this.viewCount,
    );
  }
}

class _SectionShell extends StatelessWidget {
  final String title;
  final IconData icon;
  final Widget child;
  final VoidCallback? onTapHeader;
  final bool showHeader;

  const _SectionShell({
    required this.title,
    required this.icon,
    required this.child,
    this.onTapHeader,
    this.showHeader = true,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        decoration: const BoxDecoration(
          color: Colors.white,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showHeader) ...[
              InkWell(
                onTap: onTapHeader,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.normal,
                            color: Color(0xFF1D1D1F),
                          ),
                        ),
                      ),
                      if (onTapHeader != null)
                        const Icon(
                          Icons.chevron_right,
                          size: 22,
                          color: Colors.black45,
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 9),
            ],
            child,
          ],
        ),
      ),
    );
  }
}

class _PostCard extends StatelessWidget {
  final String title;
  final String boardName;
  final String? thumbnailUrl;
  final int likesCount;
  final int commentCount;
  final int viewCount;
  final VoidCallback onTap;

  const _PostCard({
    required this.title,
    required this.boardName,
    this.thumbnailUrl,
    required this.likesCount,
    required this.commentCount,
    required this.viewCount,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 214,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0D000000),
              blurRadius: 12,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              boardName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF74512D),
                fontWeight: FontWeight.normal,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: thumbnailUrl == null ? 3 : 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        height: 1.28,
                        fontWeight: FontWeight.normal,
                        color: Color(0xFF1D1D1F),
                      ),
                    ),
                  ),
                  if (thumbnailUrl != null) ...[
                    const SizedBox(width: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        thumbnailUrl!,
                        width: 54,
                        height: 54,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 54,
                          height: 54,
                          color: const Color(0xFFF0F0F0),
                          child: const Icon(
                            Icons.image_not_supported_outlined,
                            size: 18,
                            color: Colors.black26,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                _PostMetric(
                  icon: Icons.favorite_border,
                  value: likesCount,
                ),
                const SizedBox(width: 10),
                _PostMetric(
                  icon: Icons.mode_comment_outlined,
                  value: commentCount,
                ),
                const SizedBox(width: 10),
                _PostMetric(
                  icon: Icons.visibility_outlined,
                  value: viewCount,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PostMetric extends StatelessWidget {
  final IconData icon;
  final int value;

  const _PostMetric({
    required this.icon,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: Colors.grey[600]),
        const SizedBox(width: 3),
        Text(
          '$value',
          style: TextStyle(fontSize: 12, color: Colors.grey[700]),
        ),
      ],
    );
  }
}

class _EmptySectionText extends StatelessWidget {
  final String text;

  const _EmptySectionText({required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 74,
      width: double.infinity,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0D000000),
            blurRadius: 12,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Text(text, style: TextStyle(color: Colors.grey[600])),
    );
  }
}

class _QuickAction {
  final IconData icon;
  final String? assetIcon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _QuickAction({
    required this.icon,
    this.assetIcon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
}

class _FeatureLink {
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  const _FeatureLink({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });
}

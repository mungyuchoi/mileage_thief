import 'dart:async';
import 'dart:convert';
import 'package:firebase_database/firebase_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/async_value_cache.dart';
import '../utils/community_board_policy.dart';

class CategoryService {
  static final CategoryService _instance = CategoryService._internal();
  factory CategoryService() => _instance;
  CategoryService._internal();

  final _cache = AsyncValueCache<List<Map<String, dynamic>>>(
      ttl: const Duration(minutes: 10));
  static const _diskKey = 'community_boards_v2';
  int _generation = 0;

  Future<List<Map<String, dynamic>>> getBoards(
      {bool forceRefresh = false}) async {
    if (!forceRefresh && _cache.value != null) {
      if (!_cache.isFresh) unawaited(_refreshQuietly());
      return _cache.value!;
    }
    if (!forceRefresh) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_diskKey);
        if (raw != null) {
          final data = jsonDecode(raw) as Map<String, dynamic>;
          final saved =
              DateTime.fromMillisecondsSinceEpoch(data['savedAt'] as int);
          if (DateTime.now().difference(saved) < const Duration(hours: 24)) {
            final boards = CommunityBoardPolicy.visibleBoards(
              (data['boards'] as List)
                  .map((x) => Map<String, dynamic>.from(x as Map)),
            );
            unawaited(_refreshQuietly());
            return boards;
          }
        }
      } catch (_) {}
    }
    try {
      return await _cache.get(_fetchBoards, forceRefresh: forceRefresh);
    } catch (_) {
      return _cache.value ?? _getDefaultBoards();
    }
  }

  Future<void> _refreshQuietly() async {
    try {
      await _cache.get(_fetchBoards);
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> _fetchBoards() async {
    final generation = _generation;
    final snapshot = await FirebaseDatabase.instance.ref('CATEGORIES').get();
    final raw = snapshot.value;
    final Iterable items = raw is List
        ? raw
        : raw is Map
            ? raw.values
            : const [];
    final boards = CommunityBoardPolicy.visibleBoards(
      items.whereType<Map>().map((x) => Map<String, dynamic>.from(x)),
    );
    boards.sort((a, b) =>
        ((a['order'] as num?) ?? 0).compareTo((b['order'] as num?) ?? 0));
    final result = boards.isEmpty ? _getDefaultBoards() : boards;
    final prefs = await SharedPreferences.getInstance();
    if (generation == _generation) {
      await prefs.setString(
          _diskKey,
          jsonEncode({
            'savedAt': DateTime.now().millisecondsSinceEpoch,
            'boards': result,
          }));
    }
    return result;
  }

  void clearCache() {
    _generation++;
    _cache.clear();
    unawaited(SharedPreferences.getInstance()
        .then((prefs) => prefs.remove(_diskKey)));
  }

  Future<String> getBoardName(String boardId) async {
    final boards = await getBoards();
    return boards.firstWhere((b) => b['id'] == boardId,
        orElse: () => {'name': '커뮤니티'})['name'] as String;
  }

  /// 기본 카테고리 데이터 (서버 연결 실패 시 사용)
  List<Map<String, dynamic>> _getDefaultBoards() {
    return const [
      {
        'id': 'question',
        'name': '마일리지',
        'group': '마일리지/혜택',
        'description': '마일리지, 항공사 정책, 발권 문의 등',
        'order': 1,
        'icon': 'help_outline',
        'fabEnabled': true
      },
      {
        'id': 'seat_share',
        'name': '좌석 공유',
        'group': '마일리지/혜택',
        'description': '좌석 오픈 알림, 취소표 공유',
        'order': 3,
        'icon': 'event_seat',
        'fabEnabled': true
      },
      {
        'id': 'review',
        'name': '항공 리뷰',
        'group': '여행/리뷰',
        'description': '라운지, 기내식, 좌석 후기 등',
        'order': 4,
        'icon': 'rate_review',
        'fabEnabled': true
      },
      {
        'id': 'free',
        'name': '자유게시판',
        'group': '여행/리뷰',
        'description': '일상, 후기, 질문 섞인 잡담',
        'order': 5,
        'icon': 'chat_bubble_outline',
        'fabEnabled': true
      },
      {
        'id': 'seats',
        'name': '오늘의 좌석',
        'group': '마일리지/혜택',
        'description': '마일리지 비즈니스, 퍼스트 좌석 확인',
        'order': 6,
        'icon': 'airline_seat_recline_extra',
        'fabEnabled': false
      },
      {
        'id': 'news',
        'name': '오늘의 뉴스',
        'group': '마일리지/혜택',
        'description': '호텔, 카드, 라운지, 상테크, 마일리지 전략',
        'order': 7,
        'icon': 'newspaper_outlined',
        'fabEnabled': false
      },
      {
        'id': 'error_report',
        'name': '오류 신고',
        'group': '운영/소통',
        'description': '앱/서비스 오류 제보',
        'order': 8,
        'icon': 'bug_report',
        'fabEnabled': true
      },
      {
        'id': 'suggestion',
        'name': '건의사항',
        'group': '운영/소통',
        'description': '사용자 의견, 개선 요청',
        'order': 8,
        'icon': 'lightbulb_outline',
        'fabEnabled': true
      },
      {
        'id': 'milecatch_guide',
        'name': '마일캐치 사용법',
        'group': '운영/소통',
        'description': '마일캐치 기능 안내와 사용법',
        'order': 8.5,
        'icon': 'menu_book_outlined',
        'fabEnabled': false
      },
      {
        'id': 'notice',
        'name': '운영 공지사항',
        'group': '운영/소통',
        'description': '관리자 공지, 업데이트 안내',
        'order': 9,
        'icon': 'campaign',
        'fabEnabled': false
      },
    ];
  }
}

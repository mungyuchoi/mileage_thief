/// Only these public routes are shared with milecatch.com. Never put a user's
/// Firebase UID, private trip URL, auth token or exam attempt into a share URL.
enum LinkDestination { app, post, trip, trips, contest, giftcardDeal }

class MilecatchLink {
  final LinkDestination destination;
  final String? id;
  final String? boardId;
  final String? date;
  final String? commentId;

  const MilecatchLink._(this.destination,
      {this.id, this.boardId, this.date, this.commentId});

  static final _slug = RegExp(r'^[a-zA-Z0-9가-힣_-]{1,200}$');
  static final _trip = RegExp(r'^[a-zA-Z0-9_-]{1,100}$');
  static final _date = RegExp(r'^[0-9]{8}$');
  static final _tracker = RegExp(r'^(?:utm_[a-z_]+|igsh|igshid|fbclid|gclid)$');
  static final _dotSegment =
      RegExp(r'/(?:\.|%2e){1,2}(?:/|[?#]|$)', caseSensitive: false);

  static String _requireId(String id) {
    if (!_slug.hasMatch(id)) throw const FormatException('Invalid share ID');
    return id;
  }

  static bool validDate(String date) {
    if (!_date.hasMatch(date)) return false;
    final parsed = DateTime.tryParse(date);
    return parsed != null &&
        parsed.month == int.parse(date.substring(4, 6)) &&
        parsed.day == int.parse(date.substring(6));
  }

  static const app = MilecatchLink._(LinkDestination.app);
  static const trips = MilecatchLink._(LinkDestination.trips);
  factory MilecatchLink.contest(String id) =>
      MilecatchLink._(LinkDestination.contest, id: _requireId(id));
  factory MilecatchLink.giftcardDeal(String id) =>
      MilecatchLink._(LinkDestination.giftcardDeal, id: _requireId(id));

  factory MilecatchLink.trip(String id) {
    if (!_trip.hasMatch(id)) throw const FormatException('Invalid trip ID');
    return MilecatchLink._(LinkDestination.trip, id: id);
  }

  factory MilecatchLink.post({
    required String boardId,
    required String postId,
    required String date,
    String? commentId,
  }) {
    if (!validDate(date)) throw const FormatException('Invalid post date');
    return MilecatchLink._(LinkDestination.post,
        id: _requireId(postId),
        boardId: _requireId(boardId),
        date: date,
        commentId: commentId == null ? null : _requireId(commentId));
  }

  Uri get uri => Uri(
        scheme: 'https',
        host: 'milecatch.com',
        pathSegments: switch (destination) {
          LinkDestination.app => ['s', 'app'],
          LinkDestination.post => ['posts', boardId!, id!],
          LinkDestination.trips => ['trips'],
          LinkDestination.trip => ['trips', id!],
          LinkDestination.contest => ['s', 'contests', id!],
          LinkDestination.giftcardDeal => ['s', 'giftcard-deals', id!],
        },
        queryParameters: date == null && commentId == null
            ? null
            : {
                if (date != null) 'date': date,
                if (commentId != null) 'comment': commentId,
              },
      );

  /// Universal Links, the website's explicit “앱에서 열기” button, and the
  /// previous trip scheme use one whitelist. No OAuth callbacks are handled.
  static MilecatchLink? parse(Object? input) {
    if (input is! String ||
        input.length > 4096 ||
        input.contains('\\') ||
        _dotSegment.hasMatch(input)) {
      return null;
    }
    try {
      final uri = Uri.parse(input);
      if (uri.hasPort || uri.userInfo.isNotEmpty || uri.query.length > 2048) {
        return null;
      }
      if (uri.scheme == 'milecatchoauth' &&
          uri.host == 'trip' &&
          uri.path.isEmpty) {
        final ids = uri.queryParametersAll['id'];
        return uri.queryParametersAll.length == 1 && ids?.length == 1
            ? MilecatchLink.trip(ids!.single)
            : null;
      }
      if (!(uri.scheme == 'https' && uri.host == 'milecatch.com' ||
          uri.scheme == 'milecatch' && uri.host == 'open')) {
        return null;
      }
      final parts = uri.pathSegments.toList();
      if (parts.isNotEmpty && parts.last.isEmpty) parts.removeLast();
      if (parts.isEmpty || !parts.every(_slug.hasMatch)) return null;
      for (final name in uri.queryParametersAll.keys) {
        if (_tracker.hasMatch(name)) continue;
        if (parts.first != 'posts' || (name != 'date' && name != 'comment')) {
          return null;
        }
      }
      switch (parts) {
        case ['s', 'app']:
          return app;
        case ['trips']:
          return trips;
        case ['s', 'contests', final id]:
          return MilecatchLink.contest(id);
        case ['s', 'giftcard-deals', final id]:
          return MilecatchLink.giftcardDeal(id);
        case ['trips', final id]:
          return MilecatchLink.trip(id);
        case ['posts', final board, final id]:
          final dates = uri.queryParametersAll['date'];
          final comments = uri.queryParametersAll['comment'];
          if (dates != null &&
              (dates.length != 1 || !validDate(dates.single))) {
            return null;
          }
          if (comments != null &&
              (comments.length != 1 || !_slug.hasMatch(comments.single))) {
            return null;
          }
          // Older website links have no date. The router resolves those by postId.
          return MilecatchLink._(LinkDestination.post,
              id: id,
              boardId: board,
              date: dates?.single,
              commentId: comments?.single);
        default:
          return null;
      }
    } on FormatException {
      return null;
    }
  }
}

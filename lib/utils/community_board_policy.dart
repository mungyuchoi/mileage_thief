/// Retired navigation categories. Historical posts are retained.
class CommunityBoardPolicy {
  static const retiredIds = {
    'deal',
    'hotdeal',
    'hot_deal',
    'aeroroute_news',
    'secretflying_news',
    'workingholiday_news',
  };

  static bool isAvailable(String? id) => !retiredIds.contains(id);

  static List<Map<String, dynamic>> visibleBoards(
    Iterable<Map<String, dynamic>> boards,
  ) =>
      boards.where((board) => isAvailable(board['id']?.toString())).toList();
}

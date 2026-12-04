import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:mileage_thief/utils/async_value_cache.dart';
import 'package:mileage_thief/utils/community_board_policy.dart';

void main() {
  test('deduplicates concurrent loads and expires cached values', () async {
    var now = DateTime(2026);
    final cache =
        AsyncValueCache<int>(ttl: const Duration(minutes: 1), now: () => now);
    var calls = 0;
    final pending = Completer<int>();
    Future<int> load() {
      calls++;
      return pending.future;
    }

    final first = cache.get(load);
    final second = cache.get(load);
    expect(calls, 1);
    pending.complete(7);
    expect(await first, 7);
    expect(await second, 7);
    expect(await cache.get(() async => 8), 7);
    now = now.add(const Duration(minutes: 2));
    expect(await cache.get(() async => 8), 8);
    expect(await cache.get(() async => 9, forceRefresh: true), 9);
  });

  test('failed refresh retains cache and does not poison retries', () async {
    final cache = AsyncValueCache<int>(ttl: const Duration(minutes: 1));
    await cache.get(() async => 1);
    await expectLater(
        cache.get(() async => throw StateError('offline'), forceRefresh: true),
        throwsStateError);
    expect(cache.value, 1);
    expect(await cache.get(() async => 2, forceRefresh: true), 2);
  });

  test('late responses cannot repopulate an invalidated cache', () async {
    final cache = AsyncValueCache<int>(ttl: const Duration(minutes: 1));
    final stale = Completer<int>();
    final pending = cache.get(() => stale.future);
    cache.clear();
    await cache.get(() async => 2);
    stale.complete(1);
    await pending;
    expect(cache.value, 2);
  });

  test('remote category configuration cannot restore retired tabs', () {
    final boards = [
      'free',
      'deal',
      'hotdeal',
      'aeroroute_news',
      'secretflying_news',
      'workingholiday_news',
      'news'
    ].map((id) => <String, dynamic>{'id': id});
    expect(CommunityBoardPolicy.visibleBoards(boards).map((b) => b['id']),
        ['free', 'news']);
  });
}

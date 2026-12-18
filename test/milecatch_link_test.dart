import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mileage_thief/services/app_link_channel.dart';
import 'package:mileage_thief/services/milecatch_link.dart';
import 'package:mileage_thief/utils/community_access_level.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('each public share URL opens the same destination from web and app', () {
    final links = <String, MilecatchLink>{
      's/app': MilecatchLink.app,
      'trips': MilecatchLink.trips,
      's/contests/contest_A': MilecatchLink.contest('contest_A'),
      's/giftcard-deals/id-1': MilecatchLink.giftcardDeal('id-1'),
      'trips/swiss_25': MilecatchLink.trip('swiss_25'),
      'posts/free/abc-123?date=20251212&comment=xyz': MilecatchLink.post(
          boardId: 'free',
          postId: 'abc-123',
          date: '20251212',
          commentId: 'xyz'),
    };
    for (final entry in links.entries) {
      final output = entry.value.uri;
      expect(output.toString(), 'https://milecatch.com/${entry.key}');
      for (final prefix in ['https://milecatch.com/', 'milecatch://open/']) {
        final parsed = MilecatchLink.parse('$prefix${entry.key}');
        expect(parsed?.uri, output);
        expect(parsed?.destination, entry.value.destination);
      }
    }
  });

  test('Korean giftcard slugs are encoded once', () {
    const slug = '예스24_롯데_100000_abcd012345';
    final url = MilecatchLink.giftcardDeal(slug).uri.toString();
    expect(url,
        'https://milecatch.com/s/giftcard-deals/${Uri.encodeComponent(slug)}');
    expect(MilecatchLink.parse(url)?.id, slug);
  });

  test('only legacy trip links and post links have compatibility fallbacks',
      () {
    expect(MilecatchLink.parse('milecatchoauth://trip?id=old-id')?.uri,
        MilecatchLink.trip('old-id').uri);
    final post = MilecatchLink.parse('https://milecatch.com/posts/free/abc');
    expect(post?.id, 'abc');
    expect(post?.date, isNull);
    expect(
        MilecatchLink.parse(
                'https://milecatch.com/s/contests/a/?utm_source=share&igsh=abc')
            ?.uri,
        MilecatchLink.contest('a').uri);
  });

  test('OAuth callbacks, unrelated pages, bad dates and unsafe IDs are ignored',
      () {
    for (final value in <Object?>[
      null,
      123,
      'http://milecatch.com/trips/a',
      'https://user@milecatch.com/trips/a',
      'https://milecatch.com@host.test/trips/a',
      'https://milecatch.com.example.com/s/app',
      'https://milecatch.com:8443/s/app',
      'https://milecatch.com/travel?trip=private',
      'https://milecatch.com/',
      'https://milecatch.com/s/mock-exams/a?referrerUid=x&attemptId=y',
      'https://milecatch.com/s/app?redirect=bad',
      'https://milecatch.com/login',
      'milecatch://other/s/contests/id',
      'milecatchoauth://naver?code=123',
      'milecatchoauth://trip?id=x&id=y',
      'milecatchoauth://trip?id=x&code=z',
      'milecatchoauth://trip?id=..',
      'https://milecatch.com/s/admin/account',
      'https://milecatch.com/s/chat/',
      'https://milecatch.com/s/contests/id/extra',
      'https://milecatch.com/s/contests/..',
      'https://milecatch.com/s/contests/../app',
      'https://milecatch.com/s/contests/%2e%2e/app',
      'https://milecatch.com/s/contests/a%2Fb',
      'https://milecatch.com/s/contests/a%5Cb',
      'https://milecatch.com/s/contests/%FF',
      'https://milecatch.com/s/contests/%00',
      'https://milecatch.com/trips/${"a" * 101}',
      'https://milecatch.com/posts/free/p?date=20260101&date=20260101',
      'https://milecatch.com/posts/free/p?date=20260229',
      'https://milecatch.com/posts/free/p?date=20261301',
      'https://milecatch.com/posts/free/p?date=bad',
      'https://milecatch.com/posts/free/p?comment=a%2Fb',
    ]) {
      expect(MilecatchLink.parse(value), isNull, reason: value.toString());
    }
    expect(() => MilecatchLink.trip('bad/id'), throwsFormatException);
    expect(
        () =>
            MilecatchLink.post(boardId: 'free', postId: 'p', date: '20261131'),
        throwsFormatException);
    expect(MilecatchLink.validDate('20240229'), isTrue);
  });

  test('a shared post must match the stored board, visibility and grade', () {
    const user = {'displayGrade': '이코노미 Lv.2'};
    const active = {'boardId': 'seats'};
    String? denial(Map<String, dynamic> data, {String boardId = 'seats'}) =>
        CommunityAccessLevel.denialMessageForSharedPost(data, user,
            boardId: boardId);
    expect(denial(active), isNull);
    expect(denial(active, boardId: 'free'), isNotNull);
    for (final flag in ['isDeleted', 'isHidden', 'hiddenByReport']) {
      expect(denial({...active, flag: true}), isNotNull);
    }
    expect(denial({...active, 'requiredReadRank': 3}), isNotNull);
    expect(
        denial({
          ...active,
          'readRestriction': {'enabled': true, 'minRank': 5}
        }),
        isNotNull);
    expect(
        CommunityAccessLevel.denialMessageForSharedPost(
            active, {'displayGrade': '이코노미 Lv.1'},
            boardId: 'seats'),
        isNotNull);
  });

  testWidgets(
      'initial link, duplicate platform callback and warm open route once',
      (tester) async {
    const channel = MethodChannel('milecatch/app_links');
    final messenger = tester.binding.defaultBinaryMessenger;
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getInitialLink');
      reads++;
      return 'https://milecatch.com/s/contests/one';
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });

    final opened = <String>[];
    final links = AppLinkChannel((link) async {
      opened.add(link.id!);
    });
    await links.initialize();
    await links.initialize();
    expect(reads, 1);
    expect(opened, ['one']);

    Future<void> send(String url) async {
      await messenger.handlePlatformMessage(channel.name,
          channel.codec.encodeMethodCall(MethodCall('openLink', url)), null);
      await tester.pumpAndSettle();
    }

    await send('milecatch://open/s/contests/one');
    await send('https://milecatch.com.attacker.test/s/contests/invalid');
    await send('milecatch://open/s/contests/two');
    expect(opened, ['one', 'two']);
  });
}

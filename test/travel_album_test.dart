import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mileage_thief/travel/trip.dart';
import 'package:mileage_thief/travel/trip_album.dart';
import 'package:mileage_thief/travel/trip_service.dart';
import 'package:mileage_thief/travel/trip_sharing.dart';

const link = 'https://photos.app.goo.gl/FakeShared12345Ab';
const running = {
  'state': 'running',
  'id': 'new-trip',
  'total': 2000,
  'checked': 500,
  'located': 200
};

Trip fixture() => Trip(
        id: 'new-trip',
        year: 2025,
        startDate: '2025-10-10',
        endDate: '2025-10-12',
        month: 10,
        stops: const [
          TripStop(
              id: 'first',
              countryId: 'ch',
              countryName: '스위스',
              name: '루체른',
              lat: 47,
              lng: 8,
              visitDate: '2025-10-10',
              visitTime: '19:20')
        ],
        photos: const [
          TripPhoto(id: 'one', stopId: 'first'),
          TripPhoto(id: 'two', stopId: 'first')
        ]);

Future<void> launch(WidgetTester t, Future<Json> Function(String?) call,
    ValueChanged<String?> done) async {
  t.view.physicalSize = const Size(360, 750);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Builder(
              builder: (context) => TextButton(
                  onPressed: () async => done(await Navigator.push<String>(
                      context,
                      MaterialPageRoute(
                          builder: (_) => TripAlbumScreen(request: call)))),
                  child: const Text('open'))))));
  await t.tap(find.text('open'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
  await t.pump();
}

void main() {
  test(
      'accepts Google shared albums and blocks private pages and lookalike domains',
      () {
    for (final url in [
      link,
      '$link?foo=1',
      'https://photos.google.com/share/abcd_123?key=realkey'
    ]) {
      expect(isSharedAlbumUrl(url), isTrue);
    }
    for (final url in [
      'http://photos.app.goo.gl/token',
      'https://photos.google.com/share/album',
      'https://photos.app.goo.gl.example.org/id',
      'https://user@photos.app.goo.gl/token',
      'https://photos.app.goo.gl/token/ph',
      'https://photos.google.com/album/alb',
      'https://photos.app.goo.gl:4000/token',
      'https://photos.app.goo.gl/',
      'https://photos.google.com/share/album/photo/other?key=realkey'
    ]) {
      expect(isSharedAlbumUrl(url), isFalse, reason: url);
    }
  });

  testWidgets('one URL creates one journey and ignores stale previous status',
      (t) async {
    final request = Completer<Json>();
    final inputs = <String>[];
    var polls = 0;
    String? completed;
    await launch(t, (value) async {
      if (value == null) {
        polls++;
        if (polls <= 2) return {'state': 'done', 'id': 'previous'};
        return running;
      }
      inputs.add(value);
      return request.future;
    }, (id) => completed = id);
    expect(find.byType(TextField), findsOneWidget);
    await t.enterText(find.byType(TextField), 'https://example.org');
    await t.tap(find.text('내 여행 만들기'));
    await t.pump();
    expect(inputs, isEmpty);
    expect(find.textContaining('붙여넣어 주세요'), findsOneWidget);
    await t.enterText(find.byType(TextField), '  $link  ');
    await t.tap(find.text('내 여행 만들기'));
    await t.pump();
    expect(inputs, [link]);
    expect(find.byType(TextField), findsNothing);
    await t.pump(const Duration(seconds: 6));
    expect(completed, isNull);
    await t.pump(const Duration(seconds: 6));
    await t.pump();
    expect(find.textContaining('500 / 2,000개'), findsOneWidget);
    expect(
        t
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        .25);
    request.complete({'id': 'new-trip'});
    await t.pumpAndSettle();
    expect(completed, 'new-trip');
    expect(inputs, [link]);
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'reopening resumes polling and opens the completed trip without resubmitting',
      (t) async {
    var checks = 0;
    String? completed;
    await launch(t, (value) async {
      expect(value, isNull);
      return ++checks == 1 ? running : {'state': 'done', 'id': 'new-trip'};
    }, (id) => completed = id);
    expect(find.byType(TextField), findsNothing);
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(completed, 'new-trip');
    expect(checks, 2);
  });

  testWidgets(
      'duplicate in-progress job can be followed after a transport error',
      (t) async {
    var submitted = false;
    await launch(t, (value) async {
      if (value != null) {
        submitted = true;
        throw TimeoutException('connection lost');
      }
      return submitted ? running : {'state': 'idle'};
    }, (_) {});
    await t.enterText(find.byType(TextField), link);
    await t.tap(find.text('내 여행 만들기'));
    await t.pump();
    await t.pump();
    expect(find.textContaining('500 / 2,000개'), findsOneWidget);
    await t.tap(find.text('내 여행으로 돌아가기'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 8));
    expect(t.takeException(), isNull);
  });

  testWidgets('a second device cannot replace the tracked job in flight',
      (t) async {
    var checks = 0;
    String? completed;
    await launch(t, (_) async {
      if (++checks == 1) return running;
      return {...running, 'id': 'other-trip'};
    }, (id) => completed = id);
    await t.pump(const Duration(seconds: 6));
    await t.pumpAndSettle();
    expect(find.textContaining('다른 앨범을 처리하고 있어요.'), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
    expect(checks, 2);
    expect(completed, isNull);
  });

  test(
      'private links and public links are distinct and local visit timestamps survive edits',
      () {
    final trip = fixture().copy();
    expect(trip.stops.single.visitDate, '2025-10-10');
    expect(trip.stops.single.visitTime, '19:20');
    expect(TripService.tripLink(trip),
        'https://milecatch.com/travel?trip=new-trip');
    trip.visibility = 'public';
    expect(TripService.tripLink(trip), 'https://milecatch.com/trips/new-trip');
  });

  testWidgets(
      'switch requests explicit review on publish and unpublishes directly',
      (t) async {
    var reviews = 0, hides = 0;
    final trip = fixture();
    Widget controls() => MaterialApp(
        home: Scaffold(
            body: TripShareControls(
                trip: trip,
                review: () => reviews++,
                unpublish: () => hides++)));
    await t.pumpWidget(controls());
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(reviews, 1);
    expect(hides, 0);
    expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);
    trip.visibility = 'public';
    await t.pumpWidget(controls());
    await t.tap(find.byType(Switch));
    await t.pumpAndSettle();
    expect(reviews, 1);
    expect(hides, 1);
  });

  testWidgets('bulk photo opt-in excludes exact dates and personal notes',
      (t) async {
    t.view.physicalSize = const Size(380, 850);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    List<String>? selected;
    final trip = fixture()..memo = 'private';
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () async {
                      selected = await showModalBottomSheet<List<String>>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => TripPublicationSheet(trip: trip));
                    },
                    child: const Text('open'))))));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.text('사진 전체 선택 (0/2)'));
    await t.pump();
    expect(find.text('사진 전체 선택 (2/2)'), findsOneWidget);
    await t.tap(find.text('선택한 내용 공개하기'));
    await t.pumpAndSettle();
    expect(selected, ['photo:one', 'photo:two']);
    expect(trip.publishFields, isEmpty);
  });
}

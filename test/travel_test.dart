import 'dart:ui' as ui;
import 'dart:io';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/rendering.dart';
import 'package:mileage_thief/travel/trip_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:mileage_thief/travel/trip.dart';
import 'package:mileage_thief/travel/trip_widgets.dart';
import 'package:mileage_thief/travel/trip_video.dart';

Trip trip(String id, int year, {String state = 'completed'}) =>
    Trip(id: id, year: year, precision: 'year', state: state, stops: [
      TripStop(
          id: id,
          countryId: 'ch',
          countryName: '스위스',
          name: '취리히',
          lat: 47.4,
          lng: 8.5)
    ]);

class _GuestAuth extends FirebaseAuthPlatform {
  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;
  @override
  FirebaseAuthPlatform setInitialValues(
          {PigeonUserDetails? currentUser, String? languageCode}) =>
      this;
  @override
  UserPlatform? get currentUser => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupFirebaseCoreMocks();
  setUpAll(() async {
    await Firebase.initializeApp();
    FirebaseAuthPlatform.instance = _GuestAuth();
    final font = FontLoader('NanumGothic')
      ..addFont(rootBundle.load('asset/font/NanumGothic.ttf'))
      ..addFont(rootBundle.load('asset/font/NanumGothicBold.ttf'));
    await font.load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
  });
  test('only an explicitly dated planned trip can be traveling today', () {
    final trip = Trip(
        id: 'demo',
        year: 2026,
        state: 'planned',
        precision: 'range',
        startDate: '2026-12-18',
        endDate: '2026-12-20');
    expect(trip.publicStatusLabel(DateTime(2026, 12, 17)), '예정된 여행');
    expect(trip.isTraveling(DateTime(2026, 12, 18)), isTrue);
    expect(trip.isTraveling(DateTime(2026, 12, 20, 23)), isTrue);
    expect(trip.publicStatusLabel(DateTime(2026, 12, 21)), '지난 일정');
    trip.precision = 'month';
    expect(trip.isTraveling(DateTime(2026, 12, 19)), isFalse);
    trip.precision = 'range';
    trip.state = 'completed';
    expect(trip.isTraveling(DateTime(2026, 12, 19)), isFalse);
  });
  testWidgets(
      'registration asks one thing at a time and allows a photo-free cover',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundary = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
        key: boundary,
        child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
                fontFamily: 'NanumGothic',
                colorScheme: ColorScheme.fromSeed(seedColor: tripAccent)),
            home: TripEditor(initial: trip('registration', 2025)))));
    await tester.pumpAndSettle();
    Future<void> capture(int step) async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await render.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final folder = Directory('.dart_tool/travel-qa');
        await folder.create(recursive: true);
        await File('${folder.path}/registration-$step.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    expect(find.text('어디로 여행했나요?'), findsOneWidget);
    await capture(1);
    await tester.tap(find.text('다음'));
    await tester.pumpAndSettle();
    expect(find.text('언제 떠난 여행인가요?'), findsOneWidget);
    expect(find.text('연도만'), findsOneWidget);
    await capture(2);
    await tester.tap(find.text('다음'));
    await tester.pumpAndSettle();
    expect(find.text('이대로 저장'), findsOneWidget);
    expect(find.text('나만 보기로 저장돼요. 공개와 추가 정보는 나중에 선택할 수 있어요.'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
    await capture(3);
    expect(tester.takeException(), isNull);
  });
  test('approximate dates do not invent travel days', () {
    final yearly = trip('year', 2025);
    expect(yearly.dateLabel, '2025년');
    expect(yearly.startDate, isNull);
    yearly.precision = 'month';
    yearly.month = 7;
    expect(yearly.dateLabel, '2025년 7월');
    expect(Trip.fromJson(yearly.toJson()).precision, 'month');
  });
  test('planned journeys remain planned until the traveler confirms completion',
      () {
    final planned = trip('fi', 2026, state: 'planned')
      ..precision = 'range'
      ..month = 12
      ..startDate = '2026-12-23'
      ..endDate = '2026-12-29';
    expect(planned.statusLabel(DateTime(2026, 12, 10)), '출발까지 13일');
    expect(planned.statusLabel(DateTime(2026, 12, 23)), '여행 중');
    expect(planned.statusLabel(DateTime(2026, 12, 30)), '다녀오셨나요?');
    expect(planned.state, 'planned');
    planned.state = 'completed';
    expect(planned.statusLabel(DateTime(2027)), '다녀온 여행');
  });
  test('story chronology is deterministic and export order can be customized',
      () {
    final a = trip('a', 2025), b = trip('b', 2024), c = trip('c', 2025);
    expect(TripStory([c, a, b]).trips.map((t) => t.id), ['b', 'a', 'c']);
    expect(TripStory([c, a, b], preserveOrder: true).trips.map((t) => t.id),
        ['c', 'a', 'b']);
    expect(
        TripStory([a, trip('cancelled', 2020, state: 'cancelled')]).trips, [a]);
    final long = TripStory(List.generate(20, (i) => trip('$i', 2000 + i)));
    expect(long.trips.length, 10);
    expect(long.duration, 30);
    expect(long.at(100), long.trips.last);
    expect(TripStory([]).at(0), isNull);
  });
  test('camera bounds take the short path across the international date line',
      () {
    final bounds =
        tripBounds([const LatLng(-16, 179), const LatLng(20, -175)])!;
    expect(bounds.southwest.longitude, 179);
    expect(bounds.northeast.longitude, -175);
    expect(bounds.contains(const LatLng(0, 180)), isTrue);
    expect(bounds.contains(const LatLng(0, 0)), isFalse);
    expect(tripBounds([const LatLng(0, 0)]), isNull);
  });
  testWidgets('seasonal covers fit small cards and large text', (tester) async {
    for (final height in [64.0, 90.0, 200.0]) {
      await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
              child: Center(
                  child: SizedBox(
                      width: 180,
                      height: height,
                      child: const TripDefaultCover(
                          cover: 'winter', label: '아주 긴 핀란드 여행 이름'))))));
      expect(tester.takeException(), isNull);
    }
  });
  testWidgets(
      'storyboard renders every transition at portrait export resolution',
      (tester) async {
    await tester.runAsync(() async {
      final world = await loadTripWorld();
      final story = TripStory([trip('ch', 2025), trip('fi', 2026)]);
      for (final seconds in [0.0, 1.0, 3.8, 7.5]) {
        final recorder = ui.PictureRecorder();
        TripStoryPainter(story, seconds, world, {})
            .paint(Canvas(recorder), const Size(1080, 1920));
        final picture = recorder.endRecording();
        final image = await picture.toImage(1080, 1920);
        expect(image.width, 1080);
        expect(image.height, 1920);
        expect(
            await image.toByteData(format: ui.ImageByteFormat.png), isNotNull);
        image.dispose();
        picture.dispose();
      }
      world.dispose();
    });
    expect(tester.takeException(), isNull);
  });
}

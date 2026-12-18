import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
// google_maps_flutter exposes its view factory through the platform package.
// ignore: depend_on_referenced_packages
import 'package:google_maps_flutter_platform_interface/google_maps_flutter_platform_interface.dart'
    as platform;
import 'package:mileage_thief/travel/trip.dart';
import 'package:mileage_thief/travel/trip_journey.dart';
import 'package:mileage_thief/travel/trip_service.dart';
import 'package:mileage_thief/travel/trip_stop_editor.dart';
import 'package:mileage_thief/travel/trip_stop_video.dart';
import 'package:mileage_thief/travel/trip_widgets.dart';

class _TestMaps extends platform.GoogleMapsFlutterPlatform {
  @override
  Widget buildViewWithConfiguration(
          int creationId, PlatformViewCreatedCallback onPlatformViewCreated,
          {required platform.MapWidgetConfiguration widgetConfiguration,
          platform.MapConfiguration mapConfiguration =
              const platform.MapConfiguration(),
          platform.MapObjects mapObjects = const platform.MapObjects()}) =>
      const SizedBox.expand();
}

Trip _timelineTrip() => Trip(
        id: 'september',
        year: 2025,
        month: 9,
        startDate: '2025-09-20',
        endDate: '2025-10-04',
        route: const [
          TripPoint(47.4, 8.5),
          TripPoint(47.2, 8.43),
          TripPoint(46.9, 8.31, breakBefore: true),
          TripPoint(46.7, 7.85),
        ],
        stops: const [
          TripStop(
              id: 'z',
              lat: 47.4,
              lng: 8.5,
              name: '취리히',
              visitDate: '2025-09-20',
              visitTime: '13:45',
              countryName: '스위스',
              countryId: 'ch',
              routeIndex: 0),
          TripStop(
              id: 'i',
              lat: 46.7,
              lng: 7.85,
              name: '인터라켄',
              countryName: '스위스',
              countryId: 'ch',
              routeIndex: 3,
              clipId: 'mountains',
              videoUrl: 'https://www.youtube.com/watch?v=AbcDE12fg34'),
        ]);

void main() {
  test('edits preserve imported paths, gaps, anchors and point media', () {
    final trip = _timelineTrip()
      ..photos = [const TripPhoto(id: 'lake', stopId: 'i')];
    final edited = trip.copy()..title = '스위스 캠핑카 여행';
    final json = edited.toJson();
    expect((json['route'] as List)[2]['breakBefore'], true);
    expect((json['stops'] as List).last['videoUrl'], trip.stops.last.videoUrl);
    expect((json['stops'] as List).last['clipId'], 'mountains');
    expect((json['stops'] as List).first, containsPair('clipId', null));
    expect((json['stops'] as List).first['routeIndex'], 0);
    expect((json['photos'] as List).single['stopId'], 'i');
    expect(tripMapPaths(edited), [
      [const LatLng(47.4, 8.5), const LatLng(47.2, 8.43)],
      [const LatLng(46.9, 8.31), const LatLng(46.7, 7.85)]
    ]);
    edited.route.clear();
    expect(trip.route.length, 4);
    expect(tripMapPaths(edited).single.length, 2);
  });

  test('MP4 staging rejects over-limit clips, renamed files and QuickTime',
      () async {
    final dir = await Directory.systemTemp.createTemp('trip-clip-test-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/sample.mp4');
    for (final header in ['not mp4', '0000ftypqt  ']) {
      await file.writeAsBytes(header.codeUnits);
      await expectLater(TripClipUpload.prepare(file), throwsFormatException);
    }
    await file.writeAsBytes('0000ftypisom'.codeUnits);
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.truncate(25000000);
      final first = await TripClipUpload.prepare(file);
      expect((await TripClipUpload.prepare(file)).id, isNot(first.id));
      await handle.truncate(25000001);
      await expectLater(TripClipUpload.prepare(file), throwsFormatException);
    } finally {
      await handle.close();
    }
  });

  testWidgets(
      'removing a clip keeps the external link and original trip intact',
      (tester) async {
    final trip = _timelineTrip();
    await tester.pumpWidget(
        MaterialApp(home: TripStopEditor(trip: trip, stop: trip.stops.last)));
    await tester.pumpAndSettle();
    expect(find.text('사진 추가 (0/5)'), findsOneWidget);
    final remove = find.byTooltip('직접 올린 영상 삭제');
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pump();
    expect(find.text('영상 선택'), findsOneWidget);
    expect(find.text(trip.stops.last.videoUrl!), findsOneWidget);
    expect(trip.stops.last.clipId, 'mountains');
    expect(tester.takeException(), isNull);
  });

  test('pin selection snaps to the route across longitude wrap', () {
    expect(
        nearestTripPoint(const [TripPoint(12, 174), TripPoint(12, 179.9)],
            const LatLng(12, -179.9)),
        1);
    expect(nearestTripPoint([], const LatLng(0, 0)), -1);
  });

  test('video links are reduced to supported provider IDs', () {
    for (final url in [
      'https://www.youtube.com/watch?v=AbcDE12fg34&t=7',
      'https://m.youtube.com/shorts/AbcDE12fg34',
      'https://youtube.com/live/AbcDE12fg34?share=123',
      'https://youtu.be/AbcDE12fg34?si=remove'
    ]) {
      final video = TripStopVideo.parse(url)!;
      expect(
          video.url.toString(), 'https://www.youtube.com/watch?v=AbcDE12fg34');
      expect(video.embed.path, '/embed/AbcDE12fg34');
    }
    final reel = TripStopVideo.parse(
        'https://instagram.com/reel/ABC123_xyz/?igsh=drop')!;
    expect(reel.embed.toString(),
        'https://www.instagram.com/reel/ABC123_xyz/embed/');
    for (final invalid in [
      'https://youtube.com.example.org/watch?v=AbcDE12fg34',
      'https://www.instagram.com/p/ABC123_xyz/',
      'https://www.instagram.com/reel/ABC123_xyz/other',
      'https://user:pass@youtube.com/watch?v=AbcDE12fg34',
      'http://youtu.be/AbcDE12fg34',
      'https://youtu.be/AbcDE12fg34/other',
      'https://youtu.be/short',
      'https://vimeo.com/1234',
      'https://example.org/video.mp4'
    ]) {
      expect(TripStopVideo.parse(invalid), isNull, reason: invalid);
    }
  });

  testWidgets('map, playback, selected media and edit controls stay in sync',
      (tester) async {
    final oldMaps = platform.GoogleMapsFlutterPlatform.instance;
    platform.GoogleMapsFlutterPlatform.instance = _TestMaps();
    addTearDown(() => platform.GoogleMapsFlutterPlatform.instance = oldMaps);
    tester.view.physicalSize = const Size(350, 790);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final trip = _timelineTrip();
    Widget app(bool mine) => MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: TripJourney(trip: trip, mine: mine))));
    await tester.pumpWidget(app(true));
    expect(find.textContaining('2025.09.20  13:45'), findsOneWidget);
    expect(find.text('사진·영상 추가'), findsOneWidget);
    expect(tester.widget<GoogleMap>(find.byType(GoogleMap)).polylines,
        hasLength(2));
    await tester.tap(find.text('순서대로 보기'));
    await tester.pump();
    expect(find.text('일시 정지'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('YouTube 재생'), findsOneWidget);
    expect(find.text('직접 올린 영상 재생'), findsOneWidget);
    expect(find.text('인터라켄'), findsOneWidget);
    await tester.tap(find.byTooltip('이전 지점'));
    await tester.pump();
    expect(find.text('YouTube 재생'), findsNothing);
    expect(find.text('직접 올린 영상 재생'), findsNothing);
    expect(find.text('순서대로 보기'), findsOneWidget);
    await tester.pumpWidget(app(false));
    expect(find.text('2025.09.20'), findsOneWidget);
    expect(find.textContaining('13:45'), findsNothing);
    expect(find.text('경로에 지점 추가'), findsNothing);
    expect(find.text('사진·영상 추가'), findsNothing);
    final map = tester.widget<GoogleMap>(find.byType(GoogleMap));
    map.markers.last.onTap!();
    await tester.pump();
    expect(find.text('YouTube 재생'), findsOneWidget);
    expect(find.text('이 지점 편집'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

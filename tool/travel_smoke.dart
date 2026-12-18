// Local simulator QA: uses synthetic journeys; never writes a travel document.
// flutter run -d <simulator> -t tool/travel_smoke.dart
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:mileage_thief/firebase_options.dart';
import 'package:mileage_thief/travel/trip.dart';
import 'package:mileage_thief/travel/trip_editor.dart';
import 'package:mileage_thief/travel/trip_service.dart';
import 'package:mileage_thief/travel/trip_video.dart';
import 'package:mileage_thief/travel/trip_widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await FirebaseAnalytics.instance.setAnalyticsCollectionEnabled(false);
  runApp(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: tripAccent),
          fontFamily: 'NanumGothic'),
      home: const TravelSmoke()));
}

class TravelSmoke extends StatefulWidget {
  const TravelSmoke({super.key});
  @override
  State<TravelSmoke> createState() => _TravelSmokeState();
}

class _TravelSmokeState extends State<TravelSmoke> {
  String _status = '영상 검증 중';
  double _progress = 0;
  final _trip = Trip(
      id: 'local-smoke',
      year: 2025,
      month: 7,
      precision: 'month',
      cover: 'summer',
      stops: [
        const TripStop(
            id: 'zurich',
            countryId: 'ch',
            countryName: '스위스',
            name: '취리히',
            lat: 47.4,
            lng: 8.5)
      ]);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _run() async {
    final watch = Stopwatch()..start();
    final directory = await getApplicationSupportDirectory();
    final result = <String, dynamic>{};
    try {
      final world = await loadTripWorld();
      final cancelled = TripVideoExporter()..cancelled = true;
      try {
        await cancelled.export(TripStory([_trip]), world, {}, (_) {});
        throw StateError('Cancellation did not stop export');
      } on TripVideoCancelled {
        result['cancelled'] = true;
      }
      final path = await TripVideoExporter()
          .export(TripStory([_trip]), world, {}, (value) {
        if (mounted) setState(() => _progress = value);
      });
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawPaint(Paint()..color = Colors.blue);
      for (var x = 0; x < 4096; x += 20) {
        canvas.drawRect(Rect.fromLTWH(x.toDouble(), 200, 10, 2400),
            Paint()..color = Colors.orange);
      }
      final picture = recorder.endRecording();
      final image = await picture.toImage(4096, 3072);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final source = File('${directory.path}/smoke-source.png');
      await source.writeAsBytes(png!.buffer.asUint8List());
      final prepared =
          await TripPhotoService.prepare(source.path, 'local-smoke');
      for (final entry
          in {'full': prepared.fullPath, 'thumb': prepared.thumbPath}.entries) {
        final bytes = await File(entry.value).readAsBytes();
        final codec = await ui.instantiateImageCodec(bytes);
        final decoded = await codec.getNextFrame();
        final edge = decoded.image.width > decoded.image.height
            ? decoded.image.width
            : decoded.image.height;
        if (edge > (entry.key == 'full' ? 2048 : 480) ||
            bytes.length > (entry.key == 'full' ? 2000000 : 80000)) {
          throw StateError('Photo bound exceeded');
        }
        result[entry.key] = {
          'bytes': bytes.length,
          'width': decoded.image.width,
          'height': decoded.image.height
        };
        decoded.image.dispose();
        codec.dispose();
      }
      image.dispose();
      picture.dispose();
      world.dispose();
      await source.delete();
      await TripDraftStore.clearPhotos('local-smoke');
      result.addAll({
        'path': path,
        'bytes': await File(path).length(),
        'elapsedMs': watch.elapsedMilliseconds
      });
      result['success'] = true;
      if (mounted) setState(() => _status = '영상 생성 완료');
    } catch (error, stack) {
      result.addAll({'success': false, 'error': '$error', 'stack': '$stack'});
      if (mounted) setState(() => _status = '오류: $error');
    }
    await File('${directory.path}/travel-smoke.json')
        .writeAsString(jsonEncode(result));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('여행기록 미리보기')),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        Text(_status),
        const SizedBox(height: 12),
        LinearProgressIndicator(value: _progress),
        const SizedBox(height: 24),
        SizedBox(height: 240, child: TripCard(trip: _trip, onTap: () {})),
        const SizedBox(height: 24),
        TripPrimaryButton(
            label: '3단계 등록 살펴보기',
            onPressed: () {
              Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) =>
                          TripEditor(initial: _trip, previewOnly: true)));
            }),
        const SizedBox(height: 12),
        TripPrimaryButton(
            label: '영상 미리보기',
            onPressed: () {
              Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => TripVideoScreen(trips: [_trip])));
            }),
      ]));
}

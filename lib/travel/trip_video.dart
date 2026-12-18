import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../services/analytics_service.dart';
import 'trip.dart';
import 'trip_service.dart';
import 'trip_widgets.dart';

/// Bounded frame streaming keeps the export independent of platform map views.
class TripVideoExporter {
  static const channel = MethodChannel('milecatch/travel_video');
  bool cancelled = false;
  Future<String> export(TripStory story, ui.Picture world,
      Map<String, ui.Image> images, ValueChanged<double> progress) async {
    final output =
        '${(await getTemporaryDirectory()).path}/milecatch-${DateTime.now().millisecondsSinceEpoch}.mp4';
    var started = false;
    try {
      await channel.invokeMethod<void>(
          'start', {'path': output, 'width': 1080, 'height': 1920, 'fps': 30});
      started = true;
      final frames = (story.duration * 30).ceil();
      for (var frame = 0; frame < frames; frame++) {
        if (cancelled) throw const TripVideoCancelled();
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        TripStoryPainter(story, frame / 30, world, images)
            .paint(canvas, const Size(1080, 1920));
        final picture = recorder.endRecording();
        final image = await picture.toImage(1080, 1920);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        picture.dispose();
        if (data == null) throw StateError('영상 장면을 만들지 못했어요.');
        // Wait for native acknowledgement; at most one frame is retained.
        await channel.invokeMethod<void>(
            'frame', {'png': data.buffer.asUint8List(), 'index': frame});
        progress((frame + 1) / frames);
      }
      if (cancelled) throw const TripVideoCancelled();
      await channel.invokeMethod<void>('finish');
      await AnalyticsService.instance.logAction('trip_video_exported');
      return output;
    } catch (_) {
      if (started) {
        try {
          await channel.invokeMethod<void>('cancel');
        } catch (_) {/* Preserve the original export error. */}
      }
      final file = File(output);
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }
}

class TripVideoCancelled implements Exception {
  const TripVideoCancelled();
}

Future<ui.Picture> loadTripWorld() async {
  final shapes =
      jsonDecode(await rootBundle.loadString('asset/travel/world.json'))
          as List;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final paint = Paint()..color = const Color(0xFFDDD8CE);
  for (final polygon in shapes) {
    final coordinates = polygon as List;
    final path = Path();
    for (var i = 0; i < coordinates.length; i++) {
      final p = coordinates[i] as List;
      final x = (p[0] as num).toDouble() + 180;
      final y = 90 - (p[1] as num).toDouble();
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();
    canvas.drawPath(path, paint);
  }
  return recorder.endRecording();
}

class TripStoryPainter extends CustomPainter {
  final TripStory story;
  final double seconds;
  final ui.Picture world;
  final Map<String, ui.Image> images;
  TripStoryPainter(this.story, this.seconds, this.world, this.images);
  void _text(Canvas c, String text, Offset at, double size,
      {Color color = const Color(0xFF312D28),
      double width = 920,
      FontWeight weight = FontWeight.w500,
      int lines = 2}) {
    final p = TextPainter(
        text: TextSpan(
            text: text,
            style: TextStyle(
                fontFamily: 'NanumGothic',
                fontSize: size,
                fontWeight: weight,
                color: color,
                height: 1.3)),
        textDirection: TextDirection.ltr,
        maxLines: lines,
        ellipsis: '…')
      ..layout(maxWidth: width);
    p.paint(c, at);
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 1080, size.height / 1920);
    canvas.drawRect(const Rect.fromLTWH(0, 0, 1080, 1920),
        Paint()..color = const Color(0xFFFAF8F3));
    _text(canvas, 'MILECATCH  /  MY JOURNEYS', const Offset(72, 100), 24,
        color: tripAccent);
    _text(canvas, '나의 여행 이야기', const Offset(72, 164), 64,
        weight: FontWeight.w800);
    final active = story.at(seconds);
    const mapRect = Rect.fromLTWH(55, 340, 970, 600);
    canvas.save();
    canvas.clipRect(mapRect);
    final scale = mapRect.width / 360;
    canvas.translate(mapRect.left, mapRect.top + 40);
    canvas.scale(scale);
    canvas.drawPicture(world);
    canvas.restore();
    Offset point(Trip t) => Offset(
        mapRect.left + (t.stops.first.lng + 180) * scale,
        mapRect.top + 40 + (90 - t.stops.first.lat) * scale);
    final index = active == null ? 0 : story.trips.indexOf(active);
    final progress = ((seconds - 1 - index * 2.8) / .9).clamp(0.0, 1.0);
    for (var i = 0; i <= index && i < story.trips.length; i++) {
      final p = point(story.trips[i]);
      if (i > 0) {
        final a = point(story.trips[i - 1]);
        final end = Offset.lerp(a, p, i == index ? progress : 1)!;
        final paint = Paint()
          ..color = tripAccent.withValues(alpha: .65)
          ..strokeWidth = 5
          ..style = PaintingStyle.stroke;
        // Cross-date-line journeys leave and enter the world edge rather than crossing the entire map.
        if ((a.dx - p.dx).abs() > mapRect.width / 2) {
          final right = a.dx > p.dx;
          final exit =
              Offset(right ? mapRect.right : mapRect.left, (a.dy + p.dy) / 2);
          final entry = Offset(right ? mapRect.left : mapRect.right, exit.dy);
          canvas.drawLine(
              a, Offset.lerp(a, exit, i == index ? progress : 1)!, paint);
          canvas.drawLine(
              entry, Offset.lerp(entry, p, i == index ? progress : 1)!, paint);
        } else {
          canvas.drawLine(a, end, paint);
        }
      }
      canvas.drawCircle(p, i == index ? 20 : 12,
          Paint()..color = tripAccent.withValues(alpha: .15));
      canvas.drawCircle(p, 7, Paint()..color = tripAccent);
    }
    if (active != null) {
      _text(canvas, active.displayTitle, const Offset(72, 936), 48,
          weight: FontWeight.w800);
      _text(
          canvas,
          '${active.dateLabel}${active.state == 'planned' ? ' · 떠날 여행' : ''}',
          const Offset(72, 1010),
          26,
          color: Colors.black54);
      const photoRect = Rect.fromLTWH(72, 1080, 936, 570);
      canvas.save();
      canvas.clipRRect(
          RRect.fromRectAndRadius(photoRect, const Radius.circular(32)));
      final image = images[active.id];
      if (image != null) {
        final fitted = applyBoxFit(
            BoxFit.cover,
            Size(image.width.toDouble(), image.height.toDouble()),
            photoRect.size);
        final source = Alignment.center.inscribe(
            fitted.source,
            Rect.fromLTWH(
                0, 0, image.width.toDouble(), image.height.toDouble()));
        canvas.drawImageRect(image, source, photoRect,
            Paint()..filterQuality = FilterQuality.medium);
      } else {
        canvas.drawRect(
            photoRect,
            Paint()
              ..color = (tripCoverColors[active.cover] ??
                  tripCoverColors['neutral']!));
        _text(canvas, active.stops.first.name,
            Offset(photoRect.left + 48, photoRect.top + 200), 66,
            color: tripAccent, width: 820, weight: FontWeight.w700);
        _text(canvas, '${tripCoverNames[active.cover] ?? '여행'}의 기억',
            Offset(photoRect.left + 48, photoRect.top + 302), 30,
            color: tripAccent);
      }
      canvas.restore();
      _text(canvas, '${index + 1} / ${story.trips.length}',
          const Offset(72, 1700), 24,
          color: Colors.black45);
    }
    _text(canvas, '당신의 여행을 남겨주세요 · 마일캐치', const Offset(72, 1790), 27,
        color: tripAccent);
    canvas.restore();
  }

  @override
  bool shouldRepaint(TripStoryPainter old) =>
      old.seconds != seconds || old.story != story || old.images != images;
}

class TripVideoScreen extends StatefulWidget {
  final List<Trip> trips;
  const TripVideoScreen({super.key, required this.trips});
  @override
  State<TripVideoScreen> createState() => _TripVideoScreenState();
}

class _TripVideoScreenState extends State<TripVideoScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(vsync: this);
  late final List<Trip> _selected = widget.trips
      .where((t) => t.year == DateTime.now().year && t.state == 'completed')
      .take(10)
      .map((t) => t.copy())
      .toList()
    ..sort(Trip.chronological);
  ui.Picture? _world;
  final Map<String, ui.Image> _images = {};
  TripVideoExporter? _exporter;
  bool _loading = false;
  double? _progress;
  String? _output;
  int _loadGeneration = 0;
  @override
  void dispose() {
    _exporter?.cancelled = true;
    _loadGeneration++;
    _animation.dispose();
    // Export owns these buffers until its pending frame is acknowledged.
    if (_exporter == null && !_loading) _releaseBuffers();
    _removeOutput();
    super.dispose();
  }

  void _releaseBuffers() {
    _world?.dispose();
    _world = null;
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
  }

  void _removeOutput() {
    final path = _output;
    _output = null;
    if (path != null) {
      unawaited(File(path).delete().catchError((Object _) => File(path)));
    }
  }

  Future<void> _preview() async {
    final generation = ++_loadGeneration;
    _removeOutput();
    setState(() {
      _loading = true;
      _output = null;
    });
    try {
      _world ??= await loadTripWorld();
      for (final image in _images.values) {
        image.dispose();
      }
      _images.clear();
      for (final trip in _selected) {
        if (trip.photos.isEmpty) continue;
        final data =
            await TripService.image(trip.id, trip.photos.first.id, full: true);
        final codec = await ui.instantiateImageCodec(data, targetWidth: 1080);
        final frame = await codec.getNextFrame();
        codec.dispose();
        if (!mounted || generation != _loadGeneration) {
          frame.image.dispose();
          return;
        }
        _images[trip.id] = frame.image;
      }
      if (mounted) {
        _animation.duration = Duration(
            milliseconds:
                (TripStory(_selected, preserveOrder: true).duration * 1000)
                    .round());
        _animation.repeat();
      }
    } catch (e) {
      if (mounted) {
        _animation.stop();
        _animation.duration = null;
        tripMessage(context, e);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      } else {
        _releaseBuffers();
      }
    }
  }

  Future<void> _export() async {
    if (_world == null) return;
    _animation.stop();
    final exporter = TripVideoExporter();
    _exporter = exporter;
    setState(() => _progress = 0);
    try {
      final output = await exporter.export(
          TripStory(_selected, preserveOrder: true), _world!, _images, (v) {
        if (mounted) setState(() => _progress = v);
      });
      if (mounted) {
        setState(() => _output = output);
      } else {
        await File(output).delete();
      }
    } on TripVideoCancelled {
      /* Cancellation keeps the selected story editable. */
    } catch (e) {
      if (mounted) tripMessage(context, '영상을 만들지 못했어요. 저장 공간을 확인하고 다시 시도해주세요.');
    } finally {
      _exporter = null;
      if (mounted) {
        setState(() => _progress = null);
      } else {
        _releaseBuffers();
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: _progress == null,
      child: Scaffold(
          appBar: AppBar(title: const Text('여행을 영상으로')),
          body: SafeArea(
              child: ListView(padding: const EdgeInsets.all(24), children: [
            const Text('여행을 한 편의 이야기로',
                style: TextStyle(fontSize: 25, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            const Text('최대 10개 · 순서와 대표 사진을 고를 수 있어요.\n영상에는 아래 미리보기의 내용만 담겨요.',
                style: TextStyle(height: 1.6, color: Colors.black54)),
            const SizedBox(height: 20),
            if (_world == null || _animation.duration == null) ...[
              for (final trip
                  in widget.trips.where((t) => t.state != 'cancelled'))
                CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(trip.displayTitle),
                    subtitle: Text(trip.dateLabel),
                    value: _selected.any((t) => t.id == trip.id),
                    onChanged: _loading
                        ? null
                        : (v) => setState(() {
                              if (v == true && _selected.length < 10) {
                                _selected.add(trip.copy());
                              } else if (v != true) {
                                _selected.removeWhere((t) => t.id == trip.id);
                              }
                            })),
              if (_selected.isNotEmpty)
                ReorderableListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _selected.length,
                    onReorder: (a, b) => setState(() {
                          if (b > a) b--;
                          final t = _selected.removeAt(a);
                          _selected.insert(b, t);
                        }),
                    itemBuilder: (context, i) => ListTile(
                        key: ValueKey(_selected[i].id),
                        leading: const Icon(Icons.drag_handle),
                        title: Text('${i + 1}. ${_selected[i].displayTitle}'),
                        trailing: _selected[i].photos.length < 2
                            ? null
                            : TextButton(
                                onPressed: _loading
                                    ? null
                                    : () => setState(() {
                                          final p =
                                              _selected[i].photos.removeAt(0);
                                          _selected[i].photos.add(p);
                                        }),
                                child: const Text('사진 바꾸기')))),
              TripPrimaryButton(
                  label: '영상 미리보기',
                  busy: _loading,
                  onPressed: _selected.isEmpty ? null : _preview),
            ] else ...[
              Center(
                  child: SizedBox(
                      width:
                          math.min(MediaQuery.sizeOf(context).width - 48, 320),
                      child: AspectRatio(
                          aspectRatio: 9 / 16,
                          child: ClipRRect(
                              borderRadius: BorderRadius.circular(20),
                              child: AnimatedBuilder(
                                  animation: _animation,
                                  builder: (context, _) => CustomPaint(
                                      painter: TripStoryPainter(
                                          TripStory(_selected,
                                              preserveOrder: true),
                                          _animation.value *
                                              TripStory(_selected).duration,
                                          _world!,
                                          _images))))))),
              const SizedBox(height: 20),
              if (_progress != null) ...[
                LinearProgressIndicator(value: _progress),
                const SizedBox(height: 12),
                Text('영상을 만들고 있어요 · ${(_progress! * 100).round()}%'),
                TextButton(
                    onPressed: () => _exporter?.cancelled = true,
                    child: const Text('취소')),
              ] else if (_output != null) ...[
                TripPrimaryButton(
                    label: '사진 앱에 저장',
                    onPressed: () async {
                      try {
                        await TripVideoExporter.channel
                            .invokeMethod<void>('save', {'path': _output});
                        if (context.mounted) tripMessage(context, '영상이 저장됐어요.');
                      } catch (_) {
                        if (context.mounted) {
                          tripMessage(
                              context, '사진 저장 권한을 확인해주세요. 공유 버튼으로도 저장할 수 있어요.');
                        }
                      }
                    }),
                TextButton.icon(
                    icon: const Icon(Icons.ios_share),
                    label: const Text('영상 공유하기'),
                    onPressed: () => SharePlus.instance.share(ShareParams(
                        files: [XFile(_output!, mimeType: 'video/mp4')],
                        sharePositionOrigin: Rect.fromLTWH(
                            0, 0, MediaQuery.sizeOf(context).width, 80)))),
              ] else
                TripPrimaryButton(label: '영상 만들기', onPressed: _export),
              if (_progress == null)
                TextButton(
                    onPressed: () => setState(() {
                          _animation.stop();
                          _animation.duration = null;
                          _removeOutput();
                        }),
                    child: const Text('여행 다시 고르기')),
            ],
          ]))));
}

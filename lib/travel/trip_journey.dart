import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:uuid/uuid.dart';
import 'trip.dart';
import 'trip_clip_player.dart';
import 'trip_stop_editor.dart';
import 'trip_stop_video.dart';
import 'trip_widgets.dart';

/// Snap to an actual coordinate, including when a route crosses the date line.
int nearestTripPoint(List<TripPoint> route, LatLng tap) {
  final latScale = math.cos(tap.latitude * math.pi / 180);
  var distance = double.infinity;
  var nearest = -1;
  for (final (index, point) in route.indexed) {
    final y = point.lat - tap.latitude;
    final x = ((point.lng - tap.longitude + 540) % 360 - 180) * latScale;
    final d = x * x + y * y;
    if (d < distance) {
      nearest = index;
      distance = d;
    }
  }
  return nearest;
}

void openTripPhoto(BuildContext context, Trip trip, int index) {
  Navigator.push(
      context,
      MaterialPageRoute(
          builder: (_) => Scaffold(
              backgroundColor: Colors.black,
              appBar: AppBar(
                  backgroundColor: Colors.black, foregroundColor: Colors.white),
              body: InteractiveViewer(
                  minScale: 1,
                  maxScale: 5,
                  child: SizedBox.expand(
                      child: TripCover(
                          trip: trip,
                          full: true,
                          fit: BoxFit.contain,
                          photoIndex: index))))));
}

class TripJourney extends StatefulWidget {
  final Trip trip;
  final bool mine;
  const TripJourney({super.key, required this.trip, required this.mine});
  @override
  State<TripJourney> createState() => _TripJourneyState();
}

class _TripJourneyState extends State<TripJourney> {
  Timer? _timer;
  String? _selection;
  bool _pointPicking = false;
  bool _focus = false;

  Trip get _trip => widget.trip;
  int get _index =>
      math.max(0, _trip.stops.indexWhere((s) => s.id == _selection));
  bool get _playing => _timer != null;

  @override
  void didUpdateWidget(TripJourney oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trip != widget.trip) {
      _stop();
      if (!widget.mine || _trip.stops.length >= 30) _pointPicking = false;
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _select(TripStop stop, {bool fromPlayback = false}) {
    setState(() {
      if (!fromPlayback) _stop();
      _selection = stop.id;
      _focus = true;
      _pointPicking = false;
    });
  }

  void _play() {
    if (_playing) {
      setState(_stop);
      return;
    }
    if (_trip.stops.length < 2) return;
    final first = _index == _trip.stops.length - 1 ? 0 : _index;
    _select(_trip.stops[first]);
    _timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent != true ||
          _index + 1 >= _trip.stops.length) {
        setState(_stop);
        return;
      }
      _select(_trip.stops[_index + 1], fromPlayback: true);
    });
  }

  Future<void> _edit(TripStop stop) async {
    setState(() {
      _stop();
      _pointPicking = false;
    });
    final saved = await Navigator.push<String>(
        context,
        MaterialPageRoute(
            builder: (_) => TripStopEditor(trip: _trip, stop: stop)));
    if (saved != null && mounted) {
      setState(() {
        _selection = saved;
        _focus = true;
      });
    }
  }

  void _addPoint(LatLng tap) {
    final index = nearestTripPoint(_trip.route, tap);
    if (index < 0 || !_pointPicking || !widget.mine) return;
    final existing =
        _trip.stops.where((s) => s.routeIndex == index).firstOrNull;
    if (existing != null) {
      _select(existing);
      _edit(existing);
      return;
    }
    final point = _trip.route[index];
    final nearby = _trip.stops.where((s) => s.routeIndex != null).toList()
      ..sort((a, b) => (a.routeIndex! - index)
          .abs()
          .compareTo((b.routeIndex! - index).abs()));
    final country = nearby.firstOrNull ?? _trip.stops.first;
    _edit(TripStop(
        id: const Uuid().v4(),
        name: '',
        countryId: country.countryId,
        countryName: country.countryName,
        lat: point.lat,
        lng: point.lng,
        routeIndex: index));
  }

  @override
  Widget build(BuildContext context) {
    if (_trip.stops.isEmpty) return const SizedBox.shrink();
    final index = _index;
    final stop = _trip.stops[index];
    final photos = _trip.photos.indexed.where((e) => e.$2.stopId == stop.id);
    final video = TripStopVideo.parse(stop.videoUrl);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        const Expanded(
            child: Text('여행의 흐름',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700))),
        if (_trip.stops.length > 1)
          TextButton.icon(
              onPressed: _play,
              icon: Icon(
                  _playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
              label: Text(_playing ? '일시 정지' : '순서대로 보기')),
      ]),
      const SizedBox(height: 8),
      if (_trip.route.isEmpty && _trip.stops.length > 1)
        const Padding(
            padding: EdgeInsets.only(bottom: 10),
            child: Text('점 사이의 선은 방문 순서를 나타내요.',
                style: TextStyle(fontSize: 13, color: Colors.black54))),
      ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: SizedBox(
              height: 255,
              child: Stack(fit: StackFit.expand, children: [
                TripMap(
                    trips: [_trip],
                    selectedId: _trip.id,
                    detail: true,
                    onSelectStop: (s) => _pointPicking ? _edit(s) : _select(s),
                    selectedStopId: _focus ? stop.id : null,
                    onPickPoint: _pointPicking ? _addPoint : null),
                if (_focus)
                  Positioned(
                      top: 10,
                      right: 10,
                      child: IconButton.filledTonal(
                          tooltip: '전체 경로 보기',
                          style: IconButton.styleFrom(
                              backgroundColor: Colors.white),
                          onPressed: () => setState(() {
                                _stop();
                                _focus = false;
                              }),
                          icon: const Icon(Icons.zoom_out_map,
                              color: tripAccent))),
              ]))),
      if (widget.mine && _trip.route.isNotEmpty && _trip.stops.length < 30)
        Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                onPressed: () => setState(() {
                      _stop();
                      _pointPicking = !_pointPicking;
                      if (_pointPicking) _focus = false;
                    }),
                icon: Icon(_pointPicking
                    ? Icons.close
                    : Icons.add_location_alt_outlined),
                label: Text(_pointPicking ? '지점 추가 취소' : '경로에 지점 추가'))),
      if (_pointPicking)
        const Text('지도에서 원하는 위치를 누르면 가장 가까운 경로 지점에 기록을 남길 수 있어요.',
            style: TextStyle(color: tripAccent, height: 1.5)),
      const SizedBox(height: 8),
      DecoratedBox(
          decoration: BoxDecoration(
              color: const Color(0xfff8f6f2),
              borderRadius: BorderRadius.circular(18)),
          child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(children: [
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                            Text(
                                '${index + 1} / ${_trip.stops.length}  ·  ${stop.countryName}',
                                style: const TextStyle(
                                    color: tripAccent, fontSize: 12)),
                            if (stop.visitDate != null)
                              Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                      [
                                        stop.visitDate!.replaceAll('-', '.'),
                                        if (widget.mine &&
                                            stop.visitTime != null)
                                          stop.visitTime!
                                      ].join('  '),
                                      style: const TextStyle(
                                          fontSize: 12,
                                          color: Colors.black54))),
                            const SizedBox(height: 4),
                            Text(stop.name,
                                style: const TextStyle(
                                    fontSize: 17, fontWeight: FontWeight.bold)),
                          ])),
                      if (_trip.stops.length > 1) ...[
                        IconButton(
                            tooltip: '이전 지점',
                            icon: const Icon(Icons.chevron_left),
                            onPressed: index == 0
                                ? null
                                : () => _select(_trip.stops[index - 1])),
                        IconButton(
                            tooltip: '다음 지점',
                            icon: const Icon(Icons.chevron_right),
                            onPressed: index + 1 == _trip.stops.length
                                ? null
                                : () => _select(_trip.stops[index + 1])),
                      ]
                    ]),
                    if (photos.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      GridView.count(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          crossAxisCount: photos.length.clamp(1, 3),
                          childAspectRatio: photos.length == 1 ? 1.85 : 1,
                          mainAxisSpacing: 6,
                          crossAxisSpacing: 6,
                          children: [
                            for (final (i, photo) in photos)
                              Semantics(
                                  label: '${stop.name} 사진 크게 보기',
                                  button: true,
                                  child: GestureDetector(
                                      onTap: () {
                                        setState(_stop);
                                        openTripPhoto(context, _trip, i);
                                      },
                                      child: ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          child: TripCover(
                                              key: ValueKey(photo.id),
                                              trip: _trip,
                                              photoIndex: i)))),
                          ]),
                    ],
                    if (stop.clipId != null)
                      FilledButton.tonalIcon(
                          onPressed: () {
                            setState(_stop);
                            TripClipPlayer.open(context, _trip, stop.clipId!);
                          },
                          icon: const Icon(Icons.play_circle_filled_outlined),
                          label: const Text('직접 올린 영상 재생')),
                    if (video != null)
                      FilledButton.tonalIcon(
                          onPressed: () {
                            setState(_stop);
                            video.play(context);
                          },
                          icon: const Icon(Icons.play_circle_outline),
                          label: Text(
                              '${video.reel ? 'Instagram 릴스' : 'YouTube'} 재생')),
                    if (widget.mine)
                      TextButton.icon(
                          onPressed: () => _edit(stop),
                          icon: const Icon(Icons.add_photo_alternate_outlined),
                          label: Text(photos.isEmpty &&
                                  video == null &&
                                  stop.clipId == null
                              ? '사진·영상 추가'
                              : '이 지점 편집')),
                  ]))),
      if (_trip.stops.length > 1)
        Padding(
            padding: const EdgeInsets.only(top: 12),
            child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  for (final (i, item) in _trip.stops.indexed)
                    Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                            label: Text('${i + 1}. ${item.name}'),
                            selected: i == index,
                            showCheckmark: false,
                            onSelected: (_) => _select(item))),
                ]))),
    ]);
  }
}

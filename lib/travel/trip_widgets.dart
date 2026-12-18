import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'trip.dart';
import 'trip_service.dart';

const tripAccent = Color(0xFF74512D);
const tripCoverNames = {
  'neutral': '여행',
  'spring': '봄',
  'summer': '여름',
  'autumn': '가을',
  'winter': '겨울'
};
const tripCoverColors = {
  'neutral': Color(0xFFEDE5D9),
  'spring': Color(0xFFF6E6EA),
  'summer': Color(0xFFDCEEF2),
  'autumn': Color(0xFFF3E2CF),
  'winter': Color(0xFFE5EAF2)
};

void tripMessage(BuildContext context, Object error) {
  var message = error.toString();
  if (message.contains('permission-denied')) {
    message = '아직 이용할 수 없거나 접근 권한이 없어요.';
  }
  if (message.contains('unavailable') || message.contains('SocketException')) {
    message = '연결을 확인하고 다시 시도해주세요.';
  }
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

class TripCover extends StatefulWidget {
  final Trip trip;
  final bool full;
  final int photoIndex;
  final BoxFit fit;
  const TripCover(
      {super.key,
      required this.trip,
      this.full = false,
      this.photoIndex = 0,
      this.fit = BoxFit.cover});
  @override
  State<TripCover> createState() => _TripCoverState();
}

class _TripCoverState extends State<TripCover> {
  Uint8List? _bytes;
  int _request = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(TripCover old) {
    super.didUpdateWidget(old);
    if (old.trip.id != widget.trip.id ||
        old.photoIndex != widget.photoIndex ||
        old.trip.photos.map((p) => p.id).join() !=
            widget.trip.photos.map((p) => p.id).join() ||
        old.full != widget.full) {
      _load();
    }
  }

  Future<void> _load() async {
    final request = ++_request;
    _bytes = null;
    final photos = widget.trip.photos;
    if (photos.isEmpty || widget.photoIndex >= photos.length) return;
    final id = photos[widget.photoIndex].id;
    try {
      final small = await TripService.image(widget.trip.id, id);
      if (!mounted || request != _request) return;
      setState(() => _bytes = small);
      if (widget.full) {
        final large = await TripService.image(widget.trip.id, id, full: true);
        if (mounted && request == _request) setState(() => _bytes = large);
      }
    } catch (_) {/* Retain the small image or the intentional default cover. */}
  }

  @override
  Widget build(BuildContext context) => _bytes != null
      ? Image.memory(_bytes!,
          fit: widget.fit,
          width: double.infinity,
          height: double.infinity,
          gaplessPlayback: true,
          excludeFromSemantics: true)
      : TripDefaultCover(
          cover: widget.trip.cover,
          label: widget.trip.stops.firstOrNull?.name ?? '나의 여행');
}

class TripDefaultCover extends StatelessWidget {
  final String cover, label;
  const TripDefaultCover(
      {super.key, required this.cover, this.label = '나의 여행'});
  @override
  Widget build(BuildContext context) => ColoredBox(
        color: tripCoverColors[cover] ?? tripCoverColors['neutral']!,
        child: LayoutBuilder(
            builder: (context, constraints) => Padding(
                  padding: EdgeInsets.all(constraints.maxHeight < 90 ? 8 : 16),
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                            switch (cover) {
                              'winter' => Icons.ac_unit_rounded,
                              'summer' => Icons.wb_sunny_outlined,
                              'spring' => Icons.local_florist_outlined,
                              'autumn' => Icons.park_outlined,
                              _ => Icons.explore_outlined
                            },
                            size: constraints.maxHeight < 120 ? 24 : 42,
                            color: tripAccent),
                        if (constraints.maxHeight >= 90) ...[
                          const SizedBox(height: 8),
                          Text(label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w700,
                                  color: tripAccent)),
                        ],
                        if (constraints.maxHeight >= 160) ...[
                          const SizedBox(height: 6),
                          Text('${tripCoverNames[cover] ?? '여행'}의 기억',
                              style: const TextStyle(
                                  color: tripAccent, fontSize: 13)),
                          const SizedBox(height: 12),
                          const Text('기본 표지',
                              style: TextStyle(
                                  color: Colors.black45, fontSize: 11)),
                        ],
                      ]),
                )),
      );
}

class TripCard extends StatelessWidget {
  final Trip trip;
  final VoidCallback onTap;
  const TripCard({super.key, required this.trip, required this.onTap});
  @override
  Widget build(BuildContext context) => Semantics(
      button: true,
      label: '${trip.displayTitle}, ${trip.dateLabel}',
      child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFFECEAE6))),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                  child: SizedBox(
                      width: double.infinity, child: TripCover(trip: trip))),
              Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(trip.displayTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 17)),
                        const SizedBox(height: 6),
                        Text(trip.dateLabel,
                            maxLines: 1,
                            style: const TextStyle(
                                fontSize: 12, color: Colors.black54)),
                        const SizedBox(height: 6),
                        Text(
                            trip.authorName.isEmpty
                                ? trip.statusLabel()
                                : '${trip.authorName} · ${trip.publicStatusLabel()}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: tripAccent, fontSize: 12)),
                      ])),
            ]),
          )));
}

/// The smallest longitude interval may cross the date line.
LatLngBounds? tripBounds(List<LatLng> points) {
  if (points.length < 2) return null;
  final lons = points.map((p) => p.longitude).toList()..sort();
  var gap = -1.0, index = 0;
  for (var i = 0; i < lons.length; i++) {
    final next = i == lons.length - 1 ? lons.first + 360 : lons[i + 1];
    if (next - lons[i] > gap) {
      gap = next - lons[i];
      index = i;
    }
  }
  final latitudes = points.map((p) => p.latitude).toList()..sort();
  return LatLngBounds(
      southwest: LatLng(latitudes.first, lons[(index + 1) % lons.length]),
      northeast: LatLng(latitudes.last, lons[index]));
}

/// Keep older manually entered trips as visit order, never bridge a gap in GPS data.
Iterable<List<LatLng>> tripMapPaths(Trip trip) sync* {
  if (trip.route.isEmpty) {
    if (trip.stops.length > 1) {
      yield trip.stops.map((s) => LatLng(s.lat, s.lng)).toList();
    }
    return;
  }
  var path = <LatLng>[];
  for (final point in trip.route) {
    if (point.breakBefore) {
      if (path.length > 1) yield path;
      path = [];
    }
    path.add(LatLng(point.lat, point.lng));
  }
  if (path.length > 1) yield path;
}

class TripMap extends StatefulWidget {
  final List<Trip> trips;
  final String? selectedId;
  final bool detail;
  final bool community;
  final ValueChanged<String>? onSelect;
  final String? selectedStopId;
  final ValueChanged<TripStop>? onSelectStop;
  final ValueChanged<LatLng>? onPickPoint;
  const TripMap(
      {super.key,
      required this.trips,
      this.selectedId,
      this.detail = false,
      this.community = false,
      this.selectedStopId,
      this.onSelectStop,
      this.onPickPoint,
      this.onSelect});
  @override
  State<TripMap> createState() => _TripMapState();
}

class _TripMapState extends State<TripMap> {
  GoogleMapController? _controller;
  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(TripMap old) {
    super.didUpdateWidget(old);
    if (old.selectedId != widget.selectedId ||
        old.selectedStopId != widget.selectedStopId ||
        old.trips.length != widget.trips.length ||
        old.trips.indexed.any((entry) => entry.$2 != widget.trips[entry.$1])) {
      _focus();
    }
  }

  Future<void> _focus() async {
    final selected =
        widget.trips.where((t) => t.id == widget.selectedId).firstOrNull ??
            (widget.trips.length == 1 ? widget.trips.first : null);
    final focusedStop =
        selected?.stops.where((s) => s.id == widget.selectedStopId).firstOrNull;
    final stops = selected?.stops ??
        widget.trips
            .expand((t) => widget.community ? t.stops : t.stops.take(1))
            .toList();
    final points = [
      for (final s in stops) LatLng(s.lat, s.lng),
      if (selected != null)
        for (final p in selected.route) LatLng(p.lat, p.lng)
    ];
    if (points.isEmpty || _controller == null) return;
    try {
      if (focusedStop != null) {
        await _controller!.animateCamera(CameraUpdate.newLatLngZoom(
            LatLng(focusedStop.lat, focusedStop.lng), 12));
        return;
      }
      final unique = points.toSet().toList();
      final bounds = tripBounds(unique);
      await _controller!.animateCamera(bounds == null
          ? CameraUpdate.newLatLngZoom(points.first, widget.detail ? 7 : 4)
          : CameraUpdate.newLatLngBounds(bounds, 56));
    } catch (_) {
      /* The platform map may have been disposed during navigation. */
    }
  }

  @override
  Widget build(BuildContext context) {
    final trips = [...widget.trips]..sort(Trip.chronological);
    final markers = <Marker>{};
    final lines = <Polyline>{};
    for (final trip in trips) {
      final showRoute =
          widget.detail || trip.id == widget.selectedId || trips.length == 1;
      final stops =
          showRoute || widget.community ? trip.stops : trip.stops.take(1);
      for (final stop in stops) {
        markers.add(Marker(
            markerId: MarkerId('${trip.id}/${stop.id}'),
            position: LatLng(stop.lat, stop.lng),
            infoWindow: InfoWindow(
                title: stop.name,
                snippet: widget.community
                    ? '${trip.authorName} · ${trip.publicStatusLabel()}'
                    : trip.displayTitle),
            icon: BitmapDescriptor.defaultMarkerWithHue(
                widget.community && trip.isTraveling()
                    ? BitmapDescriptor.hueGreen
                    : stop.id == widget.selectedStopId
                        ? BitmapDescriptor.hueRed
                        : trip.state == 'planned'
                            ? BitmapDescriptor.hueAzure
                            : BitmapDescriptor.hueOrange),
            consumeTapEvents: widget.onSelectStop != null,
            onTap: () {
              widget.onSelect?.call(trip.id);
              widget.onSelectStop?.call(stop);
            }));
      }
      if (showRoute) {
        for (final (index, path) in tripMapPaths(trip).indexed) {
          lines.add(Polyline(
              polylineId: PolylineId('${trip.id}/$index'),
              color: tripAccent,
              width: 4,
              geodesic: trip.route.isEmpty,
              patterns: trip.state == 'planned'
                  ? [PatternItem.dash(14), PatternItem.gap(8)]
                  : const [],
              points: path));
        }
      }
    }
    if (!widget.community &&
        !widget.detail &&
        trips.length > 1 &&
        widget.selectedId == null) {
      final completed =
          trips.where((t) => t.state == 'completed' && t.stops.isNotEmpty);
      lines.add(Polyline(
          polylineId: const PolylineId('chronology'),
          color: tripAccent.withValues(alpha: .45),
          width: 3,
          geodesic: true,
          points: completed
              .map((t) => LatLng(t.stops.first.lat, t.stops.first.lng))
              .toList()));
    }
    return GoogleMap(
        initialCameraPosition:
            const CameraPosition(target: LatLng(28, 30), zoom: 1.2),
        onMapCreated: (c) {
          _controller = c;
          _focus();
        },
        markers: markers,
        polylines: lines,
        onTap: widget.onPickPoint,
        myLocationButtonEnabled: false,
        zoomControlsEnabled: false,
        mapToolbarEnabled: false);
  }
}

class TripPrimaryButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  const TripPrimaryButton(
      {super.key, required this.label, this.onPressed, this.busy = false});
  @override
  Widget build(BuildContext context) => SizedBox(
      width: double.infinity,
      height: 54,
      child: FilledButton(
          style: FilledButton.styleFrom(
              backgroundColor: tripAccent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16))),
          onPressed: busy ? null : onPressed,
          child: busy
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Text(label,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700))));
}

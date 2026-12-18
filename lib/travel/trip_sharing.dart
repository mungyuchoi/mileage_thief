import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'trip.dart';
import 'trip_service.dart';
import 'trip_widgets.dart';

class TripShareControls extends StatelessWidget {
  final Trip trip;
  final VoidCallback? review, unpublish;
  const TripShareControls(
      {super.key,
      required this.trip,
      required this.review,
      required this.unpublish});

  @override
  Widget build(BuildContext context) {
    final shared = trip.visibility == 'public';
    return Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Semantics(
                label: '이 여행 공개',
                child: Switch(
                    value: shared,
                    onChanged: (shared ? unpublish : review) == null
                        ? null
                        : (value) =>
                            value ? review?.call() : unpublish?.call())),
            if (shared)
              TextButton(onPressed: review, child: const Text('공개 설정'))
            else
              const Text('나만 보기'),
          ]),
          TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(
                    ClipboardData(text: TripService.tripLink(trip)));
                if (context.mounted) {
                  tripMessage(
                      context,
                      shared
                          ? '공개 여행 링크를 복사했어요.'
                          : '로그인한 내 계정에서만 볼 수 있는 링크를 복사했어요.');
                }
              },
              icon: const Icon(Icons.link, size: 20),
              label: const Text('링크 복사')),
        ]);
  }
}

/// Review public fields with a persistent confirmation button, even for an
/// album with hundreds of photo choices. Dismissing returns no selection.
class TripPublicationSheet extends StatefulWidget {
  final Trip trip;
  const TripPublicationSheet({super.key, required this.trip});
  @override
  State<TripPublicationSheet> createState() => _TripPublicationSheetState();
}

class _TripPublicationSheetState extends State<TripPublicationSheet> {
  late final fields = <String>{
    if (widget.trip.visibility == 'public') ...widget.trip.publishFields,
  };
  late final photoKeys = [for (final p in widget.trip.photos) 'photo:${p.id}'];

  @override
  Widget build(BuildContext context) {
    final trip = widget.trip;
    final preview = trip.copy()
      ..photos =
          trip.photos.where((p) => fields.contains('photo:${p.id}')).toList();
    if (!fields.contains('exactDates')) {
      preview.precision = trip.month == null ? 'year' : 'month';
      preview.startDate = null;
      preview.endDate = null;
    }
    final stopNames = {for (final s in trip.stops) s.id: s.name};
    return SafeArea(
        child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .85,
            child: Column(children: [
              Expanded(
                  child: ListView(
                      padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
                      children: [
                    const Text('이 모습으로 공개돼요',
                        style: TextStyle(
                            fontSize: 24, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 16),
                    SizedBox(
                        height: 215,
                        child: TripCard(trip: preview, onTap: () {})),
                    const SizedBox(height: 12),
                    const Text(
                        '모두의 여행 지도와 목록에 작성자 이름, 제목, 여행 상태, 연월, 방문지 이름과 좌표가 공개돼요. 정확한 날짜까지 공유하면 일정에 따라 여행 중으로 표시돼요.',
                        style: TextStyle(height: 1.5)),
                    if (photoKeys.length > 1)
                      CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                              '사진 전체 선택 (${preview.photos.length}/${photoKeys.length})',
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold)),
                          value: preview.photos.length == photoKeys.length,
                          onChanged: (v) => setState(() {
                                if (v == true) {
                                  fields.addAll(photoKeys);
                                } else {
                                  fields.removeAll(photoKeys);
                                }
                              })),
                    for (final entry in <String, String>{
                      if (trip.precision == 'range')
                        'exactDates': '정확한 여행 날짜와 방문일',
                      if (trip.route.isNotEmpty) 'route': '타임라인의 실제 이동 경로',
                      if (trip.companions.isNotEmpty)
                        'companions': '함께한 사람 · ${trip.companions}',
                      if (trip.memo.isNotEmpty) 'memo': '기억 · ${trip.memo}',
                      if (trip.airline.isNotEmpty)
                        'airline': '항공사 · ${trip.airline}',
                      if (trip.cabin.isNotEmpty)
                        'cabin': '좌석 등급 · ${trip.cabin}',
                      if (trip.miles.isNotEmpty)
                        'miles': '사용 마일 · ${trip.miles}',
                      if (trip.links.isNotEmpty)
                        'links': '관련 링크 ${trip.links.length}개',
                      for (final stop in trip.stops)
                        if (stop.videoUrl != null)
                          'video:${stop.id}': '${stop.name} · 외부 영상 링크',
                      for (final stop in trip.stops)
                        if (stop.clipId != null)
                          'clip:${stop.id}': '${stop.name} · 직접 올린 영상',
                    }.entries)
                      _option(entry.key, entry.value),
                    for (final (i, photo) in trip.photos.indexed)
                      _option(photoKeys[i],
                          '${stopNames[photo.stopId] ?? '여행'} · 사진 ${i + 1}',
                          secondary: SizedBox.square(
                              dimension: 48,
                              child: TripCover(trip: trip, photoIndex: i))),
                  ])),
              Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                  child: TripPrimaryButton(
                      label: '선택한 내용 공개하기',
                      onPressed: () =>
                          Navigator.pop(context, fields.toList()))),
            ])));
  }

  Widget _option(String field, String label, {Widget? secondary}) =>
      CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          secondary: secondary,
          value: fields.contains(field),
          onChanged: (v) => setState(
              () => v == true ? fields.add(field) : fields.remove(field)));
}

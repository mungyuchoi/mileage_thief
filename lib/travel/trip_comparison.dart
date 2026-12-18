import 'package:flutter/material.dart';

import 'trip.dart';
import 'trip_widgets.dart';

/// A private, local comparison of two entries already in the owner's list.
class TripCompareButton extends StatelessWidget {
  final List<Trip> trips;
  final Trip first;
  const TripCompareButton(
      {super.key, required this.trips, required this.first});

  String _days(Trip trip) {
    if (trip.precision != 'range' ||
        trip.startDate == null ||
        trip.endDate == null) {
      return '—';
    }
    final from = DateTime.tryParse('${trip.startDate}T00:00:00Z');
    final to = DateTime.tryParse('${trip.endDate}T00:00:00Z');
    if (from == null || to == null || to.isBefore(from)) return '—';
    return '${to.difference(from).inDays + 1}일';
  }

  String _countries(Trip trip) {
    final count = trip.stops
        .map((s) => s.countryId)
        .where((id) => id.isNotEmpty && id != 'zz')
        .toSet()
        .length;
    return count == 0 ? '—' : '$count개국';
  }

  @override
  Widget build(BuildContext context) {
    if (trips.length < 2) return const SizedBox.shrink();
    return TextButton.icon(
        onPressed: () => _open(context),
        icon: const Icon(Icons.compare_arrows_rounded, size: 19),
        label: const Text('두 여행 비교'));
  }

  void _open(BuildContext context) {
    final pair = [first, trips.firstWhere((item) => item.id != first.id)];
    showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => StatefulBuilder(builder: (context, update) {
              Widget selector(int i) {
                final options = trips.where((t) => t.id != pair[1 - i].id);
                return DecoratedBox(
                    decoration: BoxDecoration(
                        color: const Color(0xfff4efe8),
                        borderRadius: BorderRadius.circular(12)),
                    child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        child: DropdownButtonHideUnderline(
                            child: DropdownButton<Trip>(
                                isExpanded: true,
                                iconSize: options.length > 1 ? 20 : 0,
                                menuWidth:
                                    MediaQuery.sizeOf(context).width * .75,
                                menuMaxHeight: 380,
                                itemHeight: null,
                                value: pair[i],
                                selectedItemBuilder: (_) => [
                                      for (final t in options)
                                        Align(
                                            alignment: Alignment.centerLeft,
                                            child: Text(t.displayTitle,
                                                maxLines: 3,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 15,
                                                    color: tripAccent,
                                                    fontWeight:
                                                        FontWeight.w700))),
                                    ],
                                items: [
                                  for (final t in options)
                                    DropdownMenuItem(
                                        value: t,
                                        child: ListTile(
                                            contentPadding: EdgeInsets.zero,
                                            title: Text(t.displayTitle),
                                            subtitle: Text(t.dateLabel)))
                                ],
                                onChanged: options.length > 1
                                    ? (t) {
                                        if (t != null) {
                                          update(() => pair[i] = t);
                                        }
                                      }
                                    : null))));
              }

              Widget metric(String label, String Function(Trip) value) =>
                  Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(children: [
                        SizedBox(
                            width: 64,
                            child: Text(label,
                                style: const TextStyle(color: Colors.black54))),
                        for (final trip in pair)
                          Expanded(
                              child: Text(value(trip),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                      height: 1.5,
                                      fontWeight: FontWeight.w600))),
                      ]));
              return SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('두 여행 비교',
                                style: TextStyle(
                                    fontSize: 22, fontWeight: FontWeight.w800)),
                            const SizedBox(height: 16),
                            Row(children: [
                              const SizedBox(width: 64),
                              Expanded(child: selector(0)),
                              const SizedBox(width: 6),
                              Expanded(child: selector(1))
                            ]),
                            metric('날짜',
                                (t) => t.dateLabel.replaceFirst(' – ', '\n')),
                            const Divider(height: 1),
                            metric('기간', _days),
                            metric('국가', _countries),
                            metric('방문지', (t) => '${t.stops.length}곳'),
                            metric('사진', (t) => '${t.photos.length}장'),
                            const SizedBox(height: 8),
                            TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: const Text('닫기')),
                          ])));
            }));
  }
}

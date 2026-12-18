import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mileage_thief/travel/trip.dart';
import 'package:mileage_thief/travel/trip_comparison.dart';

Trip sample(String id, {String? start, String? end}) => Trip(
        id: id,
        title: id,
        year: 2024,
        startDate: start,
        endDate: end,
        precision: start == null ? 'year' : 'range',
        stops: const [
          TripStop(
              id: 'a',
              countryId: 'ch',
              countryName: '스위스',
              name: '베른',
              lat: 47,
              lng: 7),
          TripStop(
              id: 'b',
              countryId: 'ch',
              countryName: '스위스',
              name: '루체른',
              lat: 47,
              lng: 8),
        ]);

void main() {
  testWidgets(
      'private comparison needs two journeys and counts inclusive days without inventing dates',
      (t) async {
    t.view.physicalSize = const Size(320, 610);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final a = sample('아주 긴 이름의 여행 기록을 비교해 봅니다',
        start: '2024-02-28', end: '2024-03-01');
    final b = sample('2024 여행');
    Widget app(List<Trip> trips) => MaterialApp(
        home: Scaffold(body: TripCompareButton(trips: trips, first: a)));
    await t.pumpWidget(app([a]));
    expect(find.text('두 여행 비교'), findsNothing);
    await t.pumpWidget(app([a, b]));
    await t.tap(find.text('두 여행 비교'));
    await t.pumpAndSettle();
    expect(find.text('3일'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    expect(find.text('1개국'), findsNWidgets(2));
    expect(find.text('2곳'), findsNWidgets(2));
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'selecting a different trip updates metrics and keeps the other choice distinct',
      (t) async {
    final a = sample('첫 여행');
    final b = sample('두 번째 여행');
    final c = sample('세 번째 여행', start: '2024-05-10', end: '2024-05-10')
      ..photos = [const TripPhoto(id: 'photo')];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: TripCompareButton(trips: [a, b, c], first: a))));
    await t.tap(find.text('두 여행 비교'));
    await t.pumpAndSettle();
    await t.tap(find.byType(DropdownButton<Trip>).last);
    await t.pumpAndSettle();
    await t.tap(find.text('세 번째 여행').last);
    await t.pumpAndSettle();
    expect(find.text('1장'), findsOneWidget);
    expect(find.text('1일'), findsOneWidget);
    final choices = t
        .widgetList<DropdownButton<Trip>>(find.byType(DropdownButton<Trip>))
        .toList();
    expect(choices.first.value, a);
    expect(choices.last.value, c);
    expect(choices.first.items!.map((m) => m.value), isNot(contains(c)));
    expect(a.photos, isEmpty);
  });
}

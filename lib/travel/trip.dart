import 'package:cloud_firestore/cloud_firestore.dart';

typedef Json = Map<String, dynamic>;

/// A gap in the export must stay a gap on the map.
class TripPoint {
  final double lat, lng;
  final bool breakBefore;
  const TripPoint(this.lat, this.lng, {this.breakBefore = false});
  factory TripPoint.fromJson(Json data) => TripPoint(
      (data['lat'] as num).toDouble(), (data['lng'] as num).toDouble(),
      breakBefore: data['breakBefore'] == true);
  Json toJson() => {
        'lat': lat,
        'lng': lng,
        if (breakBefore) 'breakBefore': true,
      };
}

class TripStop {
  static const maxPhotos = 5;
  final String id, countryId, countryName, name;
  final double lat, lng;
  final int? routeIndex;
  final String? videoUrl, clipId, visitDate, visitTime;
  const TripStop(
      {required this.id,
      required this.countryId,
      required this.countryName,
      required this.name,
      required this.lat,
      required this.lng,
      this.routeIndex,
      this.visitDate,
      this.visitTime,
      this.clipId,
      this.videoUrl});
  factory TripStop.fromJson(Json d) => TripStop(
      id: d['id'] as String,
      countryId: d['countryId'] as String,
      countryName: d['countryName'] as String? ?? '',
      name: d['name'] as String,
      lat: (d['lat'] as num).toDouble(),
      lng: (d['lng'] as num).toDouble(),
      routeIndex: (d['routeIndex'] as num?)?.toInt(),
      visitDate: d['visitDate'] as String?,
      visitTime: d['visitTime'] as String?,
      clipId: d['clipId'] as String?,
      videoUrl: d['videoUrl'] as String?);
  Json toJson() => {
        'id': id,
        'countryId': countryId,
        'countryName': countryName,
        'name': name,
        'lat': lat,
        'lng': lng,
        'routeIndex': routeIndex,
        if (visitDate != null) 'visitDate': visitDate,
        if (visitTime != null) 'visitTime': visitTime,
        'videoUrl': videoUrl,
        'clipId': clipId,
      };
}

class TripPhoto {
  final String id;
  final String? stopId;
  const TripPhoto({required this.id, this.stopId});
  factory TripPhoto.fromJson(Json d) =>
      TripPhoto(id: d['id'] as String, stopId: d['stopId'] as String?);
  Json toJson() => {'id': id, 'stopId': stopId};
}

/// Date-only values retain their original precision; unknown days are never invented for display.
class Trip {
  String id, uid, title, precision, state, cover, visibility;
  int year, revision;
  int? month;
  String? startDate, endDate;
  List<TripStop> stops;
  List<TripPoint> route;
  List<TripPhoto> photos;
  String companions, memo, airline, cabin, miles, authorName;
  List<Json> links;
  List<String> publishFields;
  bool isHidden;
  Trip(
      {required this.id,
      this.uid = '',
      this.title = '',
      this.precision = 'range',
      required this.year,
      this.month,
      this.startDate,
      this.endDate,
      this.state = 'completed',
      this.cover = 'neutral',
      this.visibility = 'private',
      this.revision = 0,
      this.stops = const [],
      this.route = const [],
      this.photos = const [],
      this.companions = '',
      this.memo = '',
      this.airline = '',
      this.cabin = '',
      this.miles = '',
      this.authorName = '',
      this.links = const [],
      this.publishFields = const [],
      this.isHidden = false});

  factory Trip.fromJson(Json d) => Trip(
      id: d['id'] as String,
      uid: d['uid'] as String? ?? '',
      title: d['title'] as String? ?? '',
      precision: d['precision'] as String? ?? 'year',
      year: (d['year'] as num).toInt(),
      month: (d['month'] as num?)?.toInt(),
      startDate: d['startDate'] as String?,
      endDate: d['endDate'] as String?,
      state: d['state'] as String? ?? 'completed',
      cover: d['cover'] as String? ?? 'neutral',
      visibility: d['visibility'] as String? ?? 'public',
      revision: (d['revision'] as num?)?.toInt() ?? 0,
      route: (d['route'] as List? ?? [])
          .map((x) => TripPoint.fromJson(Json.from(x as Map)))
          .toList(),
      stops: (d['stops'] as List? ?? [])
          .map((x) => TripStop.fromJson(Json.from(x as Map)))
          .toList(),
      photos: (d['photos'] as List? ?? [])
          .map((x) => TripPhoto.fromJson(Json.from(x as Map)))
          .toList(),
      companions: d['companions'] as String? ?? '',
      memo: d['memo'] as String? ?? '',
      airline: d['airline'] as String? ?? '',
      cabin: d['cabin'] as String? ?? '',
      miles: d['miles'] as String? ?? '',
      authorName: d['authorName'] as String? ?? '',
      links:
          (d['links'] as List? ?? []).map((x) => Json.from(x as Map)).toList(),
      publishFields: (d['publishFields'] as List? ?? []).cast<String>(),
      isHidden: d['isHidden'] == true);

  factory Trip.fromDoc(DocumentSnapshot<Json> doc) =>
      Trip.fromJson({...doc.data()!, 'id': doc.id});
  Json toJson() => {
        'id': id,
        'uid': uid,
        'title': title,
        'precision': precision,
        'year': year,
        'month': month,
        'startDate': startDate,
        'endDate': endDate,
        'state': state,
        'cover': cover,
        'visibility': visibility,
        'revision': revision,
        'stops': stops.map((s) => s.toJson()).toList(),
        'route': route.map((point) => point.toJson()).toList(),
        'photos': photos.map((p) => p.toJson()).toList(),
        'companions': companions,
        'memo': memo,
        'airline': airline,
        'cabin': cabin,
        'miles': miles,
        'links': links,
        'publishFields': publishFields,
        'isHidden': isHidden
      };
  Trip copy() => Trip.fromJson(toJson());
  String get displayTitle =>
      title.isEmpty ? '${stops.firstOrNull?.name ?? ''} 여행' : title;
  String get dateLabel {
    if (precision == 'range' && startDate != null && endDate != null) {
      return '${startDate!.replaceAll('-', '.')} – ${endDate!.replaceAll('-', '.')}';
    }
    return month == null ? '$year년' : '$year년 $month월';
  }

  String get sortKey =>
      startDate ?? '$year-${(month ?? 1).toString().padLeft(2, '0')}-01';
  // Only published exact dates establish whether a trip is in progress.
  bool isTraveling([DateTime? now]) {
    if (state != 'planned' ||
        precision != 'range' ||
        startDate == null ||
        endDate == null) {
      return false;
    }
    final today = isoDate(now ?? DateTime.now());
    return startDate!.compareTo(today) <= 0 && endDate!.compareTo(today) >= 0;
  }

  String publicStatusLabel([DateTime? now]) {
    if (isTraveling(now)) return '여행 중';
    if (state == 'completed') return '다녀온 여행';
    if (state == 'cancelled') return '취소한 여행';
    final today = isoDate(now ?? DateTime.now());
    if (precision == 'range' &&
        endDate != null &&
        endDate!.compareTo(today) < 0) {
      return '지난 일정';
    }
    return '예정된 여행';
  }

  String statusLabel([DateTime? now]) {
    if (state == 'cancelled') return '취소한 여행';
    if (state == 'completed') return '다녀온 여행';
    if (startDate == null || endDate == null) return '예정된 여행';
    final local = now ?? DateTime.now();
    // Compare calendar days without daylight-saving hour offsets.
    final today = DateTime.utc(local.year, local.month, local.day);
    final from = DateTime.parse('${startDate}T00:00:00Z');
    final to = DateTime.parse('${endDate}T00:00:00Z');
    if (today.isAfter(to)) return '다녀오셨나요?';
    if (!today.isBefore(from)) return '여행 중';
    return '출발까지 ${from.difference(today).inDays}일';
  }

  static DateTime dateOnly(DateTime date) =>
      DateTime(date.year, date.month, date.day);
  static String isoDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  static int chronological(Trip a, Trip b) {
    final date = a.sortKey.compareTo(b.sortKey);
    return date == 0 ? a.id.compareTo(b.id) : date;
  }
}

class TripStory {
  final List<Trip> trips;
  TripStory(Iterable<Trip> source, {bool preserveOrder = false})
      : trips = source
            .where((t) => t.stops.isNotEmpty && t.state != 'cancelled')
            .take(10)
            .toList() {
    if (!preserveOrder) trips.sort(Trip.chronological);
  }
  double get duration => 2 + trips.length * 2.8;
  Trip? at(double seconds) => trips.isEmpty
      ? null
      : trips[((seconds - 1) / 2.8).floor().clamp(0, trips.length - 1)];
}

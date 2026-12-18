import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import '../services/analytics_service.dart';
import '../services/milecatch_link.dart';
import 'trip.dart';

class TripFeatures {
  // A shared link can arrive before the home screen finishes its first fetch.
  static Future<void> ensureLoaded() async {
    if (public) return;
    try {
      await FirebaseRemoteConfig.instance
          .fetchAndActivate()
          .timeout(const Duration(seconds: 4));
    } catch (_) {
      // Keep the last activated settings when offline.
    }
  }

  static bool enabled(String key) {
    try {
      final config = FirebaseRemoteConfig.instance;
      return config.getAll().containsKey(key) ? config.getBool(key) : false;
    } catch (_) {
      return false;
    }
  }

  static bool get records => enabled('travel_records_enabled');
  // Earlier builds cannot preview the route and stop videos before sharing.
  static bool get public =>
      records && enabled('travel_timeline_public_enabled');
  static bool get video => records && enabled('travel_video_enabled');
}

class TripService {
  static FirebaseFunctions get functions =>
      FirebaseFunctions.instanceFor(region: 'asia-northeast3');
  static FirebaseFirestore get db => FirebaseFirestore.instance;
  static String? get uid => FirebaseAuth.instance.currentUser?.uid;
  static String tripLink(Trip trip) => trip.visibility == 'public'
      ? MilecatchLink.trip(trip.id).uri.toString()
      : Uri.https('milecatch.com', '/travel', {'trip': trip.id}).toString();

  /// A status request never includes the album's bearer link.
  static Future<Json> importAlbum(String? url) async {
    final result = await functions
        .httpsCallable('importTripAlbum',
            options: HttpsCallableOptions(
                timeout: url == null
                    ? const Duration(seconds: 15)
                    : const Duration(minutes: 30)))
        .call(url == null ? {'action': 'status'} : {'url': url});
    return Json.from(result.data as Map);
  }

  static String get apiRoot => const String.fromEnvironment('TRAVEL_API_ROOT')
          .isNotEmpty
      ? const String.fromEnvironment('TRAVEL_API_ROOT')
      : 'https://asia-northeast3-${Firebase.app().options.projectId}.cloudfunctions.net';
  static String mediaUrl(String id, String photo, {bool full = false}) =>
      '$apiRoot/tripMedia?tripId=${Uri.encodeComponent(id)}&photoId=${Uri.encodeComponent(photo)}&variant=${full ? 'full' : 'thumb'}';
  static Uri clipUrl(String id, String clipId) =>
      Uri.parse('$apiRoot/tripMedia').replace(queryParameters: {
        'tripId': id,
        'photoId': clipId,
        'variant': 'clip'
      });
  static Stream<List<Trip>> mine(String owner) => db
      .collection('users')
      .doc(owner)
      .collection('trips')
      .snapshots()
      .map((s) => s.docs.map(Trip.fromDoc).toList()
        ..sort((a, b) => Trip.chronological(b, a)));
  static Stream<Trip?> watch(String id, {String? owner}) => (owner == null
          ? db.collection('publicTrips').doc(id)
          : db.collection('users').doc(owner).collection('trips').doc(id))
      .snapshots()
      .map((s) => s.exists ? Trip.fromDoc(s) : null);
  static Future<List<Trip>> discover(
      {String? country, String? author, DocumentSnapshot<Json>? after}) async {
    Query<Json> q =
        db.collection('publicTrips').where('isHidden', isEqualTo: false);
    if (country != null) q = q.where('countryIds', arrayContains: country);
    if (author != null) q = q.where('uid', isEqualTo: author);
    q = q.orderBy('publishedAt', descending: true).limit(20);
    if (after != null) q = q.startAfterDocument(after);
    return (await q.get()).docs.map(Trip.fromDoc).toList();
  }

  static Future<void> save(Trip trip, {String? mutationId}) async {
    await functions.httpsCallable('saveTrip').call(
        {...trip.toJson(), 'mutationId': mutationId ?? const Uuid().v4()});
    await AnalyticsService.instance.logAction('trip_saved');
  }

  static Future<void> publish(String id, bool value, List<String> fields,
      {required int revision}) async {
    await functions.httpsCallable('setTripVisibility').call({
      'tripId': id,
      'revision': revision,
      'visibility': value ? 'public' : 'private',
      'fields': fields
    });
    await AnalyticsService.instance.logAction('trip_visibility_changed');
  }

  static Future<void> delete(String id) async {
    await functions.httpsCallable('deleteTrip').call({'tripId': id});
  }

  static Future<void> report(String id, String reason) async {
    await functions
        .httpsCallable('reportTrip')
        .call({'tripId': id, 'reason': reason});
  }

  static Future<void> bookmark(Trip trip, bool saved) async {
    final ref =
        db.collection('users').doc(uid).collection('savedTrips').doc(trip.id);
    if (saved) {
      await ref
          .set({'tripId': trip.id, 'savedAt': FieldValue.serverTimestamp()});
    } else {
      await ref.delete();
    }
  }

  static Future<void> hideAuthor(String author) => db
      .collection('users')
      .doc(uid)
      .collection('hiddenTripAuthors')
      .doc(author)
      .set({'hiddenAt': FieldValue.serverTimestamp()});
  static Future<Set<String>> hiddenAuthors() async => uid == null
      ? {}
      : (await db
              .collection('users')
              .doc(uid)
              .collection('hiddenTripAuthors')
              .get())
          .docs
          .map((d) => d.id)
          .toSet();
  static Future<Uint8List> image(String id, String photo,
      {bool full = false}) async {
    final client = HttpClient();
    try {
      final request =
          await client.getUrl(Uri.parse(mediaUrl(id, photo, full: full)));
      final token = await FirebaseAuth.instance.currentUser?.getIdToken();
      if (token != null) request.headers.set('Authorization', 'Bearer $token');
      final response = await request.close();
      if (response.statusCode != 200) {
        throw const HttpException('사진을 불러올 수 없어요.');
      }
      return await consolidateHttpClientResponseBytes(response);
    } finally {
      client.close();
    }
  }
}

class TripPlaces {
  static Future<Json>? _data;
  static Future<Json> data() => _data ??= rootBundle
      .loadString('asset/travel/places.json')
      .then((s) => jsonDecode(s) as Json);
  static Future<List<TripStop>> search(String query) async {
    final d = await data();
    final q = query.toLowerCase().trim();
    final countries = (d['countries'] as List).cast<Json>();
    final names = {for (final c in countries) c['id']: c['nameKo']};
    final entries = <TripStop>[];
    bool matches(Json p) =>
        '${p['nameKo']} ${p['nameEn']}'.toLowerCase().contains(q);
    for (final c in countries.where(matches)) {
      final center = c['center'] as List;
      entries.add(TripStop(
          id: c['id'] as String,
          countryId: c['id'] as String,
          countryName: c['nameKo'] as String,
          name: c['nameKo'] as String,
          lat: (center[0] as num).toDouble(),
          lng: (center[1] as num).toDouble()));
    }
    for (final c in (d['cities'] as List).cast<Json>().where(matches)) {
      entries.add(TripStop(
          id: c['id'] as String,
          countryId: c['countryId'] as String,
          countryName: names[c['countryId']] as String? ?? '',
          name: c['nameKo'] as String,
          lat: (c['lat'] as num).toDouble(),
          lng: (c['lng'] as num).toDouble()));
    }
    return entries.take(60).toList();
  }
}

class PreparedTripPhoto {
  final String id, fullPath, thumbPath;
  const PreparedTripPhoto(this.id, this.fullPath, this.thumbPath);
  Json toJson() => {'id': id, 'fullPath': fullPath, 'thumbPath': thumbPath};
  factory PreparedTripPhoto.fromJson(Json d) => PreparedTripPhoto(
      d['id'] as String, d['fullPath'] as String, d['thumbPath'] as String);
}

class TripPhotoService {
  static Future<PreparedTripPhoto> prepare(String input, String draftId) async {
    final id = const Uuid().v4();
    final directory = Directory(
        '${(await getApplicationSupportDirectory()).path}/trip-drafts/$draftId');
    await directory.create(recursive: true);
    // Decode to normalize HEIC/EXIF before calculating an exact aspect-preserving bound.
    final source = await FlutterImageCompress.compressWithFile(input,
        minWidth: 4096,
        minHeight: 4096,
        quality: 95,
        format: CompressFormat.jpeg,
        keepExif: false,
        autoCorrectionAngle: true);
    if (source == null) {
      throw const FormatException('이 사진을 변환하지 못했어요. 다른 사진을 선택해주세요.');
    }
    final codec = await ui.instantiateImageCodec(source);
    final frame = await codec.getNextFrame();
    final width = frame.image.width, height = frame.image.height;
    frame.image.dispose();
    codec.dispose();
    Future<String> encode(String suffix, int edge, int limit) async {
      var target = edge;
      for (var attempt = 0; attempt < 10; attempt++) {
        final scale =
            (target / (width > height ? width : height)).clamp(0.0, 1.0);
        final bytes = await FlutterImageCompress.compressWithList(source,
            minWidth: (width * scale).round().clamp(1, width),
            minHeight: (height * scale).round().clamp(1, height),
            quality: (88 - attempt * 7).clamp(35, 88),
            keepExif: false,
            format: CompressFormat.jpeg);
        if (bytes.length <= limit) {
          final f = File('${directory.path}/$id-$suffix.jpg');
          await f.writeAsBytes(bytes);
          return f.path;
        }
        target = (target * .82).round();
      }
      throw const FormatException('사진 용량을 줄이지 못했어요. 다른 사진을 선택해주세요.');
    }

    return PreparedTripPhoto(id, await encode('full', 2048, 2000000),
        await encode('thumb', 480, 80000));
  }

  static Future<TripPhoto> upload(
      PreparedTripPhoto photo, String tripId) async {
    final uid = TripService.uid;
    if (uid == null) throw StateError('로그인이 필요해요.');
    final storage =
        FirebaseStorage.instanceFor(bucket: 'mileagethief.firebasestorage.app');
    for (final variant in ['full', 'thumb']) {
      final file = File(variant == 'full' ? photo.fullPath : photo.thumbPath);
      if (await file.length() > (variant == 'full' ? 2000000 : 80000)) {
        throw const FormatException('사진 용량 제한을 초과했어요.');
      }
      await storage
          .ref('tripPhotos/$uid/$tripId/${photo.id}/$variant.jpg')
          .putFile(
              file,
              SettableMetadata(
                  contentType: 'image/jpeg',
                  cacheControl: 'private, no-store'));
    }
    return TripPhoto(id: photo.id);
  }
}

class TripClipUpload {
  static const maxBytes = 25000000;
  final File file;
  final String id;
  final int size;
  const TripClipUpload._(this.file, this.id, this.size);

  /// Read only the container header. The server also validates the video track.
  static Future<TripClipUpload> prepare(File file) async {
    final size = await file.length();
    if (size > maxBytes) {
      throw const FormatException('25MB 이하의 영상을 선택해주세요.');
    }
    final bytes = await file
        .openRead(0, size.clamp(0, 12))
        .fold<List<int>>([], (result, chunk) => result..addAll(chunk));
    if (bytes.length < 12 ||
        String.fromCharCodes(bytes, 4, 8) != 'ftyp' ||
        String.fromCharCodes(bytes, 8, 12) == 'qt  ') {
      throw const FormatException('MP4 형식의 영상을 선택해주세요.');
    }
    return TripClipUpload._(file, const Uuid().v4(), size);
  }

  Future<void> upload(String tripId, String owner) async {
    if (owner.isEmpty || TripService.uid != owner) {
      throw StateError('여행을 작성한 계정으로 로그인해주세요.');
    }
    if (await file.length() != size) {
      throw const FormatException('영상이 변경됐어요. 다시 선택해주세요.');
    }
    await FirebaseStorage.instanceFor(
            bucket: 'mileagethief.firebasestorage.app')
        .ref('tripPhotos/$owner/$tripId/$id/clip.mp4')
        .putFile(
            file,
            SettableMetadata(
                contentType: 'video/mp4', cacheControl: 'private, no-store'));
  }
}

class TripDraftStore {
  static Future<Directory> _dir() async {
    final d = Directory(
        '${(await getApplicationSupportDirectory()).path}/trip-drafts');
    await d.create(recursive: true);
    return d;
  }

  static String get _owner => TripService.uid ?? 'guest';
  static Future<Json?> load({String? owner}) async {
    final f = File('${(await _dir()).path}/${owner ?? _owner}.json');
    if (!await f.exists()) return null;
    try {
      return jsonDecode(await f.readAsString()) as Json;
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(Json data, {String? owner}) async {
    final f = File('${(await _dir()).path}/${owner ?? _owner}.json');
    final temporary = File('${f.path}.tmp');
    await temporary.writeAsString(jsonEncode(data), flush: true);
    await temporary.rename(f.path);
  }

  static Future<void> clear(String id, {String? owner}) async {
    final dir = await _dir();
    final f = File('${dir.path}/${owner ?? _owner}.json');
    if (await f.exists()) await f.delete();
    if (id.isEmpty) return;
    await clearPhotos(id);
  }

  static Future<void> clearPhotos(String id) async {
    final dir = await _dir();
    final photos = Directory('${dir.path}/$id');
    if (await photos.exists()) await photos.delete(recursive: true);
  }
}

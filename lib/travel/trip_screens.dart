import 'dart:async';
import 'package:uuid/uuid.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../screen/login_screen.dart';
import '../screen/travel_reel_screen.dart';
import '../services/milecatch_link.dart';
import '../services/share_service.dart';
import '../screen/user_profile_screen.dart';
import '../services/analytics_service.dart';
import 'trip.dart';
import 'trip_album.dart';
import 'trip_comparison.dart';
import 'trip_editor.dart';
import 'trip_journey.dart';
import 'trip_service.dart';
import 'trip_sharing.dart';
import 'trip_widgets.dart';
import 'trip_video.dart';

class TravelRecordsScreen extends StatefulWidget {
  final bool explore;
  const TravelRecordsScreen({super.key, this.explore = false});
  @override
  State<TravelRecordsScreen> createState() => _TravelRecordsScreenState();
}

class _TravelRecordsScreenState extends State<TravelRecordsScreen> {
  late bool _explore = widget.explore && TripFeatures.public;
  bool _list = false;
  int? _year;
  String? _selected;
  String? _pendingAlbum;
  Timer? _playback;
  late final Stream<User?> _auth = FirebaseAuth.instance.authStateChanges();
  String? _streamOwner;
  Stream<List<Trip>>? _trips;
  Stream<List<Trip>> _mine(String uid) {
    if (_streamOwner != uid || _trips == null) {
      _streamOwner = uid;
      _trips = TripService.mine(uid);
      _selected = null;
      _pendingAlbum = null;
      _year = null;
      _stop();
    }
    return _trips!;
  }

  final PageController _cards = PageController(viewportFraction: .86);
  @override
  void initState() {
    super.initState();
    if (!TripFeatures.public) {
      TripFeatures.ensureLoaded().then((_) {
        if (mounted && TripFeatures.public) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _playback?.cancel();
    _cards.dispose();
    super.dispose();
  }

  void _stop() {
    _playback?.cancel();
    _playback = null;
  }

  Future<void> _importTimeline() async {
    _stop();
    final url = Uri.https('milecatch.com', '/travel', {'import': '1'});
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // A custom browser is not always available on managed devices.
    }
    if (mounted) tripMessage(context, '브라우저에서 milecatch.com/travel을 열어주세요.');
  }

  Future<void> _makeFilm() async {
    _stop();
    if (TripService.uid == null) {
      await Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) =>
                  const LoginScreen(returnToPreviousOnSuccess: true)));
    }
    final user = FirebaseAuth.instance.currentUser;
    if (!mounted || user == null || user.isAnonymous) return;
    await Navigator.push(context,
        MaterialPageRoute(builder: (_) => TravelReelScreen(uid: user.uid)));
  }

  Future<void> _importAlbum() async {
    _stop();
    if (TripService.uid == null) {
      await Navigator.push(
          context,
          MaterialPageRoute(
              builder: (_) =>
                  const LoginScreen(returnToPreviousOnSuccess: true)));
    }
    final uid = TripService.uid;
    if (!mounted || uid == null) return;
    final id = await Navigator.push<String>(
        context, MaterialPageRoute(builder: (_) => const TripAlbumScreen()));
    if (!mounted || id == null || uid != TripService.uid) return;
    setState(() {
      _year = null;
      _selected = id;
      _pendingAlbum = id;
    });
    await _open(id, owner: uid);
  }

  Future<void> _add() async {
    _stop();
    final id = await Navigator.push<String>(
        context, MaterialPageRoute(builder: (_) => const TripEditor()));
    if (id == null || !mounted) return;
    setState(() {
      _explore = false;
      _year = null;
      _selected = id;
    });
    await AnalyticsService.instance.logAction('trip_create_completed');
    if (!mounted) return;
    final next = await showModalBottomSheet<String>(
        context: context,
        builder: (context) => SafeArea(
            child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.check_circle_rounded,
                      color: tripAccent, size: 48),
                  const SizedBox(height: 16),
                  const Text('여행이 기록됐어요',
                      style:
                          TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  const Text('하나씩 쌓이는 나만의 여행 이야기'),
                  const SizedBox(height: 24),
                  TripPrimaryButton(
                      label: '하나 더 남기기',
                      onPressed: () => Navigator.pop(context, 'add')),
                  TextButton(
                      onPressed: () => Navigator.pop(context, 'detail'),
                      child: const Text('이 여행 더 꾸미기')),
                ]))));
    if (!mounted) return;
    if (next == 'add') {
      await _add();
    }
    if (next == 'detail' && mounted) {
      await _open(id, owner: TripService.uid);
    }
  }

  Future<void> _open(String id, {String? owner}) async {
    _stop();
    await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => TripDetailScreen(tripId: id, ownerUid: owner)));
    if (mounted) setState(() {});
  }

  void _play(List<Trip> trips) {
    if (_playback != null) {
      setState(_stop);
      return;
    }
    final story = trips.where((t) => t.state == 'completed').toList()
      ..sort(Trip.chronological);
    if (story.isEmpty) return;
    var index = 0;
    void select(Trip trip) {
      setState(() => _selected = trip.id);
      final page = trips.indexWhere((t) => t.id == trip.id);
      if (_cards.hasClients && page >= 0) {
        _cards.animateToPage(page,
            duration: const Duration(milliseconds: 350),
            curve: Curves.easeInOut);
      }
    }

    select(story.first);
    _playback = Timer.periodic(const Duration(seconds: 3), (_) {
      index++;
      if (!mounted || index >= story.length) {
        if (mounted) setState(_stop);
        return;
      }
      select(story[index]);
    });
    AnalyticsService.instance.logAction('trip_map_played');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: const Color(0xFFF7F7F8),
      appBar: AppBar(title: const Text('여행기록'), actions: [
        if (_explore)
          IconButton(
              tooltip: '모두의 여행 지도 공유',
              onPressed: () => shareMilecatchText(
                  '마일캐치 · 모두의 여행 지도\n${MilecatchLink.trips.uri}'),
              icon: const Icon(Icons.ios_share))
        else
          PopupMenuButton<String>(
              tooltip: '여행 도구',
              icon: const Icon(Icons.more_horiz),
              onSelected: (action) =>
                  action == 'film' ? _makeFilm() : _importTimeline(),
              itemBuilder: (_) => const [
                    PopupMenuItem(value: 'timeline', child: Text('타임라인 가져오기')),
                    PopupMenuItem(value: 'film', child: Text('여행 영상 만들기')),
                  ]),
        IconButton(
            onPressed: _add, tooltip: '여행 추가', icon: const Icon(Icons.add))
      ]),
      body: Column(children: [
        if (TripFeatures.public)
          Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('내 여행')),
                    ButtonSegment(value: true, label: Text('모두의 여행'))
                  ],
                  selected: {
                    _explore
                  },
                  onSelectionChanged: (s) => setState(() {
                        _explore = s.first;
                        _stop();
                      }))),
        if (!_explore)
          Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                          backgroundColor: tripAccent,
                          minimumSize: const Size(0, 48),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14))),
                      onPressed: _importAlbum,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Google 포토 앨범으로 여행 만들기',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontWeight: FontWeight.w700))))),
        Expanded(
            child: _explore
                ? const PublicTripList()
                : StreamBuilder<User?>(
                    stream: _auth,
                    initialData: FirebaseAuth.instance.currentUser,
                    builder: (context, auth) {
                      if (auth.data == null) return _empty();
                      return StreamBuilder<List<Trip>>(
                          stream: _mine(auth.data!.uid),
                          builder: (context, snapshot) {
                            if (snapshot.hasError) {
                              return TripRetry(
                                  message: '여행을 불러오지 못했어요.',
                                  onRetry: () => setState(() => _trips = null));
                            }
                            if (!snapshot.hasData) {
                              return const Center(
                                  child: CircularProgressIndicator());
                            }
                            final all = snapshot.data!;
                            if (all.isEmpty) return _empty();
                            final years = all
                                .map((t) => t.year)
                                .toSet()
                                .toList()
                              ..sort((a, b) => b.compareTo(a));
                            final trips = all
                                .where((t) =>
                                    (_year == null || t.year == _year) &&
                                    t.state != 'cancelled')
                                .toList();
                            final completed =
                                all.where((t) => t.state == 'completed');
                            final countries = completed
                                .expand((t) => t.stops.map((s) => s.countryId))
                                .toSet();
                            if (_pendingAlbum != null) {
                              final page = trips
                                  .indexWhere((t) => t.id == _pendingAlbum);
                              if (page >= 0) {
                                _pendingAlbum = null;
                                WidgetsBinding.instance
                                    .addPostFrameCallback((_) {
                                  if (mounted && _cards.hasClients) {
                                    _cards.jumpToPage(page);
                                  }
                                });
                              }
                            }
                            return Column(children: [
                              Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 20),
                                  child: Row(children: [
                                    Expanded(
                                        child: Text(
                                            '${completed.length}번의 여행 · ${countries.length}개국',
                                            style: const TextStyle(
                                                color: Colors.black54))),
                                    DropdownButton<int?>(
                                        value: years.contains(_year)
                                            ? _year
                                            : null,
                                        underline: const SizedBox(),
                                        items: [
                                          const DropdownMenuItem<int?>(
                                              value: null, child: Text('모든 해')),
                                          ...years.map((y) =>
                                              DropdownMenuItem<int?>(
                                                  value: y, child: Text('$y년')))
                                        ],
                                        onChanged: (y) => setState(() {
                                              _year = y;
                                              _selected = null;
                                              _stop();
                                            })),
                                    IconButton(
                                        tooltip: _list ? '지도 보기' : '연도별 목록',
                                        icon: Icon(_list
                                            ? Icons.map_outlined
                                            : Icons.view_agenda_outlined),
                                        onPressed: () => setState(() {
                                              _list = !_list;
                                              _stop();
                                            })),
                                  ])),
                              if (_list)
                                Expanded(
                                    child: ListView.builder(
                                        padding: const EdgeInsets.all(20),
                                        itemCount: all
                                            .where((t) =>
                                                _year == null ||
                                                t.year == _year)
                                            .length,
                                        itemBuilder: (context, index) {
                                          final entries = all
                                              .where((t) =>
                                                  _year == null ||
                                                  t.year == _year)
                                              .toList();
                                          final t = entries[index];
                                          return Padding(
                                              padding: const EdgeInsets.only(
                                                  bottom: 16),
                                              child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    if (index == 0 ||
                                                        entries[index - 1]
                                                                .year !=
                                                            t.year)
                                                      Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .only(
                                                                  bottom: 12),
                                                          child: Row(children: [
                                                            Expanded(
                                                                child: Text(
                                                                    '${t.year}',
                                                                    style: const TextStyle(
                                                                        fontWeight:
                                                                            FontWeight
                                                                                .w800,
                                                                        fontSize:
                                                                            22))),
                                                            if (index == 0)
                                                              TripCompareButton(
                                                                  trips: all,
                                                                  first: t),
                                                          ])),
                                                    SizedBox(
                                                        height: 270,
                                                        child: TripCard(
                                                            trip: t,
                                                            onTap: () => _open(
                                                                t.id,
                                                                owner: t.uid))),
                                                  ]));
                                        }))
                              else ...[
                                Expanded(
                                    child: Stack(children: [
                                  Positioned.fill(
                                      child: TripMap(
                                          trips: trips,
                                          selectedId: _selected,
                                          onSelect: (id) {
                                            if (MediaQuery.sizeOf(context)
                                                    .height <
                                                580) {
                                              _open(id, owner: auth.data!.uid);
                                              return;
                                            }
                                            setState(() {
                                              _selected = id;
                                              _stop();
                                            });
                                            final index = trips
                                                .indexWhere((t) => t.id == id);
                                            if (index >= 0 &&
                                                _cards.hasClients) {
                                              _cards.animateToPage(index,
                                                  duration: const Duration(
                                                      milliseconds: 300),
                                                  curve: Curves.easeInOut);
                                            }
                                          })),
                                  Positioned(
                                      right: 16,
                                      top: 12,
                                      child: FilledButton.tonalIcon(
                                          onPressed: () => _play(trips),
                                          icon: Icon(_playback == null
                                              ? Icons.play_arrow
                                              : Icons.pause),
                                          label: const Text('여행의 흐름'))),
                                ])),
                                if (MediaQuery.sizeOf(context).height >= 580)
                                  SizedBox(
                                      height: MediaQuery.sizeOf(context).height < 740
                                          ? 190
                                          : 235,
                                      child: trips.isEmpty
                                          ? const Center(
                                              child: Text('이 시기에 남긴 여행이 없어요.'))
                                          : PageView.builder(
                                              controller: _cards,
                                              itemCount: trips.length,
                                              onPageChanged: (i) => setState(() =>
                                                  _selected = trips[i].id),
                                              itemBuilder: (context, i) => Padding(
                                                  padding: const EdgeInsets.fromLTRB(
                                                      6, 14, 6, 12),
                                                  child: TripCard(
                                                      trip: trips[i],
                                                      onTap: () => _open(trips[i].id,
                                                          owner: trips[i].uid))))),
                              ],
                              SafeArea(
                                  top: false,
                                  child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          20, 0, 20, 8),
                                      child: Row(children: [
                                        Expanded(
                                            child: TextButton.icon(
                                                onPressed: _add,
                                                icon: const Icon(Icons.add),
                                                label: const Text('여행 남기기'))),
                                        if (TripFeatures.video)
                                          Expanded(
                                              child: TextButton.icon(
                                                  icon: const Icon(
                                                      Icons.movie_outlined),
                                                  label: const Text('영상으로 만들기'),
                                                  onPressed: () {
                                                    _stop();
                                                    Navigator.push(
                                                        context,
                                                        MaterialPageRoute(
                                                            builder: (_) =>
                                                                TripVideoScreen(
                                                                    trips:
                                                                        all)));
                                                  })),
                                        if (TripFeatures.public)
                                          IconButton(
                                              tooltip: '참고할 여행',
                                              icon: const Icon(
                                                  Icons.bookmark_outline),
                                              onPressed: () => Navigator.push(
                                                  context,
                                                  MaterialPageRoute(
                                                      builder: (_) =>
                                                          const SavedTripsScreen()))),
                                      ]))),
                            ]);
                          });
                    })),
      ]));
  Widget _empty() => Center(
      child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(children: [
            const SizedBox(
                height: 190,
                width: double.infinity,
                child: ClipRRect(
                    borderRadius: BorderRadius.all(Radius.circular(24)),
                    child: TripDefaultCover(
                        cover: 'neutral', label: '나의 여행 이야기'))),
            const SizedBox(height: 28),
            const Text('당신의 여행을 남겨주세요',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 25, fontWeight: FontWeight.w800)),
            const SizedBox(height: 12),
            const Text('다녀온 곳도, 앞으로 떠날 곳도.\n사진 한 장 없이도 시작할 수 있어요.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.black54, height: 1.7)),
            const SizedBox(height: 28),
            TripPrimaryButton(label: '첫 여행 남기기', onPressed: _add),
            if (TripService.uid == null)
              TextButton(
                  onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const LoginScreen(
                              returnToPreviousOnSuccess: true))),
                  child: const Text('로그인하고 내 여행 불러오기')),
          ])));
}

class PublicTripList extends StatefulWidget {
  final String? author, country;
  const PublicTripList({super.key, this.author, this.country});
  @override
  State<PublicTripList> createState() => _PublicTripListState();
}

class _PublicTripListState extends State<PublicTripList> {
  String? _country;
  bool _showMap = false, _more = false, _busy = true;
  int _limit = 20, _generation = 0;
  List<Trip> _items = [];
  Object? _error;
  StreamSubscription<QuerySnapshot<Json>>? _subscription;

  @override
  void initState() {
    super.initState();
    _country = widget.country;
    _load(reset: true);
  }

  @override
  void dispose() {
    _generation++;
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _error = null;
      if (reset) {
        _items = [];
        _limit = 20;
      }
    });
    void fail(Object error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = [];
        _error = error;
        _busy = false;
      });
    }

    try {
      await _subscription?.cancel();
      final hidden = await TripService.hiddenAuthors()
          .timeout(const Duration(seconds: 10));
      if (!mounted || generation != _generation) return;
      Query<Json> query = TripService.db
          .collection('publicTrips')
          .where('isHidden', isEqualTo: false);
      if (_country != null) {
        query = query.where('countryIds', arrayContains: _country);
      }
      if (widget.author != null) {
        query = query.where('uid', isEqualTo: widget.author);
      }
      final ready = Completer<void>();
      _subscription = query
          .orderBy('publishedAt', descending: true)
          .limit(_limit + 1)
          .snapshots(includeMetadataChanges: true)
          .listen((page) {
        if (!mounted ||
            generation != _generation ||
            page.metadata.isFromCache) {
          return;
        }
        final trips = page.docs
            .take(_limit)
            .map(Trip.fromDoc)
            .where((t) =>
                !hidden.contains(t.uid) &&
                t.visibility == 'public' &&
                (t.state == 'planned' || t.state == 'completed') &&
                t.stops.isNotEmpty &&
                !t.isHidden)
            .toList();
        setState(() {
          _items = [
            ...trips.where((t) => t.isTraveling()),
            ...trips.where((t) => !t.isTraveling())
          ];
          _busy = false;
          _more = page.docs.length > _limit;
          _error = null;
        });
        if (!ready.isCompleted) ready.complete();
      }, onError: (Object error) {
        fail(error);
        if (!ready.isCompleted) ready.complete();
      });
      await ready.future.timeout(const Duration(seconds: 10), onTimeout: () {
        if (_busy) fail(TimeoutException('Public trips unavailable'));
      });
    } catch (e) {
      fail(e);
    }
  }

  Future<void> _openTrip(String id) async {
    await Navigator.push(context,
        MaterialPageRoute(builder: (_) => TripDetailScreen(tripId: id)));
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) => RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView(
          padding: const EdgeInsets.all(16),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (widget.author == null)
              Row(children: [
                const Expanded(
                    child: Text('모두의 여행',
                        style: TextStyle(
                            fontSize: 20, fontWeight: FontWeight.w800))),
                TextButton(
                    onPressed: () async {
                      final stop = await Navigator.push<TripStop>(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const TripPlacePicker()));
                      if (stop != null) {
                        _country = stop.countryId;
                        _load(reset: true);
                      }
                    },
                    child: Text(
                        _country == null ? '국가 선택' : _country!.toUpperCase())),
                if (_country != null)
                  IconButton(
                      onPressed: () {
                        _country = null;
                        _load(reset: true);
                      },
                      icon: const Icon(Icons.close)),
              ]),
            if (_items.isNotEmpty) ...[
              Row(children: [
                Expanded(
                    child: Text(
                        '공개 일정 기준 · 여행 중 ${_items.where((t) => t.isTraveling()).length}건')),
                TextButton.icon(
                    onPressed: () => setState(() => _showMap = !_showMap),
                    icon: Icon(_showMap ? Icons.list : Icons.map_outlined),
                    label: Text(_showMap ? '목록 보기' : '지도 보기')),
              ]),
              if (_showMap)
                SizedBox(
                    height: 300,
                    child: TripMap(
                        community: true, trips: _items, onSelect: _openTrip)),
            ],
            for (final t in _items)
              Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: SizedBox(
                      height: 280,
                      child: TripCard(trip: t, onTap: () => _openTrip(t.id)))),
            if (_error != null)
              TripRetry(message: '공개 여행을 불러오지 못했어요.', onRetry: () => _load()),
            if (!_busy && _error == null && _items.isEmpty)
              const Padding(
                  padding: EdgeInsets.all(28),
                  child: Text('아직 공개된 여행이 없어요.\n나의 여행부터 차근차근 남겨보세요.',
                      textAlign: TextAlign.center)),
            if (_busy)
              const Center(child: CircularProgressIndicator())
            else if (_more && _error == null)
              TextButton(
                  onPressed: () {
                    _limit += 20;
                    _load();
                  },
                  child: const Text('더 보기')),
          ]));
}

class TripDetailScreen extends StatefulWidget {
  final String tripId;
  final String? ownerUid;
  const TripDetailScreen({super.key, required this.tripId, this.ownerUid});
  @override
  State<TripDetailScreen> createState() => _TripDetailScreenState();
}

class _TripDetailScreenState extends State<TripDetailScreen> {
  late Future<String?> _owner;
  Stream<Trip?>? _stream;
  bool _busy = false;
  @override
  void initState() {
    super.initState();
    _owner = _resolve();
  }

  Future<String?> _resolve() async {
    final uid = TripService.uid;
    if (uid == null) {
      _stream = TripService.watch(widget.tripId);
      return null;
    }
    final doc = await TripService.db
        .collection('users')
        .doc(uid)
        .collection('trips')
        .doc(widget.tripId)
        .get();
    _stream = TripService.watch(widget.tripId, owner: doc.exists ? uid : null);
    return doc.exists ? uid : null;
  }

  Future<void> _action(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) tripMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _publish(Trip trip) async {
    final fields = await showModalBottomSheet<List<String>>(
        context: context,
        isScrollControlled: true,
        builder: (_) => TripPublicationSheet(trip: trip));
    if (mounted && fields != null) {
      await _action(() =>
          TripService.publish(trip.id, true, fields, revision: trip.revision));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
      future: _owner,
      builder: (context, owner) {
        if (owner.connectionState != ConnectionState.done) {
          return const Scaffold(
              body: Center(child: CircularProgressIndicator()));
        }
        if (owner.hasError) {
          return Scaffold(
              appBar: AppBar(),
              body: TripRetry(
                  message: '여행을 불러오지 못했어요.',
                  onRetry: () => setState(() => _owner = _resolve())));
        }
        return StreamBuilder<Trip?>(
            stream: _stream,
            builder: (context, snapshot) {
              final trip = snapshot.data;
              if (snapshot.connectionState == ConnectionState.waiting &&
                  trip == null) {
                return const Scaffold(
                    body: Center(child: CircularProgressIndicator()));
              }
              if (snapshot.hasError || trip == null) {
                return Scaffold(
                    appBar: AppBar(),
                    body: const Center(child: Text('공개되지 않았거나 삭제된 여행이에요.')));
              }
              final mine = owner.data != null;
              return Scaffold(
                  appBar: AppBar(
                      title: Text(trip.displayTitle,
                          overflow: TextOverflow.ellipsis),
                      actions: [
                        if (TripFeatures.public && trip.visibility == 'public')
                          IconButton(
                              tooltip: '여행 공유',
                              icon: const Icon(Icons.ios_share),
                              onPressed: _busy
                                  ? null
                                  : () => _action(() async {
                                        final link = TripService.tripLink(trip);
                                        await SharePlus.instance.share(
                                            ShareParams(
                                                text:
                                                    '${trip.displayTitle}\n$link',
                                                sharePositionOrigin:
                                                    Rect.fromLTWH(
                                                        0,
                                                        0,
                                                        MediaQuery.sizeOf(
                                                                context)
                                                            .width,
                                                        80)));
                                        await AnalyticsService.instance
                                            .logAction('trip_shared');
                                      })),
                        if (mine)
                          PopupMenuButton<String>(
                              enabled: !_busy,
                              onSelected: (value) async {
                                if (value == 'edit') {
                                  await Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                          builder: (_) =>
                                              TripEditor(initial: trip)));
                                }
                                if (value == 'delete' && context.mounted) {
                                  final sure = await showDialog<bool>(
                                      context: context,
                                      builder: (context) => AlertDialog(
                                              title: const Text('이 여행을 삭제할까요?'),
                                              content: const Text(
                                                  '사진과 공개 링크도 함께 삭제돼요.'),
                                              actions: [
                                                TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                            context, false),
                                                    child: const Text('취소')),
                                                TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                            context, true),
                                                    child: const Text('삭제'))
                                              ]));
                                  if (sure == true) {
                                    await _action(() async {
                                      await TripService.delete(trip.id);
                                      if (mounted) Navigator.pop(this.context);
                                    });
                                  }
                                }
                              },
                              itemBuilder: (_) => const [
                                    PopupMenuItem(
                                        value: 'edit', child: Text('시기·사진 수정')),
                                    PopupMenuItem(
                                        value: 'delete', child: Text('여행 삭제'))
                                  ]),
                      ]),
                  body: ListView(children: [
                    if (_busy) const LinearProgressIndicator(),
                    if (mine && trip.isHidden)
                      const Padding(
                          padding: EdgeInsets.all(20),
                          child: Text('운영 정책에 따라 공개가 제한된 여행이에요.')),
                    if (trip.route.isEmpty || trip.photos.isNotEmpty)
                      SizedBox(
                          height: trip.route.isEmpty ? 290 : 180,
                          child: PageView.builder(
                              itemCount:
                                  trip.photos.isEmpty ? 1 : trip.photos.length,
                              itemBuilder: (context, i) => GestureDetector(
                                  onTap: trip.photos.isEmpty
                                      ? null
                                      : () => openTripPhoto(context, trip, i),
                                  child: TripCover(
                                      trip: trip, full: true, photoIndex: i)))),
                    Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(trip.displayTitle,
                                  style: const TextStyle(
                                      fontSize: 27,
                                      fontWeight: FontWeight.w800)),
                              const SizedBox(height: 10),
                              Text(trip.dateLabel,
                                  style:
                                      const TextStyle(color: Colors.black54)),
                              const SizedBox(height: 10),
                              Text(trip.statusLabel(),
                                  style: const TextStyle(color: tripAccent)),
                              if (mine)
                                TripShareControls(
                                    trip: trip,
                                    review: _busy ||
                                            trip.isHidden ||
                                            !TripFeatures.public
                                        ? null
                                        : () => _publish(trip),
                                    unpublish: _busy
                                        ? null
                                        : () => _action(() =>
                                            TripService.publish(
                                                trip.id, false, const [],
                                                revision: trip.revision))),
                              if (mine &&
                                  trip.state == 'planned' &&
                                  trip.endDate != null &&
                                  DateTime.parse(trip.endDate!)
                                      .isBefore(Trip.dateOnly(DateTime.now())))
                                TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _action(() => TripService.save(
                                            trip.copy()..state = 'completed')),
                                    child: const Text('다녀왔어요')),
                              if (!mine)
                                TextButton.icon(
                                    icon: const Icon(Icons.person_outline),
                                    label: Text(trip.authorName),
                                    onPressed: () => Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                            builder: (_) => UserProfileScreen(
                                                userUid: trip.uid)))),
                              const SizedBox(height: 24),
                              TripJourney(trip: trip, mine: mine),
                              for (final entry in {
                                '함께한 사람': trip.companions,
                                '기억': trip.memo,
                                '항공사': trip.airline,
                                '좌석': trip.cabin,
                                '사용 마일': trip.miles
                              }.entries.where((e) => e.value.isNotEmpty))
                                Padding(
                                    padding: const EdgeInsets.only(top: 22),
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(entry.key,
                                              style: const TextStyle(
                                                  color: Colors.black54,
                                                  fontSize: 12)),
                                          const SizedBox(height: 6),
                                          Text(entry.value,
                                              style:
                                                  const TextStyle(height: 1.6)),
                                        ])),
                              for (final link in trip.links)
                                ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    leading: const Icon(Icons.link),
                                    title: Text(link['title'] as String),
                                    trailing:
                                        const Icon(Icons.open_in_new, size: 18),
                                    onTap: () => launchUrl(
                                        Uri.parse(link['url'] as String),
                                        mode: LaunchMode.externalApplication)),
                              const SizedBox(height: 24),
                              if (mine) ...[
                                TripPrimaryButton(
                                    label: '이 여행 더 꾸미기',
                                    onPressed: _busy
                                        ? null
                                        : () => Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                                builder: (_) =>
                                                    TripOptionsScreen(
                                                        trip: trip)))),
                              ] else if (TripService.uid != null) ...[
                                StreamBuilder<DocumentSnapshot<Json>>(
                                    stream: TripService.db
                                        .collection('users')
                                        .doc(TripService.uid)
                                        .collection('savedTrips')
                                        .doc(trip.id)
                                        .snapshots(),
                                    builder: (context, saved) =>
                                        OutlinedButton.icon(
                                            icon: Icon(
                                                saved.data?.exists == true
                                                    ? Icons.bookmark
                                                    : Icons.bookmark_outline),
                                            label: Text(
                                                saved.data?.exists == true
                                                    ? '참고할 여행에 저장됨'
                                                    : '참고할 여행에 저장'),
                                            onPressed: () => _action(() =>
                                                TripService.bookmark(
                                                    trip,
                                                    saved.data?.exists !=
                                                        true)))),
                                Row(children: [
                                  TextButton(
                                      onPressed: () => _action(() async {
                                            await TripService.report(
                                                trip.id, '부적절한 여행 기록');
                                            if (mounted) {
                                              tripMessage(
                                                  this.context, '신고가 접수됐어요.');
                                            }
                                          }),
                                      child: const Text('신고')),
                                  TextButton(
                                      onPressed: () => _action(() async {
                                            await TripService.hideAuthor(
                                                trip.uid);
                                            if (mounted) {
                                              Navigator.pop(this.context);
                                            }
                                          }),
                                      child: const Text('이 작성자 숨기기'))
                                ]),
                              ],
                              if (TripFeatures.public && trip.stops.isNotEmpty)
                                TextButton.icon(
                                    icon: const Icon(Icons.travel_explore),
                                    label: Text(
                                        '${trip.stops.first.countryName}의 다른 여행 보기'),
                                    onPressed: () => Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                            builder: (_) => Scaffold(
                                                appBar: AppBar(
                                                    title: const Text(
                                                        '같은 나라의 여행')),
                                                body: PublicTripList(
                                                    country: trip.stops.first
                                                        .countryId))))),
                            ])),
                  ]));
            });
      });
}

class TripOptionsScreen extends StatefulWidget {
  final Trip trip;
  const TripOptionsScreen({super.key, required this.trip});
  @override
  State<TripOptionsScreen> createState() => _TripOptionsScreenState();
}

class _TripOptionsScreenState extends State<TripOptionsScreen> {
  late final Trip _trip = widget.trip.copy();
  final String _mutation = const Uuid().v4();
  bool _busy = false;

  Future<void> _removeStop(int index) async {
    final stop = _trip.stops[index];
    if (_trip.photos.any((p) => p.stopId == stop.id) ||
        stop.videoUrl != null ||
        stop.clipId != null) {
      final sure = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                  title: const Text('지점을 삭제할까요?'),
                  content:
                      const Text('저장하면 이 지점의 사진, 직접 올린 영상과 영상 링크도 함께 삭제돼요.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('취소')),
                    TextButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('삭제')),
                  ]));
      if (sure != true || !mounted) return;
    }
    setState(() {
      _trip.photos.removeWhere((p) => p.stopId == stop.id);
      _trip.stops.removeAt(index);
    });
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await TripService.save(_trip, mutationId: _mutation);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) tripMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: !_busy,
      child: Scaffold(
          appBar: AppBar(title: const Text('이 여행 더 꾸미기')),
          body: AbsorbPointer(
              absorbing: _busy,
              child: ListView(padding: const EdgeInsets.all(24), children: [
                const Text('기억하고 싶은 만큼만',
                    style:
                        TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Text(
                    _trip.visibility == 'public'
                        ? '공개 중인 여행이에요. 저장하면 새로 추가한 도시의 이름과 좌표, 제목과 상태, 이미 공개한 항목의 변경 사항이 바로 반영돼요.'
                        : '모두 선택 사항이에요.',
                    style: const TextStyle(color: Colors.black54, height: 1.5)),
                const SizedBox(height: 24),
                TextFormField(
                    initialValue: _trip.displayTitle,
                    maxLength: 100,
                    decoration: const InputDecoration(labelText: '여행 제목'),
                    onChanged: (v) => _trip.title = v),
                DropdownButtonFormField<String>(
                    initialValue: _trip.state,
                    decoration: const InputDecoration(labelText: '여행 상태'),
                    items: const [
                      DropdownMenuItem(
                          value: 'completed', child: Text('다녀온 여행')),
                      DropdownMenuItem(value: 'planned', child: Text('예정된 여행')),
                      DropdownMenuItem(
                          value: 'cancelled', child: Text('취소한 여행'))
                    ],
                    onChanged: (v) => _trip.state = v!),
                const SizedBox(height: 24),
                const Text('방문 순서',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                ReorderableListView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _trip.stops.length,
                    onReorder: (a, b) => setState(() {
                          if (b > a) b--;
                          final item = _trip.stops.removeAt(a);
                          _trip.stops.insert(b, item);
                        }),
                    itemBuilder: (context, i) => ListTile(
                        key: ValueKey(_trip.stops[i].id),
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.drag_handle),
                        title: Text(_trip.stops[i].name),
                        subtitle: Text(_trip.stops[i].countryName),
                        trailing: _trip.stops.length <= 1
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close),
                                onPressed: () => _removeStop(i)))),
                if (_trip.stops.length < 30)
                  TextButton.icon(
                      icon: const Icon(Icons.add_location_alt_outlined),
                      label: const Text('방문 도시 추가'),
                      onPressed: () async {
                        final stop = await Navigator.push<TripStop>(
                            context,
                            MaterialPageRoute(
                                builder: (_) => const TripPlacePicker()));
                        if (stop != null &&
                            mounted &&
                            !_trip.stops.any((s) => s.id == stop.id)) {
                          setState(() => _trip.stops.add(stop));
                        }
                      }),
                if (_trip.photos.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  const Text('사진과 장소 연결',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  for (var i = 0; i < _trip.photos.length; i++)
                    Row(children: [
                      SizedBox(
                          width: 64,
                          height: 64,
                          child: TripCover(trip: _trip, photoIndex: i)),
                      const SizedBox(width: 12),
                      Expanded(
                          child: DropdownButtonFormField<String>(
                              key: ValueKey(
                                  '${_trip.photos[i].id}_${_trip.photos[i].stopId}'),
                              initialValue: _trip.stops.any((s) => s.id == _trip.photos[i].stopId)
                                  ? _trip.photos[i].stopId
                                  : null,
                              isExpanded: true,
                              hint: const Text('방문 장소 선택'),
                              items: _trip.stops
                                  .map((s) => DropdownMenuItem(
                                      enabled: _trip.photos[i].stopId == s.id ||
                                          _trip.photos.where((p) => p.stopId == s.id).length <
                                              TripStop.maxPhotos,
                                      value: s.id,
                                      child: Text(s.name,
                                          overflow: TextOverflow.ellipsis)))
                                  .toList(),
                              onChanged: (v) => setState(() => _trip.photos[i] =
                                  TripPhoto(id: _trip.photos[i].id, stopId: v)))),
                      if (i > 0)
                        IconButton(
                            tooltip: '대표 사진으로',
                            icon: const Icon(Icons.star_border),
                            onPressed: () => setState(() {
                                  final photo = _trip.photos.removeAt(i);
                                  _trip.photos.insert(0, photo);
                                })),
                    ]),
                ],
                const SizedBox(height: 24),
                TextFormField(
                    initialValue: _trip.companions,
                    maxLength: 200,
                    decoration: const InputDecoration(
                        labelText: '함께한 사람 · 반려동물',
                        hintText: '가족, 친구, 혼자, 강아지…'),
                    onChanged: (v) => _trip.companions = v),
                TextFormField(
                    initialValue: _trip.memo,
                    maxLength: 2000,
                    minLines: 3,
                    maxLines: 6,
                    decoration: const InputDecoration(labelText: '기억하고 싶은 순간'),
                    onChanged: (v) => _trip.memo = v),
                TextFormField(
                    initialValue: _trip.airline,
                    maxLength: 100,
                    decoration: const InputDecoration(labelText: '항공사'),
                    onChanged: (v) => _trip.airline = v),
                TextFormField(
                    initialValue: _trip.cabin,
                    maxLength: 100,
                    decoration: const InputDecoration(labelText: '좌석 등급'),
                    onChanged: (v) => _trip.cabin = v),
                TextFormField(
                    initialValue: _trip.miles,
                    maxLength: 50,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '사용 마일'),
                    onChanged: (v) => _trip.miles = v),
                const SizedBox(height: 16),
                const Text('관련 링크',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                for (var i = 0; i < _trip.links.length; i++)
                  Padding(
                      key: ObjectKey(_trip.links[i]),
                      padding: const EdgeInsets.only(top: 12),
                      child: Column(children: [
                        TextFormField(
                            initialValue: _trip.links[i]['title'] as String,
                            decoration:
                                const InputDecoration(labelText: '링크 제목'),
                            onChanged: (v) => _trip.links[i]['title'] = v),
                        TextFormField(
                            initialValue: _trip.links[i]['url'] as String,
                            keyboardType: TextInputType.url,
                            decoration:
                                const InputDecoration(hintText: 'https://…'),
                            onChanged: (v) => _trip.links[i]['url'] = v),
                        Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                                onPressed: () =>
                                    setState(() => _trip.links.removeAt(i)),
                                child: const Text('링크 삭제'))),
                      ])),
                if (_trip.links.length < 5)
                  TextButton.icon(
                      icon: const Icon(Icons.add_link),
                      label: const Text('링크 추가'),
                      onPressed: () => setState(
                          () => _trip.links.add({'title': '', 'url': ''}))),
                const SizedBox(height: 24),
                TripPrimaryButton(
                    label: '기억 저장하기', busy: _busy, onPressed: _save),
              ]))));
}

class SavedTripsScreen extends StatelessWidget {
  const SavedTripsScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('참고할 여행')),
      body: StreamBuilder<QuerySnapshot<Json>>(
          stream: TripService.db
              .collection('users')
              .doc(TripService.uid)
              .collection('savedTrips')
              .orderBy('savedAt', descending: true)
              .snapshots(),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Center(child: Text('저장한 여행을 불러오지 못했어요.'));
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.data!.docs.isEmpty) {
              return const Center(child: Text('마음에 드는 공개 여행을 저장해보세요.'));
            }
            return ListView(
                children: snapshot.data!.docs
                    .map((saved) => StreamBuilder<Trip?>(
                        stream: TripService.watch(saved.id),
                        builder: (context, trip) => ListTile(
                              leading: const Icon(Icons.bookmark_outline),
                              title: Text(
                                  trip.data?.displayTitle ?? '현재 볼 수 없는 여행'),
                              onTap: trip.data == null
                                  ? null
                                  : () => Navigator.push(
                                      context,
                                      MaterialPageRoute(
                                          builder: (_) => TripDetailScreen(
                                              tripId: saved.id))),
                              trailing: IconButton(
                                  tooltip: '저장 취소',
                                  icon: const Icon(Icons.close),
                                  onPressed: () => saved.reference.delete()),
                            )))
                    .toList());
          }));
}

class TripRetry extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const TripRetry({super.key, required this.message, required this.onRetry});
  @override
  Widget build(BuildContext context) => Center(
      child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            TextButton(onPressed: onRetry, child: const Text('다시 시도')),
          ])));
}

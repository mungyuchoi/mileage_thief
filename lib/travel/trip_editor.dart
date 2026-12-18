import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import '../screen/login_screen.dart';
import 'trip.dart';
import 'trip_service.dart';
import 'trip_widgets.dart';

class TripEditor extends StatefulWidget {
  final Trip? initial;
  // Used only by the local preview entrypoint; never uploads or opens login.
  final bool previewOnly;
  const TripEditor({super.key, this.initial, this.previewOnly = false});
  @override
  State<TripEditor> createState() => _TripEditorState();
}

class _TripEditorState extends State<TripEditor> {
  late Trip _trip;
  late String _scope;
  String _mutation = const Uuid().v4();
  int _step = 0;
  bool _busy = false, _ready = false;
  List<PreparedTripPhoto> _local = [];
  Future<void> _writes = Future.value();
  @override
  void initState() {
    super.initState();
    _scope = TripService.uid ?? 'guest';
    _restore();
  }

  @override
  void dispose() {
    if (widget.initial != null) {
      unawaited(TripDraftStore.clearPhotos(widget.initial!.id)
          .catchError((Object _) {}));
    }
    super.dispose();
  }

  Future<void> _restore() async {
    _trip = widget.initial?.copy() ??
        Trip(
            id: const Uuid().v4(),
            year: DateTime.now().year,
            month: DateTime.now().month);
    if (widget.initial == null) {
      try {
        final saved = await TripDraftStore.load();
        if (saved != null) {
          _trip = Trip.fromJson(Json.from(saved['trip'] as Map));
          _step = (saved['step'] as int? ?? 0).clamp(0, 2);
          _mutation = saved['mutationId'] as String? ?? _mutation;
          _local = (saved['photos'] as List? ?? [])
              .map((p) => PreparedTripPhoto.fromJson(Json.from(p as Map)))
              .where((p) =>
                  File(p.fullPath).existsSync() &&
                  File(p.thumbPath).existsSync())
              .toList();
        }
      } catch (_) {
        if (mounted) tripMessage(context, '이전 초안을 불러오지 못했어요. 새 여행을 남겨주세요.');
      }
    }
    if (mounted) setState(() => _ready = true);
  }

  void _persist() {
    if (widget.initial != null) return;
    final data = jsonDecode(jsonEncode({
      'trip': _trip.toJson(),
      'step': _step,
      'photos': _local.map((p) => p.toJson()).toList(),
      'mutationId': _mutation
    })) as Json;
    final owner = _scope;
    _writes = _writes
        .then((_) => TripDraftStore.save(data, owner: owner))
        .catchError((Object e) {
      if (mounted) tripMessage(context, '초안을 저장하지 못했어요. 저장 공간을 확인해주세요.');
    });
  }

  void _changed(VoidCallback change) {
    setState(change);
    _mutation = const Uuid().v4();
    _persist();
  }

  int get _coverCount =>
      _local.length +
      _trip.photos.where((photo) => photo.stopId == null).length;

  Future<void> _photo() async {
    if (_coverCount >= 2) return;
    final selected = await ImagePicker().pickImage(
        source: ImageSource.gallery, maxWidth: 4096, maxHeight: 4096);
    if (selected == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final prepared = await TripPhotoService.prepare(selected.path, _trip.id);
      if (mounted) _changed(() => _local.add(prepared));
    } catch (e) {
      if (mounted) tripMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (widget.previewOnly) {
      Navigator.pop(context);
      return;
    }
    setState(() => _busy = true);
    try {
      await _writes;
      if (TripService.uid == null && mounted) {
        await Navigator.of(context).push(MaterialPageRoute<bool>(
            builder: (_) =>
                const LoginScreen(returnToPreviousOnSuccess: true)));
      }
      if (TripService.uid == null) return;
      if (_scope != 'guest' && _scope != TripService.uid) {
        throw StateError('기록을 작성한 계정으로 로그인해주세요.');
      }
      if (_scope == 'guest') {
        final guest = await TripDraftStore.load(owner: 'guest');
        if (guest != null) {
          await TripDraftStore.save(guest, owner: TripService.uid);
        }
        await TripDraftStore.clear('', owner: 'guest');
        _scope = TripService.uid!;
      }
      final draft = _trip.copy();
      draft.uid = TripService.uid!;
      draft.photos = [...draft.photos];
      for (final photo in _local) {
        draft.photos.add(await TripPhotoService.upload(photo, draft.id));
      }
      await TripService.save(draft, mutationId: _mutation);
      if (widget.initial == null) {
        await TripDraftStore.clear(draft.id, owner: _scope);
      } else {
        await TripDraftStore.clearPhotos(draft.id);
      }
      if (mounted) Navigator.of(context).pop(draft.id);
    } catch (e) {
      if (mounted) tripMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _dates() async {
    final dates = await showDateRangePicker(
        context: context,
        firstDate: DateTime(1900),
        lastDate: DateTime(2200, 12, 31),
        initialDateRange: _trip.startDate == null
            ? null
            : DateTimeRange(
                start: DateTime.parse(_trip.startDate!),
                end: DateTime.parse(_trip.endDate!)));
    if (dates == null) return;
    _changed(() {
      _trip.startDate = Trip.isoDate(dates.start);
      _trip.endDate = Trip.isoDate(dates.end);
      _trip.year = dates.start.year;
      _trip.month = dates.start.month;
      _trip.state = dates.end.isBefore(Trip.dateOnly(DateTime.now()))
          ? 'completed'
          : 'planned';
      _suggestCover();
    });
  }

  void _suggestCover() {
    final month = _trip.month;
    if (month == null || (_trip.stops.firstOrNull?.lat ?? 0).abs() < 20) {
      _trip.cover = 'neutral';
      return;
    }
    final adjusted =
        (_trip.stops.firstOrNull?.lat ?? 0) < 0 ? (month + 5) % 12 + 1 : month;
    _trip.cover = adjusted >= 3 && adjusted <= 5
        ? 'spring'
        : adjusted >= 6 && adjusted <= 8
            ? 'summer'
            : adjusted >= 9 && adjusted <= 11
                ? 'autumn'
                : 'winter';
  }

  bool get _valid => _step == 0
      ? _trip.stops.isNotEmpty
      : _step == 1
          ? _trip.year >= 1900 &&
              _trip.year <= 2200 &&
              (_trip.precision != 'range' || _trip.startDate != null)
          : true;
  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return PopScope(
        canPop: !_busy && _step == 0,
        onPopInvokedWithResult: (popped, result) {
          if (!popped && !_busy && _step > 0) _changed(() => _step--);
        },
        child: Scaffold(
            backgroundColor: Colors.white,
            appBar: AppBar(
                title: const Text('여행 남기기'),
                leading: IconButton(
                    icon: const Icon(Icons.arrow_back),
                    onPressed: _busy
                        ? null
                        : () {
                            if (_step > 0) {
                              _changed(() => _step--);
                            } else {
                              Navigator.pop(context);
                            }
                          })),
            body: SafeArea(
                child: AbsorbPointer(
                    absorbing: _busy,
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 24),
                              child: LinearProgressIndicator(
                                  value: (_step + 1) / 3,
                                  minHeight: 4,
                                  color: tripAccent,
                                  backgroundColor: const Color(0xFFF3EEE8))),
                          Expanded(
                              child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text('${_step + 1} / 3',
                                            style: const TextStyle(
                                                color: Colors.black45)),
                                        const SizedBox(height: 16),
                                        Text(
                                            [
                                              '어디로 여행했나요?',
                                              '언제 떠난 여행인가요?',
                                              '이 여행을 어떤 모습으로\n남길까요?'
                                            ][_step],
                                            style: const TextStyle(
                                                fontSize: 28,
                                                height: 1.35,
                                                fontWeight: FontWeight.w800)),
                                        const SizedBox(height: 12),
                                        Text(
                                            [
                                              '앞으로 떠날 곳도 남길 수 있어요.',
                                              '정확한 날짜가 기억나지 않아도 괜찮아요.',
                                              '사진 두 장, 또는 마음에 드는 기본 표지.'
                                            ][_step],
                                            style: const TextStyle(
                                                color: Colors.black54,
                                                height: 1.5)),
                                        const SizedBox(height: 32),
                                        if (_step == 0) ...[
                                          OutlinedButton.icon(
                                              icon: const Icon(Icons.search),
                                              label: Text(_trip.stops
                                                      .firstOrNull?.name ??
                                                  '나라나 도시 찾기'),
                                              onPressed: _trip.route.isNotEmpty
                                                  ? null
                                                  : () async {
                                                      final place =
                                                          await Navigator.push<
                                                                  TripStop>(
                                                              context,
                                                              MaterialPageRoute(
                                                                  builder: (_) =>
                                                                      const TripPlacePicker()));
                                                      if (place != null) {
                                                        _changed(() {
                                                          if (_trip
                                                              .stops.isEmpty) {
                                                            _trip.stops = [
                                                              place
                                                            ];
                                                          } else {
                                                            final first = _trip
                                                                .stops.first;
                                                            _trip.stops[0] = TripStop(
                                                                id: first.id,
                                                                countryId: place
                                                                    .countryId,
                                                                countryName: place
                                                                    .countryName,
                                                                name:
                                                                    place.name,
                                                                lat: place.lat,
                                                                lng: place.lng,
                                                                clipId: first
                                                                    .clipId,
                                                                videoUrl: first
                                                                    .videoUrl);
                                                          }
                                                          _suggestCover();
                                                        });
                                                      }
                                                    }),
                                          if (_trip.stops.isNotEmpty) ...[
                                            const SizedBox(height: 24),
                                            SizedBox(
                                                height: 200,
                                                width: double.infinity,
                                                child: ClipRRect(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            20),
                                                    child: TripDefaultCover(
                                                        cover: _trip.cover,
                                                        label: _trip.stops.first
                                                            .name))),
                                            const SizedBox(height: 12),
                                            Text(
                                                _trip.route.isEmpty
                                                    ? '다녀온 도시들은 저장 후 더할 수 있어요.'
                                                    : '타임라인의 장소는 여행 상세 지도에서 편집할 수 있어요.',
                                                style: const TextStyle(
                                                    color: Colors.black54)),
                                          ],
                                        ],
                                        if (_step == 1) ...[
                                          Wrap(spacing: 8, children: [
                                            for (final mode in {
                                              'range': '정확한 기간',
                                              'month': '연월만',
                                              'year': '연도만'
                                            }.entries)
                                              ChoiceChip(
                                                  label: Text(mode.value),
                                                  selected: _trip.precision ==
                                                      mode.key,
                                                  onSelected: (_) =>
                                                      _changed(() {
                                                        _trip.precision =
                                                            mode.key;
                                                        if (mode.key !=
                                                            'range') {
                                                          _trip.startDate =
                                                              null;
                                                          _trip.endDate = null;
                                                          _trip.month = mode
                                                                      .key ==
                                                                  'year'
                                                              ? null
                                                              : DateTime.now()
                                                                  .month;
                                                        }
                                                        _suggestCover();
                                                      }))
                                          ]),
                                          const SizedBox(height: 24),
                                          if (_trip.precision == 'range')
                                            OutlinedButton.icon(
                                                onPressed: _dates,
                                                icon: const Icon(
                                                    Icons.calendar_month),
                                                label: Text(
                                                    _trip.startDate == null
                                                        ? '여행 기간 선택'
                                                        : _trip.dateLabel))
                                          else ...[
                                            TextFormField(
                                                key: ValueKey(
                                                    'year_${_trip.precision}'),
                                                initialValue: '${_trip.year}',
                                                keyboardType:
                                                    TextInputType.number,
                                                decoration:
                                                    const InputDecoration(
                                                        labelText: '여행 연도',
                                                        suffixText: '년'),
                                                onChanged: (v) => _changed(() =>
                                                    _trip.year =
                                                        int.tryParse(v) ?? 0)),
                                            if (_trip.precision == 'month')
                                              DropdownButtonFormField<int>(
                                                  initialValue: _trip.month,
                                                  items: [
                                                    for (var m = 1;
                                                        m <= 12;
                                                        m++)
                                                      DropdownMenuItem(
                                                          value: m,
                                                          child: Text('$m월'))
                                                  ],
                                                  onChanged: (m) =>
                                                      _changed(() {
                                                        _trip.month = m;
                                                        _suggestCover();
                                                      })),
                                          ],
                                          const SizedBox(height: 24),
                                          Wrap(spacing: 8, children: [
                                            for (final e in {
                                              'completed': '다녀온 여행',
                                              'planned': '예정된 여행'
                                            }.entries)
                                              ChoiceChip(
                                                  label: Text(e.value),
                                                  selected:
                                                      _trip.state == e.key,
                                                  onSelected: (_) => _changed(
                                                      () =>
                                                          _trip.state = e.key))
                                          ]),
                                        ],
                                        if (_step == 2) ...[
                                          SizedBox(
                                              height: 200,
                                              width: double.infinity,
                                              child: ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(20),
                                                  child: _trip.photos.isEmpty &&
                                                          _local.isNotEmpty
                                                      ? Image.file(
                                                          File(_local
                                                              .first.thumbPath),
                                                          fit: BoxFit.cover)
                                                      : TripCover(
                                                          trip: _trip))),
                                          const SizedBox(height: 16),
                                          Wrap(
                                              spacing: 8,
                                              children: tripCoverNames.entries
                                                  .map((e) => ChoiceChip(
                                                      label: Text(e.value),
                                                      selected:
                                                          _trip.cover == e.key,
                                                      onSelected: (_) =>
                                                          _changed(() => _trip
                                                              .cover = e.key)))
                                                  .toList()),
                                          const SizedBox(height: 16),
                                          for (final photo in _trip.photos
                                              .where((p) => p.stopId == null))
                                            ListTile(
                                                contentPadding: EdgeInsets.zero,
                                                title: const Text('저장된 사진'),
                                                trailing: IconButton(
                                                    icon:
                                                        const Icon(Icons.close),
                                                    onPressed: () => _changed(
                                                        () => _trip.photos =
                                                            _trip.photos
                                                                .where((p) =>
                                                                    p.id !=
                                                                    photo.id)
                                                                .toList()))),
                                          for (final photo in [..._local])
                                            ListTile(
                                                contentPadding: EdgeInsets.zero,
                                                leading: Image.file(
                                                    File(photo.thumbPath),
                                                    width: 48,
                                                    height: 48,
                                                    fit: BoxFit.cover),
                                                title: Text(
                                                    _local.indexOf(photo) ==
                                                                0 &&
                                                            _trip.photos.isEmpty
                                                        ? '대표 사진'
                                                        : '추가 사진'),
                                                trailing: IconButton(
                                                    icon:
                                                        const Icon(Icons.close),
                                                    onPressed: _busy
                                                        ? null
                                                        : () => _changed(() =>
                                                            _local.remove(
                                                                photo)))),
                                          if (_coverCount < 2)
                                            OutlinedButton.icon(
                                                onPressed:
                                                    _busy ? null : _photo,
                                                icon: const Icon(Icons
                                                    .add_photo_alternate_outlined),
                                                label: const Text('사진 추가')),
                                          const SizedBox(height: 12),
                                          Text(
                                              _trip.visibility == 'public'
                                                  ? '공개 중인 여행이에요. 저장하면 방문지와 시기 변경이 바로 반영돼요. 새 사진은 공개 설정에서 따로 선택해 주세요.'
                                                  : '나만 보기로 저장돼요. 공개와 추가 정보는 나중에 선택할 수 있어요.',
                                              style: const TextStyle(
                                                  fontSize: 13,
                                                  color: Colors.black54,
                                                  height: 1.5)),
                                        ],
                                      ]))),
                          Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(24, 12, 24, 20),
                              child: TripPrimaryButton(
                                  label: _step == 2
                                      ? (widget.previewOnly
                                          ? '미리보기 완료'
                                          : '이대로 저장')
                                      : '다음',
                                  busy: _busy,
                                  onPressed: !_valid
                                      ? null
                                      : () {
                                          if (_step < 2) {
                                            _changed(() => _step++);
                                          } else {
                                            _save();
                                          }
                                        })),
                        ])))));
  }
}

class TripPlacePicker extends StatefulWidget {
  const TripPlacePicker({super.key});
  @override
  State<TripPlacePicker> createState() => _TripPlacePickerState();
}

class _TripPlacePickerState extends State<TripPlacePicker> {
  String _query = '';
  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('나라나 도시 찾기')),
      body: Column(children: [
        Padding(
            padding: const EdgeInsets.all(20),
            child: TextField(
                autofocus: true,
                decoration: const InputDecoration(
                    hintText: '핀란드, 스위스, 서울…', prefixIcon: Icon(Icons.search)),
                onChanged: (q) => setState(() => _query = q))),
        Expanded(
            child: FutureBuilder<List<TripStop>>(
                future: TripPlaces.search(_query),
                builder: (context, snapshot) {
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final items = snapshot.data!;
                  return ListView(children: [
                    for (final item in items)
                      ListTile(
                          title: Text(item.name),
                          subtitle: Text(item.countryName),
                          leading: const Icon(Icons.place_outlined),
                          onTap: () => Navigator.pop(context, item)),
                    ListTile(
                        leading: const Icon(Icons.add_location_alt_outlined),
                        title: const Text('지도에서 직접 추가'),
                        subtitle: const Text('목록에 없는 도시나 방문 장소'),
                        onTap: () async {
                          final p = await Navigator.push<TripStop>(
                              context,
                              MaterialPageRoute(
                                  builder: (_) =>
                                      TripCustomPlace(initialName: _query)));
                          if (p != null && context.mounted) {
                            Navigator.pop(context, p);
                          }
                        }),
                  ]);
                })),
      ]));
}

class TripCustomPlace extends StatefulWidget {
  final String initialName;
  const TripCustomPlace({super.key, this.initialName = ''});
  @override
  State<TripCustomPlace> createState() => _TripCustomPlaceState();
}

class _TripCustomPlaceState extends State<TripCustomPlace> {
  late final _name = TextEditingController(text: widget.initialName);
  TripStop? _country;
  LatLng? _point;
  GoogleMapController? _map;
  @override
  void dispose() {
    _name.dispose();
    _map?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('방문 장소 추가')),
      body: Column(children: [
        Padding(
            padding: const EdgeInsets.all(20),
            child: Column(children: [
              TextField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: '장소 이름'),
                  onChanged: (_) => setState(() {})),
              FutureBuilder<Json>(
                  future: TripPlaces.data(),
                  builder: (context, snapshot) =>
                      DropdownButtonFormField<String>(
                          initialValue: _country?.countryId,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: '국가'),
                          items: snapshot.hasData
                              ? (snapshot.data!['countries'] as List)
                                  .map((c) => DropdownMenuItem<String>(
                                      value: c['id'] as String,
                                      child: Text(c['nameKo'] as String)))
                                  .toList()
                              : [],
                          onChanged: (id) {
                            final c = (snapshot.data!['countries'] as List)
                                .firstWhere((c) => c['id'] == id);
                            setState(() {
                              _country = TripStop(
                                  id: id!,
                                  countryId: id,
                                  countryName: c['nameKo'] as String,
                                  name: c['nameKo'] as String,
                                  lat: (c['center'][0] as num).toDouble(),
                                  lng: (c['center'][1] as num).toDouble());
                              _point = LatLng(_country!.lat, _country!.lng);
                            });
                            _map?.animateCamera(
                                CameraUpdate.newLatLngZoom(_point!, 5));
                          })),
              const SizedBox(height: 8),
              const Text('지도에서 방문한 위치를 눌러주세요.'),
            ])),
        Expanded(
            child: GoogleMap(
                initialCameraPosition:
                    const CameraPosition(target: LatLng(30, 30), zoom: 2),
                onMapCreated: (c) => _map = c,
                onTap: (p) => setState(() => _point = p),
                markers: _point == null
                    ? {}
                    : {
                        Marker(
                            markerId: const MarkerId('selected'),
                            position: _point!)
                      },
                myLocationButtonEnabled: false)),
        SafeArea(
            child: Padding(
                padding: const EdgeInsets.all(20),
                child: TripPrimaryButton(
                    label: '이 장소로 선택',
                    onPressed: _country == null ||
                            _point == null ||
                            _name.text.trim().isEmpty
                        ? null
                        : () => Navigator.pop(
                            context,
                            TripStop(
                                id: const Uuid().v4(),
                                countryId: _country!.countryId,
                                countryName: _country!.countryName,
                                name: _name.text.trim(),
                                lat: _point!.latitude,
                                lng: _point!.longitude))))),
      ]));
}

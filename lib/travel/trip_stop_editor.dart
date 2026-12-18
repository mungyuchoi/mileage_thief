import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import 'trip.dart';
import 'trip_clip_player.dart';
import 'trip_editor.dart';
import 'trip_service.dart';
import 'trip_stop_video.dart';
import 'trip_widgets.dart';

/// Changes stay local, including replacements, until the owner presses save.
class TripStopEditor extends StatefulWidget {
  final Trip trip;
  final TripStop stop;
  const TripStopEditor({super.key, required this.trip, required this.stop});

  @override
  State<TripStopEditor> createState() => _TripStopEditorState();
}

class _TripStopEditorState extends State<TripStopEditor> {
  final _form = GlobalKey<FormState>();
  final _draftId = const Uuid().v4();
  final _pending = <String, PreparedTripPhoto>{};
  late final _draft = widget.trip.copy();
  late final _index = _draft.stops.indexWhere((s) => s.id == widget.stop.id);
  late var _name = widget.stop.name;
  late var _country = widget.stop;
  late var _url = widget.stop.videoUrl ?? '';
  bool _busy = false;
  late String? _clipId = widget.stop.clipId;
  TripClipUpload? _localClip;

  List<TripPhoto> get _photos =>
      _draft.photos.where((p) => p.stopId == widget.stop.id).toList();

  @override
  void dispose() {
    unawaited(TripDraftStore.clearPhotos(_draftId).catchError((Object _) {}));
    super.dispose();
  }

  Future<void> _choosePhoto([TripPhoto? replacing]) async {
    final available =
        replacing == null ? TripStop.maxPhotos - _photos.length : 1;
    if (_busy || available < 1) return;
    setState(() => _busy = true);
    try {
      final picker = ImagePicker();
      final List<XFile> files;
      if (available == 1) {
        final file = await picker.pickImage(
            source: ImageSource.gallery,
            maxWidth: 4096,
            maxHeight: 4096,
            requestFullMetadata: false);
        if (file == null) return;
        files = [file];
      } else {
        files = await picker.pickMultiImage(
            limit: available,
            maxWidth: 4096,
            maxHeight: 4096,
            requestFullMetadata: false);
      }
      if (files.length > available) {
        throw FormatException('사진을 최대 $available장까지 선택해주세요.');
      }
      // Encode sequentially so a five-photo selection never decodes five originals together.
      for (final file in files) {
        if (!mounted) return;
        final prepared = await TripPhotoService.prepare(file.path, _draftId);
        if (!mounted) return;
        final next = TripPhoto(id: prepared.id, stopId: widget.stop.id);
        setState(() {
          if (replacing == null) {
            _draft.photos.add(next);
          } else {
            _draft.photos[_draft.photos.indexOf(replacing)] = next;
            _pending.remove(replacing.id);
          }
          _pending[next.id] = prepared;
        });
      }
    } catch (e) {
      if (mounted) tripMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chooseClip({bool fromFiles = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final path = fromFiles
          ? (await FilePicker.platform.pickFiles(
                  type: FileType.custom,
                  allowedExtensions: ['mp4'],
                  withData: false))
              ?.files
              .single
              .path
          : (await ImagePicker().pickVideo(source: ImageSource.gallery))?.path;
      if (path == null || !mounted) return;
      final clip = await TripClipUpload.prepare(File(path));
      if (!mounted) return;
      setState(() {
        _localClip = clip;
        _clipId = clip.id;
      });
    } catch (e) {
      if (mounted) tripMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      if (_draft.uid != TripService.uid) {
        throw StateError('여행을 작성한 계정으로 로그인해주세요.');
      }
      final next = TripStop(
          id: widget.stop.id,
          countryId: _country.countryId,
          countryName: _country.countryName,
          name: _name.trim(),
          lat: widget.stop.lat,
          lng: widget.stop.lng,
          routeIndex: widget.stop.routeIndex,
          visitDate: widget.stop.visitDate,
          visitTime: widget.stop.visitTime,
          clipId: _clipId,
          videoUrl: TripStopVideo.parse(_url)?.url.toString());
      final updated = _draft.copy();
      if (_index < 0) {
        final pos = updated.stops.indexWhere(
            (s) => s.routeIndex != null && s.routeIndex! > next.routeIndex!);
        updated.stops.insert(pos < 0 ? updated.stops.length : pos, next);
      } else {
        updated.stops[_index] = next;
      }
      for (final file in _pending.values) {
        await TripPhotoService.upload(file, updated.id);
      }
      await _localClip?.upload(updated.id, updated.uid);
      await TripService.save(updated, mutationId: _draftId);
      if (mounted) Navigator.pop(context, next.id);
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
          appBar: AppBar(title: Text(_index < 0 ? '경로에 지점 추가' : '지점 편집')),
          body: SafeArea(
              child: AbsorbPointer(
                  absorbing: _busy,
                  child: Form(
                      key: _form,
                      child: ListView(
                          padding: const EdgeInsets.all(22),
                          children: [
                            TextFormField(
                                initialValue: _name,
                                maxLength: 100,
                                decoration: const InputDecoration(
                                    labelText: '장소 이름',
                                    hintText: '예) 루체른 호숫가 캠핑장'),
                                onChanged: (s) => _name = s,
                                validator: (s) => s == null || s.trim().isEmpty
                                    ? '장소 이름을 입력해주세요.'
                                    : null),
                            ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.place_outlined),
                                title: Text(_country.countryName),
                                subtitle: Text(
                                    '${widget.stop.lat.toStringAsFixed(5)}, ${widget.stop.lng.toStringAsFixed(5)}'),
                                trailing: TextButton(
                                    onPressed: () async {
                                      final place =
                                          await Navigator.push<TripStop>(
                                              context,
                                              MaterialPageRoute(
                                                  builder: (_) =>
                                                      const TripPlacePicker()));
                                      if (place != null && mounted) {
                                        setState(() => _country = place);
                                      }
                                    },
                                    child: const Text('국가 변경'))),
                            const SizedBox(height: 20),
                            const Text('이곳에서 찍은 사진',
                                style: TextStyle(
                                    fontSize: 18, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 6),
                            const Text(
                                '최대 ${TripStop.maxPhotos}장까지, 한 장당 2MB 이하로 줄여 저장해요.',
                                style: TextStyle(
                                    color: Colors.black54, height: 1.5)),
                            const SizedBox(height: 12),
                            for (final photo in _photos)
                              Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: Row(children: [
                                    ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: SizedBox.square(
                                            dimension: 84,
                                            child: _pending
                                                    .containsKey(photo.id)
                                                ? Image.file(
                                                    File(_pending[photo.id]!
                                                        .thumbPath),
                                                    fit: BoxFit.cover)
                                                : TripCover(
                                                    trip: _draft,
                                                    photoIndex: _draft.photos
                                                        .indexOf(photo)))),
                                    const Spacer(),
                                    TextButton(
                                        onPressed: () => _choosePhoto(photo),
                                        child: const Text('사진 교체')),
                                    IconButton(
                                        tooltip: '사진 삭제',
                                        onPressed: () => setState(() {
                                              _draft.photos.remove(photo);
                                              _pending.remove(photo.id);
                                            }),
                                        icon: const Icon(Icons.delete_outline)),
                                  ])),
                            if (_photos.length < TripStop.maxPhotos)
                              OutlinedButton.icon(
                                  onPressed: _choosePhoto,
                                  icon: const Icon(
                                      Icons.add_photo_alternate_outlined),
                                  label: Text(
                                      '사진 추가 (${_photos.length}/${TripStop.maxPhotos})')),
                            const SizedBox(height: 22),
                            const Text('직접 찍은 영상',
                                style: TextStyle(
                                    fontSize: 18, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 6),
                            const Text('지점마다 MP4 영상 1개를 25MB까지 올릴 수 있어요.',
                                style: TextStyle(
                                    color: Colors.black54, height: 1.5)),
                            const SizedBox(height: 8),
                            if (_clipId != null)
                              Row(children: [
                                Expanded(
                                    child: TextButton.icon(
                                        onPressed: () => TripClipPlayer.open(
                                            context, _draft, _clipId!,
                                            local: _localClip?.file),
                                        icon: const Icon(
                                            Icons.play_circle_outline),
                                        label: Text(_localClip == null
                                            ? '저장한 영상 보기'
                                            : '미리보기 · ${(_localClip!.size / 1000000).toStringAsFixed(1)}MB'))),
                                IconButton(
                                    tooltip: '직접 올린 영상 삭제',
                                    onPressed: () => setState(() {
                                          _localClip = null;
                                          _clipId = null;
                                        }),
                                    icon: const Icon(Icons.delete_outline)),
                              ]),
                            OutlinedButton.icon(
                                onPressed: _chooseClip,
                                icon: const Icon(Icons.video_library_outlined),
                                label:
                                    Text(_clipId == null ? '영상 선택' : '영상 교체')),
                            TextButton.icon(
                                onPressed: () => _chooseClip(fromFiles: true),
                                icon: const Icon(Icons.folder_outlined),
                                label: const Text('파일에서 MP4 선택')),
                            const SizedBox(height: 20),
                            TextFormField(
                                initialValue: _url,
                                keyboardType: TextInputType.url,
                                autocorrect: false,
                                maxLines: 2,
                                minLines: 1,
                                decoration: const InputDecoration(
                                    labelText: '영상 링크 (선택)',
                                    hintText: 'YouTube 또는 Instagram 릴스',
                                    helperText: '영상 링크를 지우면 이 지점에서 삭제돼요.',
                                    helperMaxLines: 2,
                                    errorMaxLines: 2),
                                onChanged: (s) => _url = s,
                                validator: (s) => s == null ||
                                        s.trim().isEmpty ||
                                        TripStopVideo.parse(s) != null
                                    ? null
                                    : 'YouTube 영상 또는 Instagram 릴스의 https 링크만 가능해요.'),
                            const SizedBox(height: 18),
                            Text(
                                widget.trip.visibility == 'public'
                                    ? '공개 여행의 지점 이름과 위치는 바로 공개돼요. 새 사진, 직접 올린 영상, 영상 링크는 저장 후 공개 설정에서 각각 선택해주세요.'
                                    : '나만 볼 수 있게 저장돼요. 공개할 사진과 영상은 저장 후 여행 상세에서 직접 선택할 수 있어요.',
                                style: const TextStyle(
                                    height: 1.5, color: tripAccent)),
                            const SizedBox(height: 26),
                            TripPrimaryButton(
                                label: '지점 저장하기',
                                busy: _busy,
                                onPressed: _save),
                          ]))))));
}

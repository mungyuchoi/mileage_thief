import 'dart:async';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'trip.dart';
import 'trip_service.dart';
import 'trip_widgets.dart';

bool isSharedAlbumUrl(String input) {
  if (input.length > 2048) return false;
  final link = Uri.tryParse(input);
  if (link == null ||
      !link.isScheme('https') ||
      link.hasPort ||
      link.userInfo.isNotEmpty ||
      input.contains(RegExp(r'[\s\\]'))) {
    return false;
  }
  return switch (link.host) {
    'photos.app.goo.gl' =>
      RegExp(r'^/[a-zA-Z0-9_-]{6,150}/?$').hasMatch(link.path),
    'photos.google.com' =>
      RegExp(r'^/share/[a-zA-Z0-9_-]{8,180}/?$').hasMatch(link.path) &&
          RegExp(r'^[a-zA-Z0-9_-]{6,180}$')
              .hasMatch(link.queryParameters['key'] ?? ''),
    _ => false,
  };
}

/// The server owns the import. Closing this page stops only the status checks.
/// A new instance discovers any in-progress import by its signed-in owner.
class TripAlbumScreen extends StatefulWidget {
  const TripAlbumScreen({super.key, this.request = TripService.importAlbum});
  final Future<Json> Function(String? url) request;
  @override
  State<TripAlbumScreen> createState() => _TripAlbumScreenState();
}

class _TripAlbumScreenState extends State<TripAlbumScreen> {
  final _url = TextEditingController();
  final _numbers = NumberFormat.decimalPattern('ko');
  Timer? _timer;
  Json? _progress;
  String? _error;
  int _generation = 0;
  int _misses = 0;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _poll(_generation);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _url.dispose();
    super.dispose();
  }

  bool _current(int generation) => mounted && generation == _generation;
  void _schedule(int generation) {
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 6), () => _poll(generation));
  }

  void _finish({String? id, String? error}) {
    _timer?.cancel();
    _generation++;
    _submitting = false;
    if (id != null &&
        id.isNotEmpty &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, id);
      return;
    }
    setState(() {
      _progress = null;
      _error = error ?? '내 여행 목록에서 여행기록을 확인해 주세요.';
    });
  }

  Future<void> _poll(int generation, {String? fallback}) async {
    try {
      final data = await widget.request(null);
      if (!_current(generation)) return;
      _misses = 0;
      if (data['state'] == 'running') {
        // Another device can start a second album between two checks.
        if (_progress?['id'] != null && data['id'] != _progress?['id']) {
          _finish(error: '다른 앨범을 처리하고 있어요. 내 여행 목록에서 이전 결과를 확인해 주세요.');
          return;
        }
        setState(() {
          _progress = data;
          _error = null;
        });
      } else if (_progress != null) {
        // A cold start can briefly return the previous job. Only a job we
        // have seen running can complete via polling before the call returns.
        final matches = data['id'] != null && data['id'] == _progress?['id'];
        if (data['state'] == 'done' && matches) {
          _finish(id: data['id'] as String);
          return;
        }
        if (!_submitting || (matches && data['state'] == 'failed')) {
          _finish(
              error: data['state'] == 'failed'
                  ? data['message'] as String? ??
                      '앨범을 가져오지 못했어요. 공유 설정을 확인해 주세요.'
                  : fallback);
          return;
        }
      }
    } catch (_) {
      if (!_current(generation) || _progress == null) return;
      if (++_misses >= 3) {
        _finish(error: '연결이 끊겼어요. 다시 열면 진행 중인 여행을 확인할 수 있어요.');
        return;
      }
    }
    if (_progress != null) _schedule(generation);
  }

  Future<void> _start() async {
    if (_progress != null) return;
    final value = _url.text.trim();
    if (!isSharedAlbumUrl(value)) {
      setState(() => _error = 'Google 포토 앨범의 공유 링크를 붙여넣어 주세요.');
      return;
    }
    FocusScope.of(context).unfocus();
    final generation = ++_generation;
    setState(() {
      _error = null;
      _progress = {};
      _submitting = true;
      _misses = 0;
    });
    _schedule(generation);
    try {
      final result = await widget.request(value);
      if (_current(generation)) _finish(id: result['id'] as String?);
    } catch (e) {
      if (!_current(generation)) return;
      if (e is FirebaseFunctionsException &&
          !const {
            'already-exists',
            'deadline-exceeded',
            'unavailable',
            'internal'
          }.contains(e.code)) {
        _finish(error: e.message ?? '앨범의 공유 설정을 확인해 주세요.');
        return;
      }
      // The phone can lose its HTTP connection while the server keeps working.
      // Never submit the URL again automatically.
      _submitting = false;
      _timer?.cancel();
      await _poll(++_generation, fallback: '앨범을 불러오지 못했어요. 다시 시도해 주세요.');
    }
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (!mounted || _progress != null) return;
    if (text == null || text.isEmpty) {
      setState(() => _error = '먼저 Google 포토에서 앨범 링크를 복사해 주세요.');
      return;
    }
    _url.text = text;
    setState(() => _error = null);
  }

  @override
  Widget build(BuildContext context) {
    final total = (_progress?['total'] as num?)?.toInt() ?? 0;
    final checked = (_progress?['checked'] as num?)?.toInt() ?? 0;
    final located = (_progress?['located'] as num?)?.toInt() ?? 0;
    final photos = (_progress?['photos'] as num?)?.toInt() ?? 0;
    final waiting = _progress != null;
    final grouping = total > 0 && checked >= total;
    return Scaffold(
        appBar: AppBar(title: const Text('Google 포토 앨범')),
        body: SafeArea(
            child: ListView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                children: [
              Align(
                  alignment: Alignment.centerLeft,
                  child: CircleAvatar(
                      radius: 28,
                      foregroundColor: tripAccent,
                      backgroundColor: const Color(0xfff4efe8),
                      child: Icon(
                          waiting
                              ? Icons.route_outlined
                              : Icons.photo_library_outlined,
                          size: 28))),
              const SizedBox(height: 24),
              Text(
                  waiting
                      ? (grouping ? '방문지를 정리하고 있어요' : '촬영 장소를 찾고 있어요')
                      : '앨범 링크 하나로\n여행 지도를 만들어 보세요',
                  style: const TextStyle(
                      fontSize: 24, height: 1.35, fontWeight: FontWeight.w800)),
              const SizedBox(height: 16),
              if (waiting) ...[
                Text(total > 0
                    ? '${_numbers.format(checked)} / ${_numbers.format(total)}개 확인 · 위치 ${_numbers.format(located)}개'
                    : '공유 앨범을 열고 있어요.'),
                if (grouping && photos > 0)
                  Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('대표 사진 ${_numbers.format(photos)}장을 저장했어요.')),
                const SizedBox(height: 14),
                LinearProgressIndicator(
                    semanticsLabel: '앨범 확인 중',
                    minHeight: 7,
                    borderRadius: BorderRadius.circular(8),
                    color: tripAccent,
                    value: total > 0 && !grouping
                        ? (checked / total).clamp(0, 1)
                        : null),
                const SizedBox(height: 28),
                const Text('이 화면을 닫아도 계속 진행돼요. 완료되면 내 여행에 나타나요.',
                    style: TextStyle(height: 1.6, color: Colors.black54)),
                const SizedBox(height: 24),
                TripPrimaryButton(
                    label: '내 여행으로 돌아가기',
                    onPressed: () => Navigator.pop(context))
              ] else ...[
                const Text('Google 포토에서 앨범을 열고\n공유 → 링크 복사를 눌러 주세요.',
                    style: TextStyle(height: 1.6, color: Colors.black54)),
                const SizedBox(height: 22),
                TextField(
                    controller: _url,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _start(),
                    onChanged: (_) {
                      if (_error != null) setState(() => _error = null);
                    },
                    decoration: InputDecoration(
                        labelText: '공유 앨범 링크',
                        hintText: 'https://photos.app.goo.gl/…',
                        errorText: _error,
                        errorMaxLines: 4,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14)),
                        suffixIcon: IconButton(
                            tooltip: '붙여넣기',
                            onPressed: _paste,
                            icon: const Icon(Icons.content_paste_rounded)))),
                const SizedBox(height: 18),
                TripPrimaryButton(label: '내 여행 만들기', onPressed: _start),
                const SizedBox(height: 22),
                const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.lock_outline, color: tripAccent, size: 18),
                      SizedBox(width: 8),
                      Expanded(
                          child: Text(
                              '촬영 시각과 GPS로 방문지를 잇고 압축한 대표 사진을 나만 보기로 저장해요. 앨범 링크는 여행에 공개되지 않아요. Google 포토의 공유 설정은 그대로예요.',
                              style: TextStyle(
                                  height: 1.55,
                                  fontSize: 13,
                                  color: Colors.black54)))
                    ])
              ],
              const SizedBox(height: 8),
              Wrap(children: [
                TextButton(
                    onPressed: () =>
                        launchUrl(Uri.https('www.geonames.org', '/')),
                    child: const Text('인근 지명 © GeoNames',
                        style: TextStyle(fontSize: 12))),
                TextButton(
                    onPressed: () => launchUrl(
                        Uri.https('creativecommons.org', '/licenses/by/4.0/')),
                    child: const Text('CC BY 4.0',
                        style: TextStyle(fontSize: 12))),
              ]),
            ])));
  }
}

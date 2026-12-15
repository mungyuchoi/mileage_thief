import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:fluttertoast/fluttertoast.dart';

bool isTravelReelPage(Uri? uri) =>
    uri != null &&
    uri.scheme == 'https' &&
    uri.host == 'milecatch.com' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    uri.path == '/travel';

class TravelReelScreen extends StatefulWidget {
  const TravelReelScreen({super.key, required this.uid});
  final String uid;

  @override
  State<TravelReelScreen> createState() => _TravelReelScreenState();
}

class _TravelReelScreenState extends State<TravelReelScreen> {
  late final StreamSubscription<User?> _auth;
  Timer? _timeout;
  int _attempt = 0;
  bool _connecting = false;
  bool _ready = false;
  bool _failed = false;
  final _file = BytesBuilder(copy: false);

  bool get _sameUser {
    final user = FirebaseAuth.instance.currentUser;
    return user != null && !user.isAnonymous && user.uid == widget.uid;
  }

  @override
  void initState() {
    super.initState();
    _auth = FirebaseAuth.instance.authStateChanges().listen((user) {
      if (mounted &&
          (user == null || user.uid != widget.uid || user.isAnonymous)) {
        _attempt++;
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });
    _start();
  }

  void _start() {
    final attempt = ++_attempt;
    _ready = _connecting = _failed = false;
    _file.clear();
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 40), () => _fail(attempt));
  }

  void _fail(int attempt) {
    if (!mounted || _attempt != attempt) return;
    _timeout?.cancel();
    setState(() => _failed = true);
  }

  Future<void> _login(InAppWebViewController web, int attempt) async {
    if (_connecting || _ready || _failed || attempt != _attempt || !mounted) {
      return;
    }
    _connecting = true;
    try {
      if (!_sameUser || !isTravelReelPage(await web.getUrl())) {
        return _fail(attempt);
      }
      final response =
          await FirebaseFunctions.instanceFor(region: 'asia-northeast3')
              .httpsCallable('createWebViewCustomToken')
              .call();
      final token = response.data['token'] as String;
      if (!mounted || _failed || attempt != _attempt || !_sameUser) return;
      // Send credentials only to the trusted top-level document, never via a
      // URL, persistent cookie or an iframe-accessible token request handler.
      final result = await web.callAsyncJavaScript(
        functionBody: """
          if (window !== window.top || location.origin !== 'https://milecatch.com'
              || location.pathname !== '/travel' || !window.startMileCatchReel) return false;
          return await window.startMileCatchReel(token, uid);
        """,
        arguments: {'token': token, 'uid': widget.uid},
      );
      if (result?.value != true) return _fail(attempt);
      if (!mounted || _failed || attempt != _attempt || !_sameUser) return;
      _timeout?.cancel();
      setState(() => _ready = true);
    } catch (_) {
      _fail(attempt);
    }
  }

  Future<bool> _save(List<dynamic> args, int attempt) async {
    if (!mounted ||
        !_ready ||
        _failed ||
        attempt != _attempt ||
        !_sameUser ||
        args.length != 3) {
      return false;
    }
    try {
      final offset = args[0] as int;
      final size = args[1] as int;
      final chunk = args[2] as String;
      if (offset == 0) _file.clear();
      if (size < 12 ||
          size > 25000000 ||
          offset != _file.length ||
          chunk.length > 350000) {
        return false;
      }
      final bytes = base64Decode(chunk);
      if (bytes.isEmpty || offset + bytes.length > size) return false;
      _file.add(bytes);
      if (_file.length < size) return true;
      final data = _file.takeBytes();
      if (String.fromCharCodes(data, 4, 8) != 'ftyp') return false;
      final path = await FilePicker.platform.saveFile(
        dialogTitle: '여행 영상 저장',
        fileName: 'MileCatch-${DateTime.now().millisecondsSinceEpoch}.mp4',
        bytes: data,
        type: FileType.video,
      );
      if (mounted && path != null) Fluttertoast.showToast(msg: '영상을 저장했어요.');
      return true;
    } catch (_) {
      _file.clear();
      return false;
    }
  }

  @override
  void dispose() {
    _auth.cancel();
    _timeout?.cancel();
    _file.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final attempt = _attempt;
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text('여행영상'),
        actions: [
          IconButton(
            tooltip: '홈으로',
            icon: const Icon(Icons.home_outlined),
            onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: _failed
            ? Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text('여행 영상에 연결하지 못했어요.'),
                TextButton(
                    onPressed: () => setState(_start),
                    child: const Text('다시 시도')),
              ]))
            : Stack(fit: StackFit.expand, children: [
                InAppWebView(
                  key: ValueKey(attempt),
                  initialUrlRequest: URLRequest(
                      url: WebUri('https://milecatch.com/travel?reel=new')),
                  initialSettings: InAppWebViewSettings(
                    applicationNameForUserAgent: 'MileCatchReel/1',
                    allowsInlineMediaPlayback: true,
                    mediaPlaybackRequiresUserGesture: false,
                    useShouldOverrideUrlLoading: true,
                    allowFileAccess: false,
                    allowContentAccess: false,
                    supportZoom: false,
                  ),
                  shouldOverrideUrlLoading: (_, action) async =>
                      isTravelReelPage(action.request.url)
                          ? NavigationActionPolicy.ALLOW
                          : NavigationActionPolicy.CANCEL,
                  onWebViewCreated: (web) {
                    web.addJavaScriptHandler(
                        handlerName: 'reel.save',
                        callback: (args) => _save(args, attempt));
                  },
                  onLoadStop: (web, _) => _login(web, attempt),
                  onReceivedError: (_, request, __) {
                    if (request.isForMainFrame == true) _fail(attempt);
                  },
                  onReceivedHttpError: (_, request, __) {
                    if (request.isForMainFrame == true) _fail(attempt);
                  },
                ),
                if (!_ready)
                  const ColoredBox(
                      color: Colors.white,
                      child: Center(child: CircularProgressIndicator())),
              ]),
      ),
    );
  }
}

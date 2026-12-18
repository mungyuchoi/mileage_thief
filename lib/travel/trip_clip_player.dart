import 'dart:io';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'trip.dart';
import 'trip_service.dart';

/// Network playback requests only the necessary ranges from the protected gateway.
class TripClipPlayer extends StatefulWidget {
  final Trip trip;
  final String clipId;
  final File? local;
  const TripClipPlayer._(this.trip, this.clipId, this.local);

  static Future<void> open(BuildContext context, Trip trip, String clipId,
      {File? local}) {
    return Navigator.push<void>(
        context,
        MaterialPageRoute(
            builder: (_) => TripClipPlayer._(trip, clipId, local)));
  }

  @override
  State<TripClipPlayer> createState() => _TripClipPlayerState();
}

class _TripClipPlayerState extends State<TripClipPlayer> {
  VideoPlayerController? _player;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final local = widget.local;
      final VideoPlayerController player;
      if (local != null) {
        player = VideoPlayerController.file(local);
      } else {
        final user = FirebaseAuth.instance.currentUser;
        final token = user != null && user.uid == widget.trip.uid
            ? await user.getIdToken()
            : null;
        if (!mounted) return;
        player = VideoPlayerController.networkUrl(
            TripService.clipUrl(widget.trip.id, widget.clipId),
            httpHeaders: {if (token != null) 'Authorization': 'Bearer $token'});
      }
      _player = player;
      await player.initialize();
      if (!mounted) return;
      setState(() {});
      await player.play();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  Future<void> _toggle(VideoPlayerController player) async {
    try {
      if (player.value.isPlaying) {
        await player.pause();
      } else {
        if (player.value.position >= player.value.duration) {
          await player.seekTo(Duration.zero);
        }
        if (mounted) await player.play();
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Widget _unavailable() => const Center(
      child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('영상을 재생할 수 없어요.\n연결 상태와 영상 형식, 공개 범위를 확인해주세요.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, height: 1.6))));

  @override
  Widget build(BuildContext context) {
    final player = _player;
    return Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(widget.local == null ? '여행 영상' : '영상 미리보기')),
        body: SafeArea(
            child: _failed
                ? _unavailable()
                : player == null || !player.value.isInitialized
                    ? const Center(
                        child: CircularProgressIndicator(color: Colors.white))
                    : ValueListenableBuilder<VideoPlayerValue>(
                        valueListenable: player,
                        child: VideoPlayer(player),
                        builder: (context, value, video) {
                          if (value.hasError) return _unavailable();
                          return Column(children: [
                            Expanded(
                                child: Center(
                                    child: AspectRatio(
                                        aspectRatio: value.aspectRatio,
                                        child: video))),
                            Row(children: [
                              IconButton(
                                  tooltip: value.isPlaying ? '일시 정지' : '재생',
                                  icon: Icon(
                                      value.isPlaying
                                          ? Icons.pause
                                          : Icons.play_arrow,
                                      color: Colors.white),
                                  onPressed: () => _toggle(player)),
                              Expanded(
                                  child: VideoProgressIndicator(player,
                                      allowScrubbing: true,
                                      colors: const VideoProgressColors(
                                          playedColor: Colors.white,
                                          bufferedColor: Colors.white38,
                                          backgroundColor: Colors.white24))),
                              const SizedBox(width: 16),
                            ]),
                          ]);
                        })));
  }
}

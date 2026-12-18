import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'trip_widgets.dart';

/// Only embed URLs constructed from validated video IDs, never user-supplied HTML.
class TripStopVideo {
  final String id;
  final bool reel;
  const TripStopVideo._(this.id, this.reel);

  String get provider => reel ? 'Instagram' : 'YouTube';
  Uri get url => Uri.parse(reel
      ? 'https://www.instagram.com/reel/$id/'
      : 'https://www.youtube.com/watch?v=$id');
  Uri get embed => Uri.parse(reel
      ? 'https://www.instagram.com/reel/$id/embed/'
      : 'https://www.youtube.com/embed/$id?autoplay=1&playsinline=1');

  static TripStopVideo? parse(String? raw) {
    final uri = Uri.tryParse(raw?.trim() ?? '');
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443) {
      return null;
    }
    final path = uri.path.replaceFirst(RegExp(r'/$'), '');
    if (uri.host == 'instagram.com' || uri.host == 'www.instagram.com') {
      final match = RegExp(r'^/reel/([A-Za-z0-9_-]{5,30})$').firstMatch(path);
      return match == null ? null : TripStopVideo._(match[1]!, true);
    }
    final String? id;
    if (uri.host == 'youtu.be') {
      id = path.startsWith('/') ? path.substring(1) : null;
    } else if (const {'youtube.com', 'www.youtube.com', 'm.youtube.com'}
        .contains(uri.host)) {
      id = path == '/watch'
          ? uri.queryParameters['v']
          : RegExp(r'^/(?:shorts|live)/([^/]+)$').firstMatch(path)?[1];
    } else {
      return null;
    }
    return id != null && RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)
        ? TripStopVideo._(id, false)
        : null;
  }

  Future<void> play(BuildContext context) async {
    final info = await PackageInfo.fromPlatform();
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (context) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                  height: MediaQuery.sizeOf(context).height * (reel ? .65 : .4),
                  child: InAppWebView(
                    initialUrlRequest: URLRequest(
                        url: WebUri(embed.toString()),
                        headers: {'Referer': 'https://${info.packageName}/'}),
                    initialSettings: InAppWebViewSettings(
                        mediaPlaybackRequiresUserGesture: false,
                        allowsInlineMediaPlayback: true,
                        useShouldOverrideUrlLoading: true),
                    shouldOverrideUrlLoading: (_, action) async {
                      if (!action.isForMainFrame) {
                        return NavigationActionPolicy.ALLOW;
                      }
                      final target = action.request.url;
                      return target != null &&
                              target.scheme == 'https' &&
                              target.host == embed.host
                          ? NavigationActionPolicy.ALLOW
                          : NavigationActionPolicy.CANCEL;
                    },
                  )),
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(children: [
                    Expanded(
                        child: TextButton.icon(
                            onPressed: () async {
                              try {
                                if (await launchUrl(url,
                                    mode: LaunchMode.externalApplication)) {
                                  if (context.mounted) Navigator.pop(context);
                                  return;
                                }
                              } catch (_) {
                                // Show the same recovery when a platform has no URL handler.
                              }
                              if (context.mounted) {
                                tripMessage(context, '링크를 열지 못했어요.');
                              }
                            },
                            icon: const Icon(Icons.open_in_new),
                            label: Text('$provider에서 열기'))),
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('닫기')),
                  ])),
            ])));
  }
}

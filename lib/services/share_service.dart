import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'notification_service.dart';

/// Provide an anchor for the iPad share sheet even from a WebView bridge.
Future<ShareResult> shareMilecatchText(String text) {
  final overlay = NotificationService.navigatorKey.currentState?.overlay;
  final box = overlay?.context.findRenderObject();
  return SharePlus.instance.share(ShareParams(
    text: text,
    sharePositionOrigin: box is RenderBox && box.hasSize
        ? Rect.fromCenter(
            center: box.localToGlobal(box.size.center(Offset.zero)),
            width: 1,
            height: 1)
        : null,
  ));
}

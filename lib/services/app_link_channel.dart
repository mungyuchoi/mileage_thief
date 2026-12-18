import 'package:flutter/services.dart';
import 'milecatch_link.dart';

/// The native side queues the initial link until the first home frame.
class AppLinkChannel {
  AppLinkChannel(this.onLink);

  static const _channel = MethodChannel('milecatch/app_links');
  final Future<void> Function(MilecatchLink) onLink;
  bool _initialized = false;
  Uri? _lastUri;
  final _elapsed = Stopwatch();

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openLink') await receive(call.arguments);
    });
    try {
      await receive(await _channel.invokeMethod<String>('getInitialLink'));
    } on MissingPluginException {
      // Only the mobile targets expose this channel.
    } on PlatformException {
      // The listener remains available to handle subsequent opens.
    }
  }

  Future<bool> receive(Object? value) async {
    final link = MilecatchLink.parse(value);
    if (link == null) return false;
    final canonical = link.uri;
    if (_lastUri == canonical &&
        _elapsed.elapsed < const Duration(seconds: 2)) {
      return true;
    }
    _lastUri = canonical;
    _elapsed
      ..reset()
      ..start();
    await onLink(link);
    return true;
  }
}

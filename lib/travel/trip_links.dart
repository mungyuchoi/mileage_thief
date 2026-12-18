import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../main.dart';
import '../services/milecatch_link.dart';
import 'trip_screens.dart';
import 'trip_service.dart';

class TripLinks {
  static Future<void> openLibrary() async {
    await TripFeatures.ensureLoaded();
    if (!TripFeatures.public) {
      final opened = await launchUrl(MilecatchLink.trips.uri,
          mode: LaunchMode.inAppBrowserView);
      if (!opened) throw StateError('Trip viewer unavailable');
      return;
    }
    navigatorKey.currentState?.push(MaterialPageRoute(
        builder: (_) => const TravelRecordsScreen(explore: true)));
  }

  static Future<void> open(Object? input) async {
    if (input is! String ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(input)) {
      return;
    }
    if (!TripFeatures.records) {
      await TripFeatures.ensureLoaded();
      if (!TripFeatures.records) {
        // Open the public web page without sending the OS the same app link.
        final opened = await launchUrl(MilecatchLink.trip(input).uri,
            mode: LaunchMode.inAppBrowserView);
        if (!opened) throw StateError('Trip viewer unavailable');
        return;
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      navigatorKey.currentState?.push(
          MaterialPageRoute(builder: (_) => TripDetailScreen(tripId: input)));
    });
    WidgetsBinding.instance.scheduleFrame();
  }
}

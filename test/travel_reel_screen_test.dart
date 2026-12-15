import 'package:flutter_test/flutter_test.dart';

import 'package:mileage_thief/screen/travel_reel_screen.dart';

void main() {
  test('allow only the MileCatch travel page for app sign-in', () {
    expect(isTravelReelPage(null), isFalse);
    for (final url in [
      'https://milecatch.com/travel?reel=new',
      'https://milecatch.com/travel?trip=example&reel=1',
      'https://milecatch.com/travel',
    ]) {
      expect(isTravelReelPage(Uri.parse(url)), isTrue, reason: url);
    }
    for (final url in [
      'http://milecatch.com/travel',
      'https://milecatch.com.example.org/travel',
      'https://example.org@milecatch.com/travel',
      'https://milecatch.com:444/travel',
      'https://milecatch.com/login',
      'https://milecatch.com/travel/other',
      'file:///travel',
    ]) {
      expect(isTravelReelPage(Uri.parse(url)), isFalse, reason: url);
    }
  });
}

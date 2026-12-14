import 'package:flutter_test/flutter_test.dart';
import 'package:liberated_beats/providers/open_beatmix_provider.dart';

import '../fakes.dart';

void main() {
  test('open and close swap the current playlist and notify once each', () {
    final provider = OpenBeatMixProvider();
    final first = mix('https://a.example.com', 1, 'First');
    var notified = 0;
    provider.addListener(() => notified++);

    expect(provider.current, isNull);

    provider.open(first);
    expect(provider.current, same(first));
    expect(notified, 1);

    provider.close();
    expect(provider.current, isNull);
    expect(notified, 2);

    // closing with nothing open is a no-op
    provider.close();
    expect(notified, 2);
  });
}

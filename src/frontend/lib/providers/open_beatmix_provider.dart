import 'package:flutter/foundation.dart';
import 'package:liberated_beats/models/beat_models.dart';

/// The playlist open over the tabs, null when the tabs are showing. Lives
/// above the app shell so every tab can open a mix without pushing a route,
/// a route would cover the mini player and the bottom navigation.
class OpenBeatMixProvider extends ChangeNotifier {
  BeatMix? _current;

  BeatMix? get current => _current;

  void open(BeatMix beatMix) {
    _current = beatMix;
    notifyListeners();
  }

  void close() {
    if (_current == null) return;
    _current = null;
    notifyListeners();
  }
}

import 'package:flutter/foundation.dart';

/// Keeps the first frame independent from preferences, backend discovery, and
/// audio plugin initialization. The app shell is shown as soon as local
/// settings and the saved server list have loaded.
final class AppStartupProvider extends ChangeNotifier {
  bool _ready = false;

  bool get ready => _ready;

  void markReady() {
    if (_ready) return;
    _ready = true;
    notifyListeners();
  }
}

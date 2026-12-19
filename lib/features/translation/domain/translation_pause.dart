import 'dart:async';

import 'repositories/translation_repository.dart';

/// One gate per translation. Nested retries and parallel workers inherit the
/// same zone, while probes, trials and unrelated books stay independent.
class TranslationPause {
  static final Object _key = Object();
  static TranslationPause? get current =>
      Zone.current[_key] as TranslationPause?;

  Future<T> run<T>(Future<T> Function() body) =>
      runZoned(body, zoneValues: {_key: this});

  final Stopwatch elapsed = Stopwatch();
  Completer<void>? _resume;
  bool _cancelled = false;
  bool get paused => _resume != null;

  void pause() {
    if (_cancelled) return;
    elapsed.stop();
    _resume ??= Completer<void>();
  }

  void resume() {
    final signal = _resume;
    _resume = null;
    if (signal != null) {
      if (!_cancelled) elapsed.start();
      signal.complete();
    }
  }

  void cancel() {
    _cancelled = true;
    resume();
  }

  Future<void> wait() async {
    // A second pause can arrive before the first resume's microtask runs.
    while (_resume != null) {
      await _resume!.future;
    }
    if (_cancelled) throw const TranslationCancelledException();
  }
}

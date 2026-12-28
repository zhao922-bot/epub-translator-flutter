import 'dart:async';
import 'dart:collection';

import '../../domain/translation_pause.dart';

/// A request budget shared by batches, retries and individual fallbacks.
/// Acquire only around the HTTP request, never around a parent batch that can
/// enqueue child requests (which would deadlock when all permits are held).
class TranslationRequestBudget {
  TranslationRequestBudget(int concurrency)
    : _requests = TranslationConcurrencyLimit(concurrency);

  final TranslationConcurrencyLimit _requests;
  int get limit => _requests.limit;
  final Stopwatch _clock = Stopwatch()..start();
  Duration _cooldownUntil = Duration.zero;
  Duration _pacedUntil = Duration.zero;
  Duration _nextStart = Duration.zero;

  /// Shared server cooldown. Starts already in flight can finish; every new
  /// request (including queued fallbacks) observes the latest deadline.
  void deferFor(Duration delay) {
    final deadline = _clock.elapsed + delay;
    if (deadline > _cooldownUntil) _cooldownUntil = deadline;
    _pacedUntil = _cooldownUntil + const Duration(seconds: 30);
  }

  Future<void> _waitForStart(void Function()? throwIfCancelled) async {
    while (true) {
      throwIfCancelled?.call();
      final now = _clock.elapsed;
      final deadline = _nextStart > _cooldownUntil
          ? _nextStart
          : _cooldownUntil;
      if (now >= deadline) {
        // Brief spacing after a limit avoids waking all workers together.
        _nextStart = now < _pacedUntil
            ? now + const Duration(milliseconds: 200)
            : now;
        return;
      }
      final remaining = deadline - now;
      await Future<void>.delayed(
        remaining > const Duration(milliseconds: 50)
            ? const Duration(milliseconds: 50)
            : remaining,
      );
    }
  }

  Future<T> run<T>(
    Future<T> Function() request, {
    void Function()? throwIfCancelled,
  }) {
    return _requests.run(() async {
      final gate = TranslationPause.current;
      if (gate != null) await gate.wait();
      if (_clock.elapsed < _cooldownUntil || _clock.elapsed < _pacedUntil) {
        await _waitForStart(throwIfCancelled);
      } else {
        throwIfCancelled?.call();
      }
      return request();
    });
  }
}

/// FIFO permits independent of network pacing and pause. A released slot is
/// handed directly to the next waiter, including after a failed operation.
class TranslationConcurrencyLimit {
  TranslationConcurrencyLimit(int concurrency)
    : limit = concurrency < 1 ? 1 : concurrency;

  final int limit;
  int _active = 0;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() operation) async {
    if (_active < limit) {
      _active += 1;
    } else {
      final Completer<void> ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    }
    try {
      return await operation();
    } finally {
      if (_waiting.isEmpty) {
        _active -= 1;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }
}

/// Fixed worker count, rather than fixed windows. Stops claiming work after
/// the first failure, drains already-started work, then preserves its stack.
class TranslationWorkQueue {
  const TranslationWorkQueue();

  Future<List<R>> map<T, R>(
    List<T> items, {
    required int concurrency,
    required Future<R> Function(T item, int index) process,
    void Function()? throwIfCancelled,
    bool waitForResume = true,
  }) async {
    if (items.isEmpty) return <R>[];
    final int limit = concurrency < 1 ? 1 : concurrency;
    final List<R?> results = List<R?>.filled(items.length, null);
    int next = 0;
    Object? failure;
    StackTrace? failureStack;

    Future<void> worker() async {
      while (failure == null && next < items.length) {
        try {
          final gate = waitForResume ? TranslationPause.current : null;
          if (gate != null) {
            await gate.wait();
            if (failure != null || next >= items.length) return;
          }
          throwIfCancelled?.call();
          final int index = next++;
          results[index] = await process(items[index], index);
        } catch (error, stack) {
          failure ??= error;
          failureStack ??= stack;
        }
      }
    }

    await Future.wait<void>(<Future<void>>[
      for (int i = 0; i < limit && i < items.length; i++) worker(),
    ]);
    if (failure != null) {
      Error.throwWithStackTrace(failure!, failureStack!);
    }
    return <R>[for (final R? result in results) result as R];
  }
}

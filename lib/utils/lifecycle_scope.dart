import 'dart:async';

/// Lightweight resource scope mixin for GetxController or State classes.
/// Tracks timers, stream subscriptions, synchronous disposers, and async task
/// generations so resources are deterministically cleaned up on close/dispose.
mixin LifecycleScopeMixin {
  final List<Timer> _timers = <Timer>[];
  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];
  final List<void Function()> _disposers = <void Function()>[];
  bool _disposed = false;
  int _generation = 0;

  bool get isScopeDisposed => _disposed;
  int get currentGeneration => _generation;

  /// Increments and returns the active generation token for cancellable async
  /// flows (e.g. new search query, episode switch, quality switch).
  int nextGeneration() => ++_generation;

  /// Returns true when the owner is still alive and [gen] matches the latest
  /// generation token.
  bool isTaskAlive(int gen) => !_disposed && gen == _generation;

  Timer trackTimer(Timer timer) {
    if (_disposed) {
      timer.cancel();
      return timer;
    }
    _timers.add(timer);
    return timer;
  }

  StreamSubscription<T> trackSub<T>(StreamSubscription<T> sub) {
    if (_disposed) {
      unawaited(sub.cancel());
      return sub;
    }
    _subs.add(sub);
    return sub;
  }

  void trackDisposer(void Function() disposer) {
    if (_disposed) {
      disposer();
      return;
    }
    _disposers.add(disposer);
  }

  /// Synchronously cancels all tracked timers, subscriptions, and disposers.
  void disposeScope() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    for (final d in _disposers.reversed) {
      try {
        d();
      } catch (_) {}
    }
    _disposers.clear();
  }
}

/// Serializes asynchronous operations per string key (e.g. per extension path).
class KeyedSerialQueue {
  final Map<String, Future<void>> _tails = <String, Future<void>>{};

  Future<T> run<T>(String key, Future<T> Function() action) {
    final prev = _tails[key] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> next;
    next = prev.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _tails[key] = next;
    next.whenComplete(() {
      if (identical(_tails[key], next)) {
        _tails.remove(key);
      }
    });
    return completer.future;
  }
}

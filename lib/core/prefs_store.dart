import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'debug_log.dart';

/// Serializes and retries preference writes.
///
/// Calls made before SharedPreferences initializes wait in FIFO order. A
/// failed channel write is retried without preventing later writes from
/// running.
class PrefsStore {
  PrefsStore(
    Future<SharedPreferences> preferences, {
    int maxAttempts = 3,
    Duration retryDelay = const Duration(milliseconds: 80),
  })  : _maxAttempts = maxAttempts,
        _retryDelay = retryDelay {
    if (maxAttempts < 1) {
      throw ArgumentError.value(maxAttempts, 'maxAttempts', 'must be positive');
    }
    unawaited(
      preferences.then<void>(
        adopt,
        onError: (Object error, StackTrace stack) {
          DebugLog.log(
              'prefs store: initial preferences future failed', error, stack);
        },
      ),
    );
  }

  final int _maxAttempts;
  final Duration _retryDelay;
  final Completer<SharedPreferences> _ready = Completer<SharedPreferences>();
  Future<void> _tail = Future<void>.value();

  /// Supplies a later successful instance if the initial initialization failed.
  void adopt(SharedPreferences preferences) {
    if (!_ready.isCompleted) _ready.complete(preferences);
  }

  /// Waits for every write queued before this call to finish or exhaust retries.
  Future<void> flush() => _tail;

  Future<bool> setBool(String key, bool value) =>
      _enqueue(key, (prefs) => prefs.setBool(key, value));

  Future<bool> setDouble(String key, double value) =>
      _enqueue(key, (prefs) => prefs.setDouble(key, value));

  Future<bool> setInt(String key, int value) =>
      _enqueue(key, (prefs) => prefs.setInt(key, value));

  Future<bool> setString(String key, String value) =>
      _enqueue(key, (prefs) => prefs.setString(key, value));

  Future<bool> setStringList(String key, List<String> value) => _enqueue(
        key,
        (prefs) => prefs.setStringList(key, List<String>.of(value)),
      );

  Future<bool> remove(String key) =>
      _enqueue(key, (prefs) => prefs.remove(key));

  Future<bool> _enqueue(
    String key,
    Future<bool> Function(SharedPreferences) write,
  ) {
    final result = _tail.then<bool>((_) => _writeWithRetry(key, write));
    // Keep the queue alive if any unexpected error escapes a write.
    _tail = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        DebugLog.log('prefs store: write queue recovered', error, stack);
      },
    );
    return result;
  }

  Future<bool> _writeWithRetry(
    String key,
    Future<bool> Function(SharedPreferences) write,
  ) async {
    final prefs = await _ready.future;
    for (var attempt = 1; attempt <= _maxAttempts; attempt++) {
      try {
        if (await write(prefs)) return true;
        DebugLog.log(
            'prefs store: write rejected for $key ($attempt/$_maxAttempts)');
      } catch (error, stack) {
        DebugLog.log(
          'prefs store: write failed for $key ($attempt/$_maxAttempts)',
          error,
          stack,
        );
      }
      if (attempt < _maxAttempts) {
        await Future<void>.delayed(_retryDelay * attempt);
      }
    }
    return false;
  }
}

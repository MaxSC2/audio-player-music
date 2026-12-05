import 'dart:async';

import 'package:audio_player/core/prefs_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _FailsFirstWriteStore extends InMemorySharedPreferencesStore {
  _FailsFirstWriteStore() : super.empty();

  int attempts = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    attempts++;
    if (attempts == 1) throw StateError('temporary platform failure');
    return super.setValue(valueType, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('queues early writes in order until preferences are adopted', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final pending = Completer<SharedPreferences>();
    final store = PrefsStore(pending.future, retryDelay: Duration.zero);

    final first = store.setString('queued_value', 'first');
    final last = store.setString('queued_value', 'last');
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getString('queued_value'), isNull);

    pending.complete(prefs);
    await store.flush();
    expect(await Future.wait([first, last]), [true, true]);
    expect(prefs.getString('queued_value'), 'last');
  });

  test('retries a transient platform write failure', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final platform = _FailsFirstWriteStore();
    SharedPreferencesStorePlatform.instance = platform;
    final store = PrefsStore(
      Future<SharedPreferences>.value(prefs),
      retryDelay: Duration.zero,
    );

    expect(await store.setBool('retry_value', true), isTrue);
    expect(platform.attempts, 2);
    expect(prefs.getBool('retry_value'), isTrue);
  });

  test('keeps queued writes pending after initialization failure', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final initial = Completer<SharedPreferences>();
    final store = PrefsStore(initial.future, retryDelay: Duration.zero);
    final write = store.setInt('late_value', 42);

    initial.completeError(StateError('temporary initialization failure'));
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getInt('late_value'), isNull);

    store.adopt(prefs);
    expect(await write, isTrue);
    expect(prefs.getInt('late_value'), 42);
  });
}

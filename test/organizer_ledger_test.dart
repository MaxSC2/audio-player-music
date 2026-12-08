import 'package:audio_player/core/prefs_store.dart';
import 'package:audio_player/services/organizer_ledger.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('adds, checks and removes stable keys', () {
    final ledger = OrganizerLedger();
    expect(ledger.length, 0);
    expect(ledger.contains('a'), isFalse);
    ledger.add('a');
    ledger.addAll(['b', 'c']);
    expect(ledger.length, 3);
    expect(ledger.contains('b'), isTrue);
    ledger.removeAll(['a', 'c']);
    expect(ledger.toList(), ['b']);
  });

  test('keeps the newest entries under the cap', () {
    final ledger = OrganizerLedger(maxEntries: 3);
    ledger.addAll(['a', 'b', 'c', 'd']);
    expect(ledger.length, 3);
    expect(ledger.contains('a'), isFalse);
    expect(ledger.contains('d'), isTrue);
  });

  test('destination change clears the journal', () {
    final ledger = OrganizerLedger(destination: 'tree://one');
    ledger.addAll(['a', 'b']);
    expect(ledger.bindDestination('tree://one'), isFalse);
    expect(ledger.length, 2);
    expect(ledger.bindDestination('tree://two'), isTrue);
    expect(ledger.length, 0);
    expect(ledger.destination, 'tree://two');
  });

  test('decode restores keys without clearing them', () {
    final ledger = OrganizerLedger.decode(
      ['a', 'b', 42],
      destination: 'tree://one',
    );
    expect(ledger.length, 2);
    expect(ledger.destination, 'tree://one');
    expect(ledger.toList(), ['a', 'b']);
    expect(OrganizerLedger.decode('broken').length, 0);
    expect(OrganizerLedger.decode(null).length, 0);
  });

  test('persists keys and destination through PrefsStore', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final store = PrefsStore(Future.value(prefs));

    final ledger = OrganizerLedger(destination: 'tree://one')
      ..addAll(['a', 'b']);
    await ledger.persist(store);
    await store.flush();

    expect(prefs.getStringList(OrganizerLedger.storageKey), ['a', 'b']);
    expect(prefs.getString(OrganizerLedger.destinationKey), 'tree://one');

    final restored = OrganizerLedger.decode(
      prefs.getStringList(OrganizerLedger.storageKey),
      destination: prefs.getString(OrganizerLedger.destinationKey),
    );
    expect(restored.contains('a'), isTrue);

    restored.bindDestination(null);
    await restored.persist(store);
    await store.flush();
    expect(prefs.containsKey(OrganizerLedger.destinationKey), isFalse);
    expect(prefs.getStringList(OrganizerLedger.storageKey), isEmpty);
  });
}

import '../core/prefs_store.dart';

/// Журнал обработанных файлов для идемпотентности авто-организации.
///
/// Хранит стабильные ключи источников (путь/URI + размер + дата добавления).
/// Журнал привязан к папке назначения: при её смене очищается, иначе новые
/// копии не попали бы в другую папку.
class OrganizerLedger {
  OrganizerLedger({
    Iterable<String>? keys,
    this.maxEntries = 4000,
    String? destination,
  })  : _keys = <String>{...?keys},
        _destination = _normalizeDestination(destination) {
    _trim();
  }

  static const String storageKey = 'organizer_ledger_v1';
  static const String destinationKey = 'organizer_ledger_destination_v1';

  final Set<String> _keys;
  final int maxEntries;
  String? _destination;

  int get length => _keys.length;
  String? get destination => _destination;

  bool contains(String key) => _keys.contains(key);

  bool add(String key) {
    final added = _keys.add(key);
    if (added) _trim();
    return added;
  }

  void addAll(Iterable<String> keys) {
    for (final key in keys) {
      _keys.add(key);
    }
    _trim();
  }

  void removeAll(Iterable<String> keys) {
    for (final key in keys) {
      _keys.remove(key);
    }
  }

  void clear() => _keys.clear();

  /// Связывает журнал с папкой назначения. Возвращает true, если папка
  /// изменилась и журнал был очищен.
  bool bindDestination(String? uri) {
    final next = _normalizeDestination(uri);
    if (_destination == next) return false;
    _destination = next;
    _keys.clear();
    return true;
  }

  static String? _normalizeDestination(String? uri) {
    final trimmed = uri?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  List<String> toList() => _keys.toList(growable: false);

  Future<void> persist(PrefsStore store, {bool includeDestination = true}) async {
    await store.setStringList(storageKey, toList());
    if (includeDestination) {
      if (_destination == null) {
        await store.remove(destinationKey);
      } else {
        await store.setString(destinationKey, _destination!);
      }
    }
  }

  static OrganizerLedger decode(Object? raw, {String? destination}) {
    if (raw is List) {
      return OrganizerLedger(
        keys: raw.whereType<String>(),
        destination: destination,
      );
    }
    return OrganizerLedger(destination: destination);
  }

  void _trim() {
    while (_keys.length > maxEntries) {
      _keys.remove(_keys.first);
    }
  }
}

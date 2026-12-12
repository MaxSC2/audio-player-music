import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/debug_log.dart';
import '../models/acoustic_fingerprint.dart';
import '../models/audio_track.dart';
import '../models/ignore_rule.dart';

/// Кэш акустических отпечатков в app-support каталоге.
///
/// Отпечаток Chromaprint зависит только от содержимого файла, поэтому запись
/// переиспользуется при совпадении размера, даты добавления и доступной
/// даты изменения.
class AcousticFingerprintCache {
  AcousticFingerprintCache._(this._entries, this._file);

  factory AcousticFingerprintCache.inMemory([
    Map<String, AcousticFingerprintEntry>? entries,
  ]) =>
      AcousticFingerprintCache._(
        entries ?? <String, AcousticFingerprintEntry>{},
        null,
      );

  static const int maxEntries = 20000;

  final Map<String, AcousticFingerprintEntry> _entries;
  final File? _file;
  bool _dirty = false;

  static Future<AcousticFingerprintCache> open({Directory? directory}) async {
    File? file;
    try {
      final base = directory ?? await getApplicationSupportDirectory();
      file = File('${base.path}/neonwave_acoustic_cache.json');
    } catch (e, st) {
      DebugLog.log(
          'acoustic cache: каталог недоступен, работаем в памяти', e, st);
      return AcousticFingerprintCache.inMemory();
    }

    final entries = <String, AcousticFingerprintEntry>{};
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        final raw = decoded is Map ? decoded['entries'] : null;
        if (raw is Map) {
          raw.forEach((key, value) {
            final entry = AcousticFingerprintEntry.tryParse(value);
            if (key is String && key.isNotEmpty && entry != null) {
              entries[key] = entry;
            }
          });
        }
      }
    } catch (e, st) {
      DebugLog.log('acoustic cache: повреждённый файл проигнорирован', e, st);
    }
    _pruneStatic(entries);
    return AcousticFingerprintCache._(entries, file);
  }

  int get length => _entries.length;

  static String identityFor(AudioTrack track) {
    final data = track.data?.trim();
    final raw = data != null && data.isNotEmpty ? data : track.uri;
    return IgnoreRule.normalizePath(raw);
  }

  AcousticFingerprintEntry? lookup(AudioTrack track) {
    final identity = identityFor(track);
    if (identity.isEmpty) return null;
    final entry = _entries[identity];
    if (entry == null || !entry.isUsable) return null;
    if (entry.size != (track.size ?? 0)) return null;
    if (entry.dateAdded != (track.dateAdded ?? 0)) return null;
    if (entry.dateModified != track.dateModified) return null;
    return entry;
  }

  void put(AudioTrack track, AcousticFingerprintEntry entry) {
    final identity = identityFor(track);
    if (identity.isEmpty || !entry.isUsable) return;
    _entries[identity] = entry;
    _prune();
    _dirty = true;
  }

  void remove(AudioTrack track) {
    if (_entries.remove(identityFor(track)) != null) _dirty = true;
  }

  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    _dirty = true;
  }

  Future<void> save({bool force = false}) async {
    final file = _file;
    if (file == null || (!_dirty && !force)) return;
    _prune();
    try {
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode(<String, dynamic>{
          'version': 1,
          'savedAt': DateTime.now().millisecondsSinceEpoch,
          'entries': _entries.map(
            (key, value) => MapEntry(key, value.toJson()),
          ),
        }),
        flush: true,
      );
      await temp.rename(file.path);
      _dirty = false;
    } catch (e, st) {
      DebugLog.log('acoustic cache: сохранение не удалось', e, st);
    }
  }

  void _prune() => _pruneStatic(_entries);

  static void _pruneStatic(Map<String, AcousticFingerprintEntry> entries) {
    if (entries.length <= maxEntries) return;
    final keys = entries.keys.toList(growable: false)
      ..sort((a, b) {
        final left = entries[a]?.savedAt ?? 0;
        final right = entries[b]?.savedAt ?? 0;
        return left.compareTo(right);
      });
    final removeCount = entries.length - maxEntries;
    for (var index = 0; index < removeCount; index++) {
      entries.remove(keys[index]);
    }
  }
}

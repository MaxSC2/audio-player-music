import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/debug_log.dart';
import '../models/audio_track.dart';
import '../models/ignore_rule.dart';

/// Одна запись кэша SHA-256.
class MediaHashEntry {
  const MediaHashEntry({
    required this.size,
    required this.dateAdded,
    this.dateModified,
    this.fileModifiedUs,
    required this.sha256,
    required this.savedAt,
  });

  final int size;
  final int dateAdded;
  final int? dateModified;
  final int? fileModifiedUs;
  final String sha256;
  final int savedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'size': size,
        'dateAdded': dateAdded,
        'dateModified': dateModified,
        'fileModifiedUs': fileModifiedUs,
        'sha256': sha256,
        'savedAt': savedAt,
      };

  static MediaHashEntry? tryParse(Object? source) {
    if (source is! Map) return null;
    final sha = source['sha256']?.toString();
    if (sha == null || sha.length != 64) return null;
    return MediaHashEntry(
      size: (source['size'] as num?)?.toInt() ?? 0,
      dateAdded: (source['dateAdded'] as num?)?.toInt() ?? 0,
      dateModified: (source['dateModified'] as num?)?.toInt(),
      fileModifiedUs: (source['fileModifiedUs'] as num?)?.toInt(),
      sha256: sha,
      savedAt: (source['savedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Кэш хешей в app-support каталоге.
///
/// Ключ — путь (или content URI), значение действительно только для той же
/// размера, даты добавления и доступной даты изменения.
class MediaHashCache {
  MediaHashCache._(this._entries, this._file);

  factory MediaHashCache.inMemory([Map<String, MediaHashEntry>? entries]) =>
      MediaHashCache._(entries ?? <String, MediaHashEntry>{}, null);

  final Map<String, MediaHashEntry> _entries;
  final File? _file;
  bool _dirty = false;

  static Future<MediaHashCache> open({Directory? directory}) async {
    File? file;
    try {
      final base = directory ?? await getApplicationSupportDirectory();
      file = File('${base.path}/neonwave_hash_cache.json');
    } catch (e, st) {
      DebugLog.log('hash cache: каталог недоступен, работаем в памяти', e, st);
      return MediaHashCache.inMemory();
    }
    final entries = <String, MediaHashEntry>{};
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        final raw = decoded is Map ? decoded['entries'] : null;
        if (raw is Map) {
          raw.forEach((key, value) {
            final entry = MediaHashEntry.tryParse(value);
            if (key is String && entry != null) entries[key] = entry;
          });
        }
      }
    } catch (e, st) {
      DebugLog.log('hash cache: повреждённый файл проигнорирован', e, st);
    }
    return MediaHashCache._(entries, file);
  }

  int get length => _entries.length;

  static String identityFor(AudioTrack track) {
    final data = track.data?.trim();
    final raw = data != null && data.isNotEmpty ? data : track.uri;
    return IgnoreRule.normalizePath(raw);
  }

  static int? _diskModifiedUs(AudioTrack track) {
    final path = track.data?.trim();
    if (path == null || path.isEmpty) return null;
    try {
      final stat = FileStat.statSync(path);
      if (stat.type == FileSystemEntityType.notFound) return null;
      return stat.modified.microsecondsSinceEpoch;
    } catch (_) {
      return null;
    }
  }

  String? lookup(AudioTrack track) {
    final identity = identityFor(track);
    if (identity.isEmpty) return null;
    final entry = _entries[identity];
    if (entry == null) return null;
    if (entry.size != (track.size ?? 0)) return null;
    if (entry.dateAdded != (track.dateAdded ?? 0)) return null;
    if (entry.dateModified != track.dateModified) return null;
    final currentDiskUs = _diskModifiedUs(track);
    if (currentDiskUs != null &&
        entry.fileModifiedUs != null &&
        entry.fileModifiedUs != currentDiskUs) {
      return null;
    }
    return entry.sha256;
  }

  void put(AudioTrack track, String sha256) {
    final identity = identityFor(track);
    if (identity.isEmpty || sha256.length != 64) return;
    _entries[identity] = MediaHashEntry(
      size: track.size ?? 0,
      dateAdded: track.dateAdded ?? 0,
      dateModified: track.dateModified,
      fileModifiedUs: _diskModifiedUs(track),
      sha256: sha256,
      savedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _dirty = true;
  }

  void remove(AudioTrack track) {
    if (_entries.remove(identityFor(track)) != null) _dirty = true;
  }

  Future<void> save({bool force = false}) async {
    final file = _file;
    if (file == null || (!_dirty && !force)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cutoff = now - const Duration(days: 120).inMilliseconds;
    _entries.removeWhere((_, entry) => entry.savedAt > 0 && entry.savedAt < cutoff);
    try {
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode(<String, dynamic>{
          'version': 1,
          'savedAt': now,
          'entries': _entries.map(
            (key, value) => MapEntry(key, value.toJson()),
          ),
        }),
        flush: true,
      );
      await temp.rename(file.path);
      _dirty = false;
    } catch (e, st) {
      DebugLog.log('hash cache: сохранение не удалось', e, st);
    }
  }
}

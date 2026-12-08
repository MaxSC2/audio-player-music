import 'dart:convert';

import 'audio_track.dart';

/// Что именно скрывается правилом: отдельный файл или папка целиком.
enum IgnoreRuleType { folder, file }

/// Правило игнор-листа медиатеки.
///
/// Правило никогда не удаляет файл с диска. Оно только исключает трек из
/// библиотеки, поиска, очередей, дублей и будущих операций организатора.
class IgnoreRule {
  const IgnoreRule({
    required this.id,
    required this.type,
    required this.path,
    required this.label,
    this.enabled = true,
    this.createdAt = 0,
    this.note,
    this.fallbackKey,
  });

  final String id;
  final IgnoreRuleType type;

  /// Нормализованный абсолютный путь (нижний регистр, `/`, без хвостового `/`).
  final String path;
  final String label;
  final bool enabled;
  final int createdAt;
  final String? note;

  /// Запасной ключ для файла, если MediaStore переиспользует путь/ID.
  final String? fallbackKey;

  static String normalizePath(String raw) {
    var value = raw.trim();
    if (value.startsWith('file://')) value = value.substring(7);
    value = value.replaceAll('\\', '/');
    while (value.contains('//')) {
      value = value.replaceAll('//', '/');
    }
    while (value.length > 1 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value.toLowerCase();
  }

  static String fallbackKeyForTrack(AudioTrack track) {
    final title = track.title.trim().toLowerCase().replaceAll(
          RegExp(r'\s+'),
          ' ',
        );
    final artist = track.artist.trim().toLowerCase().replaceAll(
          RegExp(r'\s+'),
          ' ',
        );
    return '$title\u0000$artist\u0000${track.duration}\u0000${track.size ?? 0}';
  }

  static String makeId(IgnoreRuleType type, String normalizedPath) =>
      '${type.name}:$normalizedPath';

  bool matches(AudioTrack track) {
    if (!enabled) return false;
    final rawPath = track.data?.trim();
    final normalizedTrackPath = normalizePath(
      rawPath != null && rawPath.isNotEmpty ? rawPath : track.uri,
    );
    if (normalizedTrackPath.isNotEmpty &&
        _matchesNormalizedPath(normalizedTrackPath)) {
      return true;
    }
    if (type == IgnoreRuleType.file &&
        fallbackKey != null &&
        fallbackKey!.isNotEmpty) {
      return fallbackKey == fallbackKeyForTrack(track);
    }
    return false;
  }

  bool matchesPath(String rawPath) {
    if (!enabled) return false;
    final normalized = normalizePath(rawPath);
    return normalized.isNotEmpty && _matchesNormalizedPath(normalized);
  }

  bool _matchesNormalizedPath(String normalizedTrackPath) {
    if (path.isEmpty) return false;
    if (type == IgnoreRuleType.file) return normalizedTrackPath == path;
    return normalizedTrackPath == path ||
        normalizedTrackPath.startsWith('$path/');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'type': type.name,
        'path': path,
        'label': label,
        'enabled': enabled,
        'createdAt': createdAt,
        if (note != null && note!.isNotEmpty) 'note': note,
        if (fallbackKey != null && fallbackKey!.isNotEmpty)
          'fallbackKey': fallbackKey,
      };

  static IgnoreRule? tryParse(Object? source) {
    if (source is! Map) return null;
    final rawType = source['type']?.toString();
    IgnoreRuleType? type;
    for (final candidate in IgnoreRuleType.values) {
      if (candidate.name == rawType) {
        type = candidate;
        break;
      }
    }
    final path = normalizePath(source['path']?.toString() ?? '');
    if (type == null || path.isEmpty) return null;
    final label = source['label']?.toString().trim();
    final createdAt = (source['createdAt'] as num?)?.toInt() ?? 0;
    final fallback = source['fallbackKey']?.toString();
    return IgnoreRule(
      id: source['id']?.toString() ?? makeId(type, path),
      type: type,
      path: path,
      label: label == null || label.isEmpty ? _basename(path) : label,
      enabled: source['enabled'] != false,
      createdAt: createdAt,
      note: source['note']?.toString(),
      fallbackKey: fallback == null || fallback.isEmpty ? null : fallback,
    );
  }

  static List<IgnoreRule> decodeList(Object? source) {
    final rawList = source is String
        ? _decodeString(source)
        : (source is List ? source : const <Object?>[]);
    final rules = <IgnoreRule>[];
    final seen = <String>{};
    for (final item in rawList) {
      final rule = tryParse(item);
      if (rule == null || !seen.add(rule.id)) continue;
      rules.add(rule);
    }
    rules.sort((a, b) {
      final byType = a.type.index.compareTo(b.type.index);
      if (byType != 0) return byType;
      return a.label.toLowerCase().compareTo(b.label.toLowerCase());
    });
    return rules;
  }

  static List<Object?> _decodeString(String source) {
    if (source.trim().isEmpty) return const <Object?>[];
    try {
      final decoded = jsonDecode(source);
      return decoded is List ? decoded : const <Object?>[];
    } catch (_) {
      // Повреждённый JSON не должен ронять загрузку настроек.
      return const <Object?>[];
    }
  }

  static String _basename(String path) {
    final index = path.lastIndexOf('/');
    return index >= 0 && index + 1 < path.length
        ? path.substring(index + 1)
        : path;
  }
}

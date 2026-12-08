import 'dart:convert';

/// Запись журнала карантина: где лежит копия и откуда она взялась.
///
/// Журнал хранится в приложении (`PrefsStore`) и не является файлом в папке
/// карантина. Он нужен, чтобы вернуть копии без ручного поиска по SAF-папке.
class QuarantineEntry {
  const QuarantineEntry({
    required this.id,
    required this.originalPath,
    required this.originalUri,
    required this.fileName,
    required this.quarantineUri,
    required this.size,
    required this.movedAt,
    required this.folderName,
    this.sha256 = '',
  });

  static const String storageKey = 'quarantine_manifest_v1';
  static const int maxEntries = 2000;

  /// Стабильный ключ — URI копии в папке карантина.
  final String id;
  final String originalPath;
  final String originalUri;
  final String fileName;
  final String quarantineUri;
  final int size;
  final int movedAt;
  final String folderName;
  final String sha256;

  String get displayName {
    if (fileName.trim().isNotEmpty) return fileName.trim();
    final quarantine = quarantineUri.trim();
    final index = quarantine.lastIndexOf('/');
    if (index >= 0 && index + 1 < quarantine.length) {
      return quarantine.substring(index + 1);
    }
    return originalName;
  }

  String get originalName {
    final source = originalPath.trim().isNotEmpty
        ? originalPath.trim()
        : originalUri.trim();
    final index = source.lastIndexOf('/');
    return index >= 0 && index + 1 < source.length
        ? source.substring(index + 1)
        : source;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'originalPath': originalPath,
        'originalUri': originalUri,
        'fileName': fileName,
        'quarantineUri': quarantineUri,
        'size': size,
        'movedAt': movedAt,
        'folderName': folderName,
        'sha256': sha256,
      };

  static QuarantineEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final quarantineUri = raw['quarantineUri']?.toString().trim() ?? '';
    if (quarantineUri.isEmpty) return null;
    final id = raw['id']?.toString().trim();
    final fileName = raw['fileName']?.toString().trim() ?? '';
    return QuarantineEntry(
      id: id == null || id.isEmpty ? quarantineUri : id,
      originalPath: raw['originalPath']?.toString() ?? '',
      originalUri: raw['originalUri']?.toString() ?? '',
      fileName: fileName,
      quarantineUri: quarantineUri,
      size: (raw['size'] as num?)?.toInt() ?? 0,
      movedAt: (raw['movedAt'] as num?)?.toInt() ?? 0,
      folderName: raw['folderName']?.toString() ?? '',
      sha256: raw['sha256']?.toString() ?? '',
    );
  }

  /// Разбирает запись `manifest.json`, где URI копии лежит в поле `uri`.
  static QuarantineEntry? fromManifestJson(
    Object? raw, {
    String folderName = '',
  }) {
    if (raw is! Map) return null;
    final uri = (raw['uri'] ?? raw['quarantineUri'])?.toString().trim() ?? '';
    if (uri.isEmpty) return null;
    return QuarantineEntry(
      id: uri,
      originalPath: raw['originalPath']?.toString() ?? '',
      originalUri: raw['originalUri']?.toString() ?? '',
      fileName: raw['fileName']?.toString().trim() ?? '',
      quarantineUri: uri,
      size: (raw['size'] as num?)?.toInt() ?? 0,
      movedAt: (raw['movedAt'] as num?)?.toInt() ?? 0,
      folderName: folderName,
      sha256: raw['sha256']?.toString() ?? '',
    );
  }

  static List<QuarantineEntry> decodeList(Object? source) {
    final rawList = source is String
        ? _decodeString(source)
        : (source is List ? source : const <Object?>[]);
    final entries = <QuarantineEntry>[];
    final seen = <String>{};
    for (final item in rawList) {
      final entry = fromJson(item);
      if (entry == null || !seen.add(entry.id)) continue;
      entries.add(entry);
      if (entries.length >= maxEntries) break;
    }
    entries.sort((a, b) => b.movedAt.compareTo(a.movedAt));
    return entries;
  }

  static List<Object?> _decodeString(String source) {
    if (source.trim().isEmpty) return const <Object?>[];
    try {
      final decoded = jsonDecode(source);
      return decoded is List ? decoded : const <Object?>[];
    } catch (_) {
      // Повреждённый журнал не должен ронять настройки.
      return const <Object?>[];
    }
  }
}

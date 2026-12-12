import 'dart:async';

import 'package:flutter/services.dart';

/// Папка назначения, выбранная системным SAF-пикером.
class OrganizerFolder {
  const OrganizerFolder({
    required this.uri,
    required this.name,
    this.path = '',
  });

  final String uri;
  final String name;
  final String path;

  String get display => path.isNotEmpty ? path : name;
}

class OrganizerProgress {
  const OrganizerProgress({
    required this.done,
    required this.total,
    required this.bytesDone,
    required this.bytesTotal,
    this.current = '',
  });

  final int done;
  final int total;
  final int bytesDone;
  final int bytesTotal;
  final String current;

  double get fraction {
    if (bytesTotal > 0) return (bytesDone / bytesTotal).clamp(0, 1);
    if (total > 0) return (done / total).clamp(0, 1);
    return 0;
  }
}

class OrganizerCopyItem {
  const OrganizerCopyItem({
    required this.id,
    required this.name,
    required this.uri,
    required this.bytes,
    this.sha256 = '',
  });

  final int id;
  final String name;
  final String uri;
  final int bytes;

  /// SHA-256 содержимого копии, если нативная часть смогла его посчитать.
  /// Нужен для переносимого `manifest.json` карантина.
  final String sha256;
}

class OrganizerFailure {
  const OrganizerFailure({
    required this.id,
    required this.name,
    required this.error,
  });

  final int id;
  final String name;
  final String error;
}

class OrganizerCopyReport {
  const OrganizerCopyReport({
    required this.ok,
    this.error,
    this.cancelled = false,
    this.copied = const <OrganizerCopyItem>[],
    this.skipped = const <OrganizerCopyItem>[],
    this.failed = const <OrganizerFailure>[],
    this.total = 0,
  });

  final bool ok;
  final String? error;
  final bool cancelled;

  /// Файлы, реально скопированные в этой операции.
  final List<OrganizerCopyItem> copied;

  /// Файлы, которые уже были в папке с тем же именем и содержимым
  /// (совпадение подтверждено SHA-256). Повторный скан не создаёт копии
  /// заново.
  final List<OrganizerCopyItem> skipped;

  final List<OrganizerFailure> failed;
  final int total;

  int get handled => copied.length + skipped.length;

  bool get permissionDenied => error == 'permission';
  bool get busy => error == 'busy';
}

/// Мост к нативным SAF-операциям: выбор папки и копирование файлов.
///
/// Копирование всегда проверяет размер и SHA-256. Удаление источников при
/// переносе выполняет существующий `PlayerProvider.deleteTracks` — Android
/// показывает системное подтверждение, и отмена не теряет файлы.
class MediaOrganizerService {
  MediaOrganizerService._();

  static final MediaOrganizerService instance = MediaOrganizerService._();

  static const MethodChannel _channel = MethodChannel('neonwave/media_tools');
  final StreamController<OrganizerProgress> _progress =
      StreamController<OrganizerProgress>.broadcast();
  bool _handlerInstalled = false;

  Stream<OrganizerProgress> get progress => _progress.stream;

  /// Уровень API Android. 0 — платформа недоступна или запрос не удался.
  Future<int> androidApiLevel() async {
    try {
      return await _channel.invokeMethod<int>('apiLevel') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  void ensureHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'organizerProgress') return null;
      final args = call.arguments;
      if (args is! Map) return null;
      _progress.add(
        OrganizerProgress(
          done: (args['done'] as num?)?.toInt() ?? 0,
          total: (args['total'] as num?)?.toInt() ?? 0,
          bytesDone: (args['bytesDone'] as num?)?.toInt() ?? 0,
          bytesTotal: (args['bytesTotal'] as num?)?.toInt() ?? 0,
          current: args['current']?.toString() ?? '',
        ),
      );
      return null;
    });
  }

  Future<OrganizerFolder?> pickFolder() async {
    ensureHandler();
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'pickFolder',
      );
      final uri = result?['uri']?.toString();
      if (uri == null || uri.isEmpty) return null;
      return OrganizerFolder(
        uri: uri,
        name: result?['name']?.toString() ?? '',
        path: result?['path']?.toString() ?? '',
      );
    } catch (_) {
      return null;
    }
  }

  Future<OrganizerCopyReport> copyTracks({
    required String treeUri,
    required List<Map<String, Object?>> files,
  }) async {
    ensureHandler();
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'copyTracks',
        <String, Object?>{'treeUri': treeUri, 'files': files},
      );
      if (result == null) {
        return const OrganizerCopyReport(ok: false, error: 'empty_result');
      }
      return _parseReport(result);
    } on PlatformException catch (e) {
      return OrganizerCopyReport(ok: false, error: e.code);
    } catch (e) {
      return OrganizerCopyReport(ok: false, error: e.toString());
    }
  }

  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancelOrganizer');
    } catch (_) {}
  }

  Future<Set<int>> verifyCopies(List<Map<String, Object?>> files) async {
    try {
      final ids = await _channel.invokeListMethod<int>(
        'verifyOrganizerCopies',
        <String, Object?>{'files': files},
      );
      return ids?.toSet() ?? <int>{};
    } catch (_) {
      return <int>{};
    }
  }

  /// Дописывает записи в `manifest.json` папки карантина.
  ///
  /// Манифест не заменяет журнал приложения: он нужен, чтобы originals
  /// можно было сопоставить с копиями даже без доступа к `PrefsStore`.
  /// Ошибка записи не должна отменять уже выполненное копирование.
  Future<bool> writeQuarantineManifest({
    required String treeUri,
    required List<Map<String, Object?>> entries,
  }) async {
    ensureHandler();
    if (treeUri.isEmpty || entries.isEmpty) return false;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'writeQuarantineManifest',
        <String, Object?>{'treeUri': treeUri, 'entries': entries},
      );
      return result?['ok'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Читает `manifest.json` из выбранной папки карантина.
  Future<List<Map<String, Object?>>> readQuarantineManifest({
    required String treeUri,
  }) async {
    ensureHandler();
    if (treeUri.isEmpty) return const <Map<String, Object?>>[];
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'readQuarantineManifest',
        <String, Object?>{'treeUri': treeUri},
      );
      if (result?['ok'] != true) return const <Map<String, Object?>>[];
      final raw = result?['entries'];
      if (raw is! List) return const <Map<String, Object?>>[];
      return <Map<String, Object?>>[
        for (final item in raw)
          if (item is Map)
            <String, Object?>{
              for (final key in item.keys)
                key.toString(): item[key],
            },
      ];
    } catch (_) {
      return const <Map<String, Object?>>[];
    }
  }

  static OrganizerCopyReport _parseReport(Map<dynamic, dynamic> raw) {
    final copied = <OrganizerCopyItem>[];
    final rawCopied = raw['copied'];
    if (rawCopied is List) {
      for (final item in rawCopied) {
        if (item is! Map) continue;
        final id = (item['id'] as num?)?.toInt();
        if (id == null) continue;
        copied.add(
          OrganizerCopyItem(
            id: id,
            name: item['name']?.toString() ?? '',
            uri: item['uri']?.toString() ?? '',
            bytes: (item['bytes'] as num?)?.toInt() ?? 0,
            sha256: item['sha256']?.toString() ?? '',
          ),
        );
      }
    }

    final failed = <OrganizerFailure>[];
    final rawFailed = raw['failed'];
    if (rawFailed is List) {
      for (final item in rawFailed) {
        if (item is! Map) continue;
        failed.add(
          OrganizerFailure(
            id: (item['id'] as num?)?.toInt() ?? -1,
            name: item['name']?.toString() ?? '',
            error: item['error']?.toString() ?? 'ошибка',
          ),
        );
      }
    }

    final skipped = <OrganizerCopyItem>[];
    final rawSkipped = raw['skipped'];
    if (rawSkipped is List) {
      for (final item in rawSkipped) {
        if (item is! Map) continue;
        final id = (item['id'] as num?)?.toInt();
        if (id == null) continue;
        skipped.add(
          OrganizerCopyItem(
            id: id,
            name: item['name']?.toString() ?? '',
            uri: item['uri']?.toString() ?? '',
            bytes: (item['bytes'] as num?)?.toInt() ?? 0,
            sha256: item['sha256']?.toString() ?? '',
          ),
        );
      }
    }

    return OrganizerCopyReport(
      ok: raw['ok'] == true,
      error: raw['error']?.toString(),
      cancelled: raw['cancelled'] == true,
      copied: copied,
      skipped: skipped,
      failed: failed,
      total: (raw['total'] as num?)?.toInt() ??
          copied.length + skipped.length + failed.length,
    );
  }
}

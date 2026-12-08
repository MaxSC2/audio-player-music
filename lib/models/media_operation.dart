import 'dart:convert';

/// Тип действия медиатеки, которое попадает в единую историю операций.
enum MediaOperationKind {
  delete('Удаление файлов'),
  quarantine('Перенос в карантин'),
  copy('Копирование в папку'),
  move('Перенос в папку'),
  autoCopy('Авто-копирование'),
  autoMove('Авто-перенос'),
  restore('Возврат из карантина'),
  importManifest('Импорт журнала карантина'),
  forgetManifest('Очистка журнала карантина');

  const MediaOperationKind(this.label);

  final String label;

  static MediaOperationKind? parse(Object? value) {
    for (final kind in values) {
      if (kind.name == value) return kind;
    }
    return null;
  }
}

/// Одна запись истории операций медиатеки.
///
/// История нужна, чтобы после копирования, переноса, удаления или работы с
/// карантином оставался понятный след: сколько файлов обработано, сколько
/// удалено, куда и когда. Записи не заменяют журналы идемпотентности и
/// карантина — это отдельный аудит действий пользователя и авто-режима.
class MediaOperation {
  const MediaOperation({
    required this.id,
    required this.kind,
    required this.at,
    this.automatic = false,
    this.requested = 0,
    this.copied = 0,
    this.skipped = 0,
    this.failed = 0,
    this.deleted = 0,
    this.pending = 0,
    this.bytes = 0,
    this.destination,
    this.error,
    this.cancelled = false,
  });

  /// Создаёт запись с текущим временем и уникальным ID.
  factory MediaOperation.now({
    required MediaOperationKind kind,
    bool automatic = false,
    int requested = 0,
    int copied = 0,
    int skipped = 0,
    int failed = 0,
    int deleted = 0,
    int pending = 0,
    int bytes = 0,
    String? destination,
    String? error,
    bool cancelled = false,
  }) {
    final now = DateTime.now();
    return MediaOperation(
      id: '${now.microsecondsSinceEpoch}-${kind.name}',
      kind: kind,
      at: now.millisecondsSinceEpoch,
      automatic: automatic,
      requested: requested,
      copied: copied,
      skipped: skipped,
      failed: failed,
      deleted: deleted,
      pending: pending,
      bytes: bytes,
      destination: destination,
      error: error,
      cancelled: cancelled,
    );
  }

  static const String storageKey = 'media_operations_v1';
  static const int maxEntries = 300;

  final String id;
  final MediaOperationKind kind;

  /// Время завершения операции, миллисекунды Unix.
  final int at;

  /// true — операцию запустил авто-режим, false — пользователь.
  final bool automatic;

  final int requested;
  final int copied;
  final int skipped;
  final int failed;
  final int deleted;
  final int pending;

  /// Суммарный размер выбранных файлов в байтах.
  final int bytes;

  /// Отображаемое имя папки назначения или карантина.
  final String? destination;

  final String? error;
  final bool cancelled;

  String get title => kind.label;

  /// Короткая расшифровка результата для списка истории.
  String describe() {
    switch (kind) {
      case MediaOperationKind.delete:
        return 'Удалено: $deleted из $requested';
      case MediaOperationKind.quarantine:
        return 'В карантин: $copied'
            '${skipped > 0 ? ' · уже было: $skipped' : ''}'
            ' · источники удалены: $deleted'
            '${pending > 0 ? ' · без подтверждения: $pending' : ''}'
            '${failed > 0 ? ' · ошибок: $failed' : ''}';
      case MediaOperationKind.copy:
      case MediaOperationKind.autoCopy:
        return 'Скопировано: $copied из $requested'
            '${skipped > 0 ? ' · уже было: $skipped' : ''}'
            '${failed > 0 ? ' · ошибок: $failed' : ''}';
      case MediaOperationKind.move:
      case MediaOperationKind.autoMove:
        return 'Скопировано: $copied'
            '${skipped > 0 ? ' · уже было: $skipped' : ''}'
            ' · источники удалены: $deleted'
            '${pending > 0 ? ' · ждут подтверждения: $pending' : ''}'
            '${failed > 0 ? ' · ошибок: $failed' : ''}';
      case MediaOperationKind.restore:
        return 'Возвращено: $copied из $requested'
            '${skipped > 0 ? ' · уже было: $skipped' : ''}'
            '${failed > 0 ? ' · ошибок: $failed' : ''}';
      case MediaOperationKind.importManifest:
        return 'Импортировано записей: $copied';
      case MediaOperationKind.forgetManifest:
        return 'Забыто записей: $deleted';
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'kind': kind.name,
        'at': at,
        'automatic': automatic,
        'requested': requested,
        'copied': copied,
        'skipped': skipped,
        'failed': failed,
        'deleted': deleted,
        'pending': pending,
        'bytes': bytes,
        if (destination != null && destination!.trim().isNotEmpty)
          'destination': destination,
        if (error != null && error!.trim().isNotEmpty) 'error': error,
        'cancelled': cancelled,
      };

  static MediaOperation? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = MediaOperationKind.parse(raw['kind']);
    if (kind == null) return null;
    final at = (raw['at'] as num?)?.toInt() ?? 0;
    final id = raw['id']?.toString().trim();
    final destination = raw['destination']?.toString().trim();
    final error = raw['error']?.toString().trim();
    return MediaOperation(
      id: id == null || id.isEmpty ? '$at-${kind.name}' : id,
      kind: kind,
      at: at,
      automatic: raw['automatic'] == true,
      requested: _count(raw['requested']),
      copied: _count(raw['copied']),
      skipped: _count(raw['skipped']),
      failed: _count(raw['failed']),
      deleted: _count(raw['deleted']),
      pending: _count(raw['pending']),
      bytes: _count(raw['bytes']),
      destination:
          destination == null || destination.isEmpty ? null : destination,
      error: error == null || error.isEmpty ? null : error,
      cancelled: raw['cancelled'] == true,
    );
  }

  static int _count(Object? value) {
    final count = (value as num?)?.toInt() ?? 0;
    return count < 0 ? 0 : count;
  }

  static String encodeList(Iterable<MediaOperation> operations) {
    return jsonEncode(
      operations.map((operation) => operation.toJson()).toList(growable: false),
    );
  }

  /// Восстанавливает историю, отбрасывая повреждённые и неизвестные записи.
  static List<MediaOperation> decodeList(Object? source) {
    final rawList = source is String
        ? _decodeString(source)
        : (source is List ? source : const <Object?>[]);
    final entries = <MediaOperation>[];
    final seen = <String>{};
    for (final item in rawList) {
      final entry = fromJson(item);
      if (entry == null || !seen.add(entry.id)) continue;
      entries.add(entry);
      if (entries.length >= maxEntries) break;
    }
    entries.sort((a, b) => b.at.compareTo(a.at));
    return entries;
  }

  static List<Object?> _decodeString(String source) {
    if (source.trim().isEmpty) return const <Object?>[];
    try {
      final decoded = jsonDecode(source);
      return decoded is List ? decoded : const <Object?>[];
    } catch (_) {
      // Повреждённая история не должна ронять настройки.
      return const <Object?>[];
    }
  }
}

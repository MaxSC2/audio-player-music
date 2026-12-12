import 'audio_track.dart';

/// Режим автоматической организации медиатеки.
///
/// - [copy] — новые треки автоматически копируются в выбранную папку.
/// - [move] — треки копируются и проверяются, после чего Android одним
///   системным диалогом подтверждает удаление источников. Молчаливого
///   удаления чужих файлов на современном Android не существует.
enum AutoOrganizerMode { off, copy, move }

extension AutoOrganizerModeInfo on AutoOrganizerMode {
  String get label {
    switch (this) {
      case AutoOrganizerMode.off:
        return 'Выкл';
      case AutoOrganizerMode.copy:
        return 'Копировать';
      case AutoOrganizerMode.move:
        return 'Перенести';
    }
  }

  String get storageValue {
    switch (this) {
      case AutoOrganizerMode.off:
        return 'off';
      case AutoOrganizerMode.copy:
        return 'copy';
      case AutoOrganizerMode.move:
        return 'move';
    }
  }

  static AutoOrganizerMode parse(Object? value) {
    switch (value) {
      case 'copy':
        return AutoOrganizerMode.copy;
      case 'move':
        return AutoOrganizerMode.move;
      default:
        return AutoOrganizerMode.off;
    }
  }
}

/// Настройки авто-организации. Чистая модель без платформенных зависимостей:
/// фильтрацию можно тестировать без Flutter-плагинов.
class AutoOrganizerSettings {
  const AutoOrganizerSettings({
    this.mode = AutoOrganizerMode.off,
    this.onlyNew = true,
    this.runOnRefresh = true,
    this.minDurationMs = 0,
    this.extensions = const <String>{},
    this.previewAcknowledged = false,
    this.lastRunAt,
    this.lastResult,
    this.lastCopied = 0,
    this.lastSkipped = 0,
    this.lastFailed = 0,
  });

  /// Поддерживаемые расширения для быстрых фильтров в интерфейсе.
  static const List<String> knownExtensions = <String>[
    'mp3',
    'flac',
    'm4a',
    'aac',
    'ogg',
    'opus',
    'wav',
    'wma',
  ];

  final AutoOrganizerMode mode;

  /// Не отправлять повторно файлы, уже обработанные журналом.
  final bool onlyNew;

  /// Запускать после обновления медиатеки и при старте приложения.
  final bool runOnRefresh;

  /// Минимальная длительность трека в миллисекундах. 0 — без ограничения.
  final int minDurationMs;

  /// Пустое множество — все расширения.
  final Set<String> extensions;

  /// Пользователь видел объяснение последствий и подтвердил включение.
  final bool previewAcknowledged;

  final int? lastRunAt;
  final String? lastResult;
  final int lastCopied;
  final int lastSkipped;
  final int lastFailed;

  bool get enabled =>
      mode != AutoOrganizerMode.off && previewAcknowledged;

  AutoOrganizerSettings copyWith({
    AutoOrganizerMode? mode,
    bool? onlyNew,
    bool? runOnRefresh,
    int? minDurationMs,
    Set<String>? extensions,
    bool? previewAcknowledged,
    int? lastRunAt,
    String? lastResult,
    int? lastCopied,
    int? lastSkipped,
    int? lastFailed,
    bool clearLastRun = false,
  }) {
    return AutoOrganizerSettings(
      mode: mode ?? this.mode,
      onlyNew: onlyNew ?? this.onlyNew,
      runOnRefresh: runOnRefresh ?? this.runOnRefresh,
      minDurationMs: minDurationMs ?? this.minDurationMs,
      extensions: extensions ?? this.extensions,
      previewAcknowledged:
          previewAcknowledged ?? this.previewAcknowledged,
      lastRunAt: clearLastRun ? null : (lastRunAt ?? this.lastRunAt),
      lastResult: clearLastRun ? null : (lastResult ?? this.lastResult),
      lastCopied: clearLastRun ? 0 : (lastCopied ?? this.lastCopied),
      lastSkipped: clearLastRun ? 0 : (lastSkipped ?? this.lastSkipped),
      lastFailed: clearLastRun ? 0 : (lastFailed ?? this.lastFailed),
    );
  }

  /// Подходит ли трек под фильтры (без учёта журнала и игнор-листа:
  /// игнор-лист уже отфильтрован в библиотеке плеера).
  bool allows(AudioTrack track) {
    if (track.duration < minDurationMs) return false;
    if (extensions.isEmpty) return true;
    final extension = extensionOf(track);
    return extension != null && extensions.contains(extension);
  }

  /// Стабильный ключ источника для журнала идемпотентности.
  static String trackKey(AudioTrack track) {
    final raw = track.data?.trim();
    final path = raw != null && raw.isNotEmpty ? raw : track.uri;
    final normalized = path.replaceAll('\\', '/').toLowerCase();
    return '$normalized|${track.size ?? 0}|${track.dateAdded ?? 0}';
  }

  static String? extensionOf(AudioTrack track) {
    final candidates = <String>[
      if (track.data != null) track.data!,
      track.uri,
      track.title,
    ];
    for (final candidate in candidates) {
      final dot = candidate.lastIndexOf('.');
      if (dot < 0 || dot + 1 >= candidate.length) continue;
      final extension = candidate.substring(dot + 1).toLowerCase();
      if (RegExp(r'^[a-z0-9]{1,5}$').hasMatch(extension)) return extension;
    }
    return null;
  }

  /// Имя файла для папки назначения. Опирается на исходный путь, затем на URI,
  /// затем на название. Без аудио-расширения добавляет `.mp3`, иначе Android
  /// может не распознать копию как аудио.
  static String fileNameFor(AudioTrack track) {
    final path = track.data?.trim();
    if (path != null && path.isNotEmpty) {
      final name = sanitizeName(_basename(path)).trim();
      if (name.isNotEmpty) return _withAudioExtension(name);
    }
    final uriName = sanitizeName(_basename(track.uri)).trim();
    if (uriName.isNotEmpty && _hasAudioExtension(uriName)) return uriName;
    final title = sanitizeName(track.title).trim();
    if (title.isEmpty) return 'track.mp3';
    return _withAudioExtension(title);
  }

  static bool _hasAudioExtension(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot + 1 >= name.length) return false;
    return knownExtensions.contains(name.substring(dot + 1).toLowerCase());
  }

  static String _withAudioExtension(String name) =>
      _hasAudioExtension(name) ? name : '$name.mp3';

  static String sanitizeName(String raw) {
    return raw.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  }

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    return index >= 0 && index + 1 < normalized.length
        ? normalized.substring(index + 1)
        : normalized;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'mode': mode.storageValue,
        'onlyNew': onlyNew,
        'runOnRefresh': runOnRefresh,
        'minDurationMs': minDurationMs,
        'extensions': extensions.toList()..sort(),
        'previewAcknowledged': previewAcknowledged,
        'lastRunAt': lastRunAt,
        'lastResult': lastResult,
        'lastCopied': lastCopied,
        'lastSkipped': lastSkipped,
        'lastFailed': lastFailed,
      };

  static AutoOrganizerSettings fromJson(Object? raw) {
    if (raw is! Map) return const AutoOrganizerSettings();
    final extensions = raw['extensions'];
    final minDuration = raw['minDurationMs'];
    return AutoOrganizerSettings(
      mode: AutoOrganizerModeInfo.parse(raw['mode']),
      onlyNew: raw['onlyNew'] is bool ? raw['onlyNew'] as bool : true,
      runOnRefresh:
          raw['runOnRefresh'] is bool ? raw['runOnRefresh'] as bool : true,
      minDurationMs:
          minDuration is num ? minDuration.toInt().clamp(0, 86400000) : 0,
      extensions: extensions is List
          ? extensions
              .whereType<String>()
              .map((value) => value.toLowerCase())
              .where(knownExtensions.contains)
              .toSet()
          : const <String>{},
      previewAcknowledged: raw['previewAcknowledged'] == true,
      lastRunAt: _asInt(raw['lastRunAt']),
      lastResult: raw['lastResult']?.toString(),
      lastCopied: _asInt(raw['lastCopied']) ?? 0,
      lastSkipped: _asInt(raw['lastSkipped']) ?? 0,
      lastFailed: _asInt(raw['lastFailed']) ?? 0,
    );
  }

  static int? _asInt(Object? value) =>
      value is num ? value.toInt() : null;
}

/// Источник, чья проверенная копия уже создана, но удаление ещё не
/// подтверждено. Хранится между перезапусками: отмена системного диалога не
/// должна требовать повторного копирования файла.
class PendingMoveEntry {
  const PendingMoveEntry({
    required this.id,
    required this.uri,
    required this.size,
    this.path,
    this.dateAdded,
    this.copyUri,
    this.sha256,
  });

  static const String storageKey = 'organizer_pending_moves_v1';

  final int id;
  final String uri;
  final int size;
  final String? path;
  final int? dateAdded;
  final String? copyUri;
  final String? sha256;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'uri': uri,
        'size': size,
        'path': path,
        'dateAdded': dateAdded,
        'copyUri': copyUri,
        'sha256': sha256,
      };

  static PendingMoveEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final uri = raw['uri'];
    if (id is! num || uri is! String || uri.isEmpty) return null;
    return PendingMoveEntry(
      id: id.toInt(),
      uri: uri,
      size: (raw['size'] as num?)?.toInt() ?? 0,
      path: raw['path']?.toString(),
      dateAdded: (raw['dateAdded'] as num?)?.toInt(),
      copyUri: raw['copyUri'] is String ? raw['copyUri'] as String : null,
      sha256: raw['sha256'] is String ? raw['sha256'] as String : null,
    );
  }
}

/// Результат одного запуска авто-организации.
class AutoOrganizerRun {
  const AutoOrganizerRun({
    required this.requested,
    this.copied = 0,
    this.skipped = 0,
    this.failed = 0,
    this.deleted = 0,
    this.pending = 0,
    this.cancelled = false,
    this.error,
  });

  final int requested;
  final int copied;
  final int skipped;
  final int failed;
  final int deleted;
  final int pending;
  final bool cancelled;
  final String? error;

  bool get ok => error == null && !cancelled;

  String describe() {
    if (error == 'permission') {
      return 'Нет доступа к папке назначения. Выберите её заново.';
    }
    if (error == 'folder') {
      return 'Папка назначения не выбрана.';
    }
    if (error == 'busy') {
      return 'Другая операция уже выполняется.';
    }
    if (error == 'delete_failed') {
      return 'Не удалось удалить источники. Копии сохранены, оригиналы '
          'остались в библиотеке.';
    }
    if (error == 'library_loading') {
      return 'Медиатека ещё обновляется. Повторите через несколько секунд.';
    }
    if (error == 'copy_unverified') {
      return 'Копию не удалось подтвердить. Проверьте папку назначения. '
          'Чтобы заново скопировать файл, отмените ожидающий перенос '
          'и сбросьте журнал обработки.';
    }
    if (error == 'unsupported') {
      return 'На этой версии Android нет системного подтверждения удаления. '
          'Перенос недоступен — используйте копирование.';
    }
    if (error != null) return 'Ошибка: $error';
    if (requested == 0) return 'Новых файлов для обработки нет.';
    final parts = <String>[
      if (copied > 0) 'скопировано $copied',
      if (skipped > 0) 'уже были в папке $skipped',
      if (failed > 0) 'ошибок $failed',
      if (deleted > 0) 'источников удалено $deleted',
      if (pending > 0) 'ожидают подтверждения $pending',
    ];
    if (cancelled) parts.add('операция остановлена');
    return parts.isEmpty ? 'Готово' : parts.join(' · ');
  }
}

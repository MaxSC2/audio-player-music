import 'dart:math' as math;

import 'audio_track.dart';

/// Одна запись кэша акустических отпечатков.
///
/// Ключ кэша — нормализованный путь/URI. Запись действительна только для той
/// же пары «размер + дата добавления», поэтому изменённый файл пересчитывается.
class AcousticFingerprintEntry {
  const AcousticFingerprintEntry({
    required this.fingerprint,
    required this.durationMs,
    required this.size,
    required this.dateAdded,
    required this.savedAt,
    this.algorithm = 1,
  });

  /// Сжатый base64-отпечаток Chromaprint.
  final String fingerprint;
  final int durationMs;
  final int size;
  final int dateAdded;
  final int savedAt;
  final int algorithm;

  bool get isUsable =>
      fingerprint.length >= 16 &&
      !fingerprint.contains(RegExp(r'\s')) &&
      durationMs > 0 &&
      size > 0 &&
      dateAdded > 0 &&
      algorithm == 1;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'fingerprint': fingerprint,
        'durationMs': durationMs,
        'size': size,
        'dateAdded': dateAdded,
        'savedAt': savedAt,
        'algorithm': algorithm,
      };

  static AcousticFingerprintEntry? tryParse(Object? source) {
    if (source is! Map) return null;
    final fingerprint = source['fingerprint']?.toString().trim() ?? '';
    if (fingerprint.length < 16 ||
        fingerprint.contains(RegExp(r'\s')) ||
        fingerprint.length > 100000) {
      return null;
    }
    final entry = AcousticFingerprintEntry(
      fingerprint: fingerprint,
      durationMs: (source['durationMs'] as num?)?.toInt() ?? 0,
      size: (source['size'] as num?)?.toInt() ?? 0,
      dateAdded: (source['dateAdded'] as num?)?.toInt() ?? 0,
      savedAt: (source['savedAt'] as num?)?.toInt() ?? 0,
      algorithm: (source['algorithm'] as num?)?.toInt() ?? 1,
    );
    return entry.isUsable ? entry : null;
  }
}

/// Прогресс ручного акустического скана.
class AcousticScanProgress {
  const AcousticScanProgress({
    required this.checked,
    required this.total,
    this.currentTitle,
    this.fromCache = 0,
    this.failed = 0,
  });

  final int checked;
  final int total;
  final String? currentTitle;
  final int fromCache;
  final int failed;

  double get fraction => total <= 0 ? 1 : (checked / total).clamp(0, 1);
}

/// Участник акустической группы.
class AcousticGroupMember {
  const AcousticGroupMember({
    required this.track,
    required this.similarity,
  });

  final AudioTrack track;

  /// Сходство с первым (рекомендуемым) файлом группы, 0..1.
  final double similarity;
}

/// Файлы, у которых совпал акустический отпечаток.
///
/// Это не 100% копии: биты файлов могут различаться. Группа всегда требует
/// ручного решения и никогда не удаляется автоматически.
class AcousticDuplicateGroup {
  const AcousticDuplicateGroup({required this.members});

  final List<AcousticGroupMember> members;

  List<AudioTrack> get tracks =>
      members.map((member) => member.track).toList(growable: false);

  AudioTrack get representative => members.first.track;

  /// Минимальное сходство с рекомендуемым файлом. Честнее, чем среднее:
  /// если один файл в группе сомнительный, пользователь это увидит.
  double get confidence => members
      .map((member) => member.similarity)
      .fold<double>(1, (value, next) => math.min(value, next));

  int get fileCount => members.length;
}

/// Результат ручного акустического скана.
class AcousticScanReport {
  const AcousticScanReport({
    this.groups = const <AcousticDuplicateGroup>[],
    this.totalTracks = 0,
    this.checkedFiles = 0,
    this.fingerprintedFiles = 0,
    this.cacheHits = 0,
    this.failedFiles = 0,
    this.maxSeconds = 90,
    this.threshold = 0.78,
  });

  final List<AcousticDuplicateGroup> groups;
  final int totalTracks;
  final int checkedFiles;
  final int fingerprintedFiles;
  final int cacheHits;
  final int failedFiles;
  final int maxSeconds;
  final double threshold;

  int get fileCount =>
      groups.fold<int>(0, (sum, group) => sum + group.fileCount);

  bool get hasGroups => groups.isNotEmpty;

  String get thresholdLabel => '${(threshold * 100).round()}%';
}

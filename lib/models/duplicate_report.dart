import 'audio_track.dart';

/// Группа файлов, у которых совпали размер и SHA-256 содержимого.
class ExactDuplicateGroup {
  const ExactDuplicateGroup({
    required this.hash,
    required this.size,
    required this.tracks,
  });

  final String hash;
  final int size;
  final List<AudioTrack> tracks;

  int get wastedBytes => size <= 0 ? 0 : size * (tracks.length - 1);
}

enum DuplicateConfidence { high, medium, low }

extension DuplicateConfidenceLabel on DuplicateConfidence {
  String get label => switch (this) {
        DuplicateConfidence.high => 'высокая',
        DuplicateConfidence.medium => 'средняя',
        DuplicateConfidence.low => 'низкая',
      };
}

/// Похожие по метаданным файлы, которые нельзя считать точными копиями.
class ReviewDuplicateGroup {
  const ReviewDuplicateGroup({
    required this.tracks,
    required this.confidence,
    required this.reason,
    this.containsExactCopy = false,
  });

  final List<AudioTrack> tracks;
  final DuplicateConfidence confidence;

  /// Короткое объяснение, почему группа не попала в 100%.
  final String reason;

  /// В группе есть файл, который также входит в точную группу.
  final bool containsExactCopy;
}

/// Этап проверки дублей.
///
/// [quick] — чтение небольших участков файла, чтобы отсеять заведомо разные
/// файлы одинакового размера. [full] — полный SHA-256 только для оставшихся
/// кандидатов.
enum DuplicateScanPhase { quick, full }

class DuplicateScanProgress {
  const DuplicateScanProgress({
    required this.checked,
    required this.total,
    this.currentTitle,
    this.hashed,
    this.fromCache = 0,
    this.phase = DuplicateScanPhase.full,
  });

  final int checked;
  final int total;
  final String? currentTitle;
  final int? hashed;
  final int fromCache;
  final DuplicateScanPhase phase;

  bool get isQuickPhase => phase == DuplicateScanPhase.quick;

  double get fraction => total <= 0 ? 1 : (checked / total).clamp(0, 1);
}

class DuplicateReport {
  const DuplicateReport({
    this.exactGroups = const <ExactDuplicateGroup>[],
    this.reviewGroups = const <ReviewDuplicateGroup>[],
    this.totalCandidates = 0,
    this.checkedFiles = 0,
    this.hashedFiles = 0,
    this.cacheHits = 0,
    this.failedHashes = 0,
    this.prefilteredFiles = 0,
  });

  final List<ExactDuplicateGroup> exactGroups;
  final List<ReviewDuplicateGroup> reviewGroups;
  final int totalCandidates;
  final int checkedFiles;
  final int hashedFiles;
  final int cacheHits;
  final int failedHashes;

  /// Сколько файлов отсеяла быстрая проверка без полного SHA-256.
  final int prefilteredFiles;

  int get exactFileCount =>
      exactGroups.fold<int>(0, (sum, group) => sum + group.tracks.length);

  int get exactWastedBytes =>
      exactGroups.fold<int>(0, (sum, group) => sum + group.wastedBytes);

  int get reviewFileCount =>
      reviewGroups.fold<int>(0, (sum, group) => sum + group.tracks.length);

  bool get hasAnyExact => exactGroups.isNotEmpty;
  bool get hasAnyReview => reviewGroups.isNotEmpty;

  /// Отчёт без указанных файлов.
  ///
  /// После удаления копий содержимое оставшихся файлов не меняется, поэтому
  /// повторный SHA-256 не нужен: достаточно убрать удалённые треки и группы,
  /// в которых осталось меньше двух файлов. Счётчики проверки уменьшаются на
  /// число удалённых файлов, которые были в отчёте.
  DuplicateReport withoutTrackIds(Set<int> removedIds) {
    if (removedIds.isEmpty) return this;
    final removedInReport = removedIds.where(_containsTrack).length;

    final exact = <ExactDuplicateGroup>[];
    final exactIds = <int>{};
    for (final group in exactGroups) {
      final tracks = group.tracks
          .where((track) => !removedIds.contains(track.id))
          .toList(growable: false);
      if (tracks.length < 2) continue;
      exact.add(
        ExactDuplicateGroup(hash: group.hash, size: group.size, tracks: tracks),
      );
      exactIds.addAll(tracks.map((track) => track.id));
    }
    exact.sort((a, b) {
      final byWaste = b.wastedBytes.compareTo(a.wastedBytes);
      if (byWaste != 0) return byWaste;
      return b.tracks.length.compareTo(a.tracks.length);
    });

    final review = <ReviewDuplicateGroup>[];
    for (final group in reviewGroups) {
      final tracks = group.tracks
          .where((track) => !removedIds.contains(track.id))
          .toList(growable: false);
      if (tracks.length < 2) continue;
      review.add(
        ReviewDuplicateGroup(
          tracks: tracks,
          confidence: group.confidence,
          reason: group.reason,
          containsExactCopy: tracks.any((track) => exactIds.contains(track.id)),
        ),
      );
    }
    review.sort((a, b) {
      final byConfidence = a.confidence.index.compareTo(b.confidence.index);
      if (byConfidence != 0) return byConfidence;
      return b.tracks.length.compareTo(a.tracks.length);
    });

    return DuplicateReport(
      exactGroups: exact,
      reviewGroups: review,
      totalCandidates: _reduced(totalCandidates, removedInReport),
      checkedFiles: _reduced(checkedFiles, removedInReport),
      hashedFiles: hashedFiles,
      cacheHits: cacheHits,
      failedHashes: failedHashes,
      prefilteredFiles: prefilteredFiles,
    );
  }

  bool _containsTrack(int id) =>
      exactGroups.any((group) => group.tracks.any((track) => track.id == id)) ||
      reviewGroups.any((group) => group.tracks.any((track) => track.id == id));

  static int _reduced(int value, int amount) =>
      (value - amount).clamp(0, value);
}

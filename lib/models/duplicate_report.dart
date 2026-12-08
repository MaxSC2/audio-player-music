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

class DuplicateScanProgress {
  const DuplicateScanProgress({
    required this.checked,
    required this.total,
    this.currentTitle,
    this.hashed,
    this.fromCache = 0,
  });

  final int checked;
  final int total;
  final String? currentTitle;
  final int? hashed;
  final int fromCache;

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
  });

  final List<ExactDuplicateGroup> exactGroups;
  final List<ReviewDuplicateGroup> reviewGroups;
  final int totalCandidates;
  final int checkedFiles;
  final int hashedFiles;
  final int cacheHits;
  final int failedHashes;

  int get exactFileCount =>
      exactGroups.fold<int>(0, (sum, group) => sum + group.tracks.length);

  int get exactWastedBytes =>
      exactGroups.fold<int>(0, (sum, group) => sum + group.wastedBytes);

  int get reviewFileCount =>
      reviewGroups.fold<int>(0, (sum, group) => sum + group.tracks.length);

  bool get hasAnyExact => exactGroups.isNotEmpty;
  bool get hasAnyReview => reviewGroups.isNotEmpty;
}

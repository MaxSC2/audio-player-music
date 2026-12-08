import '../models/audio_track.dart';
import '../models/duplicate_report.dart';
import 'duplicate_finder.dart';
import 'media_hash_cache.dart';

/// Хешер одного трека. В приложении — [MediaHashService], в тестах — любая
/// детерминированная функция.
typedef TrackHasher = Future<String?> Function(AudioTrack track);

/// Полный скан дублей: SHA-256 для категории «100%» и метаданные для
/// «Требуют проверки».
///
/// Файлы с уникальным размером не хешируются: побайтовый дубликат с другим
/// размером невозможен. Это главный предохранитель от чтения всей библиотеки.
Future<DuplicateReport?> scanDuplicateReport({
  required Iterable<AudioTrack> tracks,
  required TrackHasher hasher,
  MediaHashCache? cache,
  int durationToleranceMs = 2000,
  void Function(DuplicateScanProgress progress)? onProgress,
  bool Function()? isCancelled,
}) async {
  final allTracks = <AudioTrack>[];
  final seenIds = <int>{};
  for (final track in tracks) {
    if (seenIds.add(track.id)) allTracks.add(track);
  }

  final metadataGroups = findDuplicateGroups(
    allTracks,
    durationToleranceMs: durationToleranceMs,
  );

  // Кандидаты на побайтовое сравнение: только группы одинакового размера.
  final bySize = <int, List<AudioTrack>>{};
  for (final track in allTracks) {
    final size = track.size;
    if (size == null || size <= 0) continue;
    (bySize[size] ??= <AudioTrack>[]).add(track);
  }
  final hashCandidates = <AudioTrack>[];
  for (final group in bySize.values) {
    if (group.length > 1) hashCandidates.addAll(group);
  }

  final total = hashCandidates.length;
  var checked = 0;
  var hashed = 0;
  var cacheHits = 0;
  var failed = 0;
  final hashes = <int, String>{};
  final failedHashIds = <int>{};

  onProgress?.call(DuplicateScanProgress(checked: 0, total: total));

  for (final track in hashCandidates) {
    if (isCancelled?.call() == true) return null;
    onProgress?.call(
      DuplicateScanProgress(
        checked: checked,
        total: total,
        currentTitle: track.title,
        hashed: hashed,
        fromCache: cacheHits,
      ),
    );

    String? sha;
    final cached = cache?.lookup(track);
    if (cached != null && cached.length == 64) {
      sha = cached;
      cacheHits++;
    } else {
      sha = await hasher(track);
      hashed++;
      if (sha != null && sha.length == 64) {
        cache?.put(track, sha);
      }
    }

    if (sha == null || sha.length != 64) {
      failed++;
      failedHashIds.add(track.id);
    } else {
      hashes[track.id] = sha;
    }
    checked++;
    onProgress?.call(
      DuplicateScanProgress(
        checked: checked,
        total: total,
        currentTitle: track.title,
        hashed: hashed,
        fromCache: cacheHits,
      ),
    );
  }

  if (isCancelled?.call() == true) return null;
  await cache?.save();

  // Группируем по «размер + хеш». Размер обязателен: без него 100% нет.
  final exactByIdentity = <String, List<AudioTrack>>{};
  for (final track in hashCandidates) {
    final sha = hashes[track.id];
    final size = track.size;
    if (sha == null || size == null || size <= 0) continue;
    final key = '$size\u0000$sha';
    (exactByIdentity[key] ??= <AudioTrack>[]).add(track);
  }

  final exactGroups = <ExactDuplicateGroup>[];
  final exactTrackIds = <int>{};
  for (final group in exactByIdentity.values) {
    if (group.length < 2) continue;
    final size = group.first.size ?? 0;
    final sha = hashes[group.first.id]!;
    exactGroups.add(
      ExactDuplicateGroup(hash: sha, size: size, tracks: group),
    );
    exactTrackIds.addAll(group.map((track) => track.id));
  }
  exactGroups.sort((a, b) {
    final byWaste = b.wastedBytes.compareTo(a.wastedBytes);
    if (byWaste != 0) return byWaste;
    return b.tracks.length.compareTo(a.tracks.length);
  });

  // «Требуют проверки»: метаданные похожи, но хотя бы один файл не входит
  // в точную группу. Если все файлы уже точные — не дублируем карточку.
  final reviewGroups = <ReviewDuplicateGroup>[];
  for (final group in metadataGroups) {
    final exactCount =
        group.tracks.where((track) => exactTrackIds.contains(track.id)).length;
    if (exactCount == group.tracks.length) continue;
    final review = _reviewGroup(
      group.tracks,
      durationToleranceMs: durationToleranceMs,
      containsExactCopy: exactCount > 0,
      failedHashIds: failedHashIds,
    );
    reviewGroups.add(review);
  }
  reviewGroups.sort((a, b) {
    final byConfidence = a.confidence.index.compareTo(b.confidence.index);
    if (byConfidence != 0) return byConfidence;
    return b.tracks.length.compareTo(a.tracks.length);
  });

  return DuplicateReport(
    exactGroups: exactGroups,
    reviewGroups: reviewGroups,
    totalCandidates: total,
    checkedFiles: checked,
    hashedFiles: hashed,
    cacheHits: cacheHits,
    failedHashes: failed,
  );
}

ReviewDuplicateGroup _reviewGroup(
  List<AudioTrack> tracks, {
  required int durationToleranceMs,
  required bool containsExactCopy,
  required Set<int> failedHashIds,
}) {
  final sorted = List<AudioTrack>.from(tracks)
    ..sort((a, b) => a.duration.compareTo(b.duration));
  final durations = sorted.map((track) => track.duration).toList();
  final durationDiff = durations.last - durations.first;

  final sizes = sorted.map((track) => track.size).toSet();
  final knownSizes = sizes.whereType<int>().where((size) => size > 0).toList();
  final sizesDiffer = knownSizes.length > 1;
  final hasUnknownSize = sizes.contains(null);

  final albums = sorted
      .map((track) => track.album?.trim().toLowerCase() ?? '')
      .where((album) => album.isNotEmpty)
      .toSet();
  final albumsDiffer = albums.length > 1;

  final reasons = <String>[
    if (containsExactCopy)
      'часть файлов совпала побайтово, есть отличия'
    else if (sizesDiffer)
      'разный размер файлов'
    else if (tracks.any((track) => failedHashIds.contains(track.id)))
      'не удалось проверить SHA-256 части файлов'
    else if (hasUnknownSize)
      'размер части файлов неизвестен'
    else
      'размер совпал, но SHA-256 содержимого различается',
    if (durationDiff > durationToleranceMs)
      'разная длительность (${(durationDiff / 1000).toStringAsFixed(0)} с)',
    if (albumsDiffer) 'разный альбом',
  ];

  final confidence = albumsDiffer
      ? DuplicateConfidence.medium
      : durationDiff <= durationToleranceMs
          ? DuplicateConfidence.high
          : durationDiff <= 5000
              ? DuplicateConfidence.medium
              : DuplicateConfidence.low;

  return ReviewDuplicateGroup(
    tracks: sorted,
    confidence: confidence,
    reason: reasons.join(' · '),
    containsExactCopy: containsExactCopy,
  );
}

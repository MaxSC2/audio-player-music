import '../models/audio_track.dart';
import '../models/duplicate_report.dart';
import 'duplicate_finder.dart';
import 'media_hash_cache.dart';

/// Хешер одного трека. В приложении — [MediaHashService], в тестах — любая
/// детерминированная функция.
typedef TrackHasher = Future<String?> Function(AudioTrack track);

/// Confirms every selected file still matches a copy that will be retained.
/// The scan cache and quick signatures are deliberately bypassed.
Future<bool> verifyExactDuplicateSelection({
  required Iterable<ExactDuplicateGroup> groups,
  required Set<int> selectedIds,
  required TrackHasher hasher,
}) async {
  final unverified = selectedIds.toSet();
  for (final group in groups) {
    final selected = group.tracks
        .where((track) => selectedIds.contains(track.id))
        .toList(growable: false);
    if (selected.isEmpty) continue;
    for (final track in selected) {
      if (await hasher(track) != group.hash) return false;
    }
    var matchingCopy = false;
    for (final track in group.tracks) {
      if (!selectedIds.contains(track.id) && await hasher(track) == group.hash) {
        matchingCopy = true;
        break;
      }
    }
    if (!matchingCopy) return false;
    unverified.removeAll(selected.map((track) => track.id));
  }
  return unverified.isEmpty;
}

/// Быстрый отпечаток файла по нескольким небольшим блокам (начало, середина,
/// конец). Совпадение быстрых отпечатков ничего не гарантирует, а вот различие
/// доказывает, что файлы не идентичны. `null` — прочитать не удалось,
/// поэтому файл нужно проверить полным SHA-256.
typedef TrackQuickHasher = Future<String?> Function(AudioTrack track);

/// Полный скан дублей: SHA-256 для категории «100%» и метаданные для
/// «Требуют проверки».
///
/// Файлы с уникальным размером не хешируются: побайтовый дубликат с другим
/// размером невозможен. Это главный предохранитель от чтения всей библиотеки.
Future<DuplicateReport?> scanDuplicateReport({
  required Iterable<AudioTrack> tracks,
  required TrackHasher hasher,
  TrackQuickHasher? quickHasher,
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
  var quickChecked = 0;
  var prefiltered = 0;
  final fullCandidates = <AudioTrack>[];

  if (quickHasher != null && hashCandidates.isNotEmpty) {
    // Этап 1: читаем только небольшие блоки. Если у файлов одинакового
    // размера различаются начало/середина/конец, они не могут быть
    // побайтовыми копиями — полный SHA-256 им не нужен.
    final signatures = <int, String?>{};
    onProgress?.call(
      DuplicateScanProgress(
        checked: 0,
        total: total,
        phase: DuplicateScanPhase.quick,
      ),
    );
    for (final track in hashCandidates) {
      if (isCancelled?.call() == true) return null;
      onProgress?.call(
        DuplicateScanProgress(
          checked: quickChecked,
          total: total,
          currentTitle: track.title,
          phase: DuplicateScanPhase.quick,
        ),
      );
      String? signature;
      try {
        signature = await quickHasher(track);
      } catch (_) {
        signature = null;
      }
      signatures[track.id] = signature;
      quickChecked++;
      onProgress?.call(
        DuplicateScanProgress(
          checked: quickChecked,
          total: total,
          currentTitle: track.title,
          phase: DuplicateScanPhase.quick,
        ),
      );
    }
    if (isCancelled?.call() == true) return null;

    final bySignature = <String, List<AudioTrack>>{};
    final unreadableSizes = <int>{};
    for (final track in hashCandidates) {
      final signature = signatures[track.id];
      if (signature == null || signature.isEmpty) {
        // Не смогли прочитать быстрый отпечаток. Проверяем полным SHA-256
        // весь размер, иначе можно пропустить копию.
        unreadableSizes.add(track.size ?? 0);
      } else {
        final key = '${track.size}\u0000$signature';
        (bySignature[key] ??= <AudioTrack>[]).add(track);
      }
    }

    final mustHashIds = <int>{};
    for (final group in bySignature.values) {
      if (group.length > 1) {
        mustHashIds.addAll(group.map((track) => track.id));
      }
    }
    for (final track in hashCandidates) {
      if (unreadableSizes.contains(track.size ?? 0)) {
        mustHashIds.add(track.id);
      }
    }
    for (final track in hashCandidates) {
      if (mustHashIds.contains(track.id)) fullCandidates.add(track);
    }
    prefiltered = total - fullCandidates.length;
  } else {
    fullCandidates.addAll(hashCandidates);
  }

  final fullTotal = fullCandidates.length;
  var checked = 0;
  var hashed = 0;
  var cacheHits = 0;
  var failed = 0;
  final hashes = <int, String>{};
  final failedHashIds = <int>{};

  onProgress?.call(
    DuplicateScanProgress(
      checked: 0,
      total: fullTotal,
      phase: DuplicateScanPhase.full,
    ),
  );

  for (final track in fullCandidates) {
    if (isCancelled?.call() == true) return null;
    onProgress?.call(
      DuplicateScanProgress(
        checked: checked,
        total: fullTotal,
        currentTitle: track.title,
        hashed: hashed,
        fromCache: cacheHits,
        phase: DuplicateScanPhase.full,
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
        total: fullTotal,
        currentTitle: track.title,
        hashed: hashed,
        fromCache: cacheHits,
        phase: DuplicateScanPhase.full,
      ),
    );
  }

  if (isCancelled?.call() == true) return null;
  await cache?.save();

  // Группируем по «размер + хеш». Размер обязателен: без него 100% нет.
  final exactByIdentity = <String, List<AudioTrack>>{};
  for (final track in fullCandidates) {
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
    checkedFiles: quickHasher != null ? total : checked,
    hashedFiles: hashed,
    cacheHits: cacheHits,
    failedHashes: failed,
    prefilteredFiles: prefiltered,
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

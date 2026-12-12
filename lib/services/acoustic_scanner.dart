import '../models/acoustic_fingerprint.dart';
import '../models/audio_track.dart';
import 'acoustic_fingerprint_cache.dart';
import 'acoustic_fingerprint_service.dart';

typedef AcousticTrackFingerprinter = Future<AcousticFingerprintResult> Function(
  AudioTrack track, {
  int maxSeconds,
});

typedef AcousticGrouper = Future<List<int>> Function(
  List<String> fingerprints,
  List<int> durationsMs,
);

typedef AcousticSimilarity = Future<double> Function(
  String left,
  String right,
);

class _ScannedTrack {
  const _ScannedTrack({
    required this.track,
    required this.fingerprint,
    required this.durationMs,
  });

  final AudioTrack track;
  final String fingerprint;
  final int durationMs;
}

/// Ручной акустический скан.
///
/// Сначала отпечатки берутся из кэша, затем считаются только новые/изменённые
/// файлы. 1–2 worker’а декодируют треки параллельно; результат сохраняет
/// исходный порядок библиотеки, поэтому группировка детерминирована.
/// Группировка выполняется в Rust, а сходство каждой группы уточняется
/// отдельно, чтобы UI мог показать честную уверенность.
Future<AcousticScanReport?> scanAcousticDuplicates({
  required Iterable<AudioTrack> tracks,
  required AcousticTrackFingerprinter fingerprinter,
  required AcousticGrouper grouper,
  required AcousticSimilarity similarity,
  AcousticFingerprintCache? cache,
  int maxSeconds = AcousticFingerprintService.defaultMaxSeconds,
  double threshold = AcousticFingerprintService.defaultThreshold,
  int workers = 2,
  void Function(AcousticScanProgress progress)? onProgress,
  bool Function()? isCancelled,
}) async {
  final unique = <AudioTrack>[];
  final seenIds = <int>{};
  for (final track in tracks) {
    if (seenIds.add(track.id)) unique.add(track);
  }

  final workerCount = workers.clamp(1, 2);
  final scanned = List<_ScannedTrack?>.filled(unique.length, null);
  var nextIndex = 0;
  var checked = 0;
  var fingerprinted = 0;
  var cacheHits = 0;
  var failed = 0;
  var stopped = false;
  var saving = false;
  var lastSaveAt = DateTime.now();

  bool cancelRequested() => stopped || isCancelled?.call() == true;

  Future<void> saveCacheQuietly() async {
    final target = cache;
    if (target == null || saving) return;
    saving = true;
    try {
      await target.save();
    } finally {
      saving = false;
    }
  }

  void report({String? currentTitle}) {
    onProgress?.call(
      AcousticScanProgress(
        checked: checked,
        total: unique.length,
        currentTitle: currentTitle,
        fromCache: cacheHits,
        failed: failed,
      ),
    );
  }

  Future<void> processNext() async {
    if (cancelRequested()) return;
    final index = nextIndex++;
    if (index >= unique.length) return;
    final track = unique[index];
    report(currentTitle: track.title);

    final cached = cache?.lookup(track);
    if (cached != null) {
      cacheHits++;
      scanned[index] = _ScannedTrack(
        track: track,
        fingerprint: cached.fingerprint,
        durationMs: cached.durationMs,
      );
    } else {
      try {
        final result = await fingerprinter(track, maxSeconds: maxSeconds);
        final durationMs =
            result.durationMs > 0 ? result.durationMs : track.duration;
        scanned[index] = _ScannedTrack(
          track: track,
          fingerprint: result.fingerprint,
          durationMs: durationMs,
        );
        final entry = AcousticFingerprintEntry(
          fingerprint: result.fingerprint,
          durationMs: durationMs,
          size: track.size ?? 0,
          dateAdded: track.dateAdded ?? 0,
          dateModified: track.dateModified,
          savedAt: DateTime.now().millisecondsSinceEpoch,
        );
        if (entry.isUsable) {
          cache?.put(track, entry);
        }
        fingerprinted++;
        final now = DateTime.now();
        if (fingerprinted % 100 == 0 ||
            now.difference(lastSaveAt) >= const Duration(seconds: 60)) {
          lastSaveAt = now;
          await saveCacheQuietly();
        }
      } on AcousticCancelledException {
        stopped = true;
        return;
      } catch (_) {
        failed++;
      }
    }

    checked++;
    report();
  }

  Future<void> worker() async {
    while (!cancelRequested() && nextIndex < unique.length) {
      await processNext();
    }
  }

  report();
  if (cancelRequested()) return null;
  await Future.wait(List<Future<void>>.generate(workerCount, (_) => worker()));
  await cache?.save();
  if (cancelRequested()) return null;

  final groups = <AcousticDuplicateGroup>[];
  final successful = scanned.whereType<_ScannedTrack>().toList(growable: false);
  if (successful.length >= 2) {
    final labels = await grouper(
      successful.map((entry) => entry.fingerprint).toList(growable: false),
      successful.map((entry) => entry.durationMs).toList(growable: false),
    );
    if (cancelRequested()) return null;

    final buckets = <int, List<int>>{};
    for (var index = 0; index < successful.length; index++) {
      final label = index < labels.length ? labels[index] : -1;
      if (label < 0) continue;
      (buckets[label] ??= <int>[]).add(index);
    }

    for (final indices in buckets.values) {
      if (indices.length < 2) continue;
      final representative = successful[indices.first];
      final members = <AcousticGroupMember>[
        AcousticGroupMember(
          track: representative.track,
          similarity: 1,
        ),
      ];
      for (final otherIndex in indices.skip(1)) {
        if (cancelRequested()) return null;
        final other = successful[otherIndex];
        var score = await similarity(
          representative.fingerprint,
          other.fingerprint,
        );
        if (score <= 0) score = threshold;
        members.add(
          AcousticGroupMember(
            track: other.track,
            similarity: score.clamp(0.0, 1.0),
          ),
        );
      }
      groups.add(AcousticDuplicateGroup(members: members));
    }

    groups.sort((a, b) {
      final byCount = b.fileCount.compareTo(a.fileCount);
      if (byCount != 0) return byCount;
      return b.confidence.compareTo(a.confidence);
    });
  }

  return AcousticScanReport(
    groups: groups,
    totalTracks: unique.length,
    checkedFiles: checked,
    fingerprintedFiles: fingerprinted,
    cacheHits: cacheHits,
    failedFiles: failed,
    maxSeconds: maxSeconds,
    threshold: threshold,
  );
}

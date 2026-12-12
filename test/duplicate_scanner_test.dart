import 'dart:io';

import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/services/duplicate_scanner.dart';
import 'package:audio_player/services/media_hash_cache.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

late Directory _tempDir;
var _nextId = 1;

AudioTrack _track(
  String path, {
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  int duration = 120000,
  int? size,
  int? dateAdded = 1000,
}) {
  return AudioTrack(
    id: _nextId++,
    title: title,
    artist: artist,
    album: album,
    uri: 'content://media/external/audio/media/$_nextId',
    duration: duration,
    size: size ?? File(path).lengthSync(),
    dateAdded: dateAdded,
    data: path,
  );
}

Future<String?> _fileHasher(AudioTrack track) async {
  final path = track.data;
  if (path == null || !await File(path).exists()) return null;
  return sha256.convert(await File(path).readAsBytes()).toString();
}

Future<File> _write(String name, List<int> bytes) async {
  final file = File('${_tempDir.path}/$name');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

void main() {
  setUp(() async {
    _nextId = 1;
    _tempDir = await Directory.systemTemp.createTemp('neonwave_dup_');
  });

  tearDown(() async {
    if (await _tempDir.exists()) await _tempDir.delete(recursive: true);
  });

  test('identical bytes with identical size become one exact group', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 7));
    final b = await _write('b.mp3', List<int>.filled(256, 7));
    final report = await scanDuplicateReport(
      tracks: [
        _track(a.path),
        _track(b.path),
      ],
      hasher: _fileHasher,
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.exactGroups, hasLength(1));
    expect(report.exactGroups.single.tracks, hasLength(2));
    expect(report.exactGroups.single.wastedBytes, greaterThan(0));
    expect(report.reviewGroups, isEmpty);
    expect(report.hashedFiles, 2);
  });

  test('deletion rechecks cached exact copies against current contents',
      () async {
    final a = await _write('a.mp3', List<int>.filled(256, 7));
    final b = await _write('b.mp3', List<int>.filled(256, 7));
    final tracks = [_track(a.path), _track(b.path)];
    final cache = MediaHashCache.inMemory();
    final initial = (await scanDuplicateReport(
      tracks: tracks,
      hasher: _fileHasher,
      cache: cache,
    ))!;

    Future<bool> canDelete() => verifyExactDuplicateSelection(
          groups: initial.exactGroups,
          selectedIds: {tracks.first.id},
          hasher: _fileHasher,
        );

    expect(await canDelete(), isTrue);
    await b.writeAsBytes(List<int>.filled(256, 8));
    expect(await canDelete(), isFalse);

    final rescanned = (await scanDuplicateReport(
      tracks: [tracks.first, tracks.last.copyWith(dateModified: 1001)],
      hasher: _fileHasher,
      cache: cache,
    ))!;
    expect(rescanned.exactGroups, isEmpty);
  });

  test('duration tolerance controls review grouping', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 1));
    final b = await _write('b.mp3', List<int>.filled(256, 2));

    final strict = await scanDuplicateReport(
      tracks: [
        _track(a.path, duration: 120000),
        _track(b.path, duration: 125000),
      ],
      hasher: _fileHasher,
      cache: MediaHashCache.inMemory(),
      durationToleranceMs: 2000,
    );
    expect(strict, isNotNull);
    expect(strict!.reviewGroups, isEmpty);

    final loose = await scanDuplicateReport(
      tracks: [
        _track(a.path, duration: 120000),
        _track(b.path, duration: 125000),
      ],
      hasher: _fileHasher,
      cache: MediaHashCache.inMemory(),
      durationToleranceMs: 5000,
    );
    expect(loose, isNotNull);
    expect(loose!.reviewGroups, hasLength(1));
  });

  test('same metadata and size but different bytes stay in review', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 1));
    final b = await _write('b.mp3', List<int>.filled(256, 2));
    final report = await scanDuplicateReport(
      tracks: [
        _track(a.path),
        _track(b.path),
      ],
      hasher: _fileHasher,
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.exactGroups, isEmpty);
    expect(report.reviewGroups, hasLength(1));
    expect(report.reviewGroups.single.reason, contains('SHA-256'));
    expect(report.reviewGroups.single.containsExactCopy, isFalse);
  });

  test('different file size never counts as 100% and is not hashed', () async {
    final a = await _write('a.mp3', List<int>.filled(128, 1));
    final b = await _write('b.mp3', List<int>.filled(256, 1));
    var hashCalls = 0;
    final report = await scanDuplicateReport(
      tracks: [
        _track(a.path),
        _track(b.path),
      ],
      hasher: (track) async {
        hashCalls++;
        return _fileHasher(track);
      },
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.exactGroups, isEmpty);
    expect(report.reviewGroups, hasLength(1));
    expect(report.reviewGroups.single.reason, contains('разный размер'));
    expect(hashCalls, 0);
    expect(report.totalCandidates, 0);
  });

  test('partial exact copies are linked from the review group', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 9));
    final b = await _write('b.mp3', List<int>.filled(256, 9));
    final c = await _write('c.mp3', List<int>.filled(256, 4));
    final report = await scanDuplicateReport(
      tracks: [
        _track(a.path),
        _track(b.path),
        _track(c.path),
      ],
      hasher: _fileHasher,
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.exactGroups, hasLength(1));
    expect(report.exactGroups.single.tracks, hasLength(2));
    expect(report.reviewGroups, hasLength(1));
    expect(report.reviewGroups.single.tracks, hasLength(3));
    expect(report.reviewGroups.single.containsExactCopy, isTrue);
    expect(report.reviewGroups.single.reason, contains('часть файлов'));
  });

  test('hash cache avoids reading unchanged files again', () async {
    final a = await _write('a.mp3', List<int>.filled(64, 3));
    final b = await _write('b.mp3', List<int>.filled(64, 3));
    final tracks = [_track(a.path), _track(b.path)];
    final cache = MediaHashCache.inMemory();

    var calls = 0;
    final first = await scanDuplicateReport(
      tracks: tracks,
      hasher: (track) async {
        calls++;
        return _fileHasher(track);
      },
      cache: cache,
    );
    expect(first!.exactGroups, hasLength(1));
    expect(calls, 2);

    final second = await scanDuplicateReport(
      tracks: tracks,
      hasher: (track) async {
        calls++;
        return _fileHasher(track);
      },
      cache: cache,
    );
    expect(second!.exactGroups, hasLength(1));
    expect(calls, 2);
    expect(second.cacheHits, 2);
    expect(second.hashedFiles, 0);
  });

  test('unreadable file is reported and does not create a 100% group',
      () async {
    final a = await _write('a.mp3', List<int>.filled(64, 3));
    final b = await _write('b.mp3', List<int>.filled(64, 3));
    final report = await scanDuplicateReport(
      tracks: [_track(a.path), _track(b.path)],
      hasher: (_) async => null,
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.exactGroups, isEmpty);
    expect(report.failedHashes, 2);
    expect(report.reviewGroups, hasLength(1));
    expect(
      report.reviewGroups.single.reason,
      contains('не удалось проверить SHA-256'),
    );
  });

  test('cancellation returns null', () async {
    final a = await _write('a.mp3', List<int>.filled(64, 3));
    final b = await _write('b.mp3', List<int>.filled(64, 3));
    final report = await scanDuplicateReport(
      tracks: [_track(a.path), _track(b.path)],
      hasher: _fileHasher,
      cache: MediaHashCache.inMemory(),
      isCancelled: () => true,
    );
    expect(report, isNull);
  });

  test('unique sizes are not hashed even when metadata matches', () async {
    final a = await _write('a.mp3', List<int>.filled(64, 3));
    final b = await _write('b.mp3', List<int>.filled(65, 3));
    final report = await scanDuplicateReport(
      tracks: [_track(a.path), _track(b.path)],
      hasher: _fileHasher,
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.totalCandidates, 0);
    expect(report.exactGroups, isEmpty);
    expect(report.reviewGroups, hasLength(1));
    expect(report.reviewGroups.single.reason, contains('разный размер'));
  });

  test('quick prefilter skips full hashing when samples differ', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 1));
    final b = await _write('b.mp3', List<int>.filled(256, 2));
    var fullCalls = 0;
    var quickCalls = 0;
    final report = await scanDuplicateReport(
      tracks: [_track(a.path), _track(b.path)],
      hasher: (track) async {
        fullCalls++;
        return _fileHasher(track);
      },
      quickHasher: (track) async {
        quickCalls++;
        return track.data ?? '';
      },
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.exactGroups, isEmpty);
    expect(report.reviewGroups, hasLength(1));
    expect(report.prefilteredFiles, 2);
    expect(report.hashedFiles, 0);
    expect(fullCalls, 0);
    expect(quickCalls, 2);
  });

  test('quick prefilter hashes candidates with matching samples', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 1));
    final b = await _write('b.mp3', List<int>.filled(256, 2));
    var fullCalls = 0;
    final report = await scanDuplicateReport(
      tracks: [_track(a.path), _track(b.path)],
      hasher: (track) async {
        fullCalls++;
        return _fileHasher(track);
      },
      // Искусственное совпадение: полный SHA-256 обязан различить файлы.
      quickHasher: (_) async => 'same-sample',
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.exactGroups, isEmpty);
    expect(report.hashedFiles, 2);
    expect(report.prefilteredFiles, 0);
    expect(fullCalls, 2);
  });

  test('quick prefilter keeps exact copies after full hash', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 7));
    final b = await _write('b.mp3', List<int>.filled(256, 7));
    final report = await scanDuplicateReport(
      tracks: [_track(a.path), _track(b.path)],
      hasher: _fileHasher,
      quickHasher: (_) async => 'same-sample',
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(report!.exactGroups, hasLength(1));
    expect(report.hashedFiles, 2);
  });

  test('unreadable quick sample forces full hash for the whole size', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 1));
    final b = await _write('b.mp3', List<int>.filled(256, 2));
    var fullCalls = 0;
    final report = await scanDuplicateReport(
      tracks: [
        _track(a.path, title: 'A'),
        _track(b.path, title: 'B'),
      ],
      hasher: (track) async {
        fullCalls++;
        return _fileHasher(track);
      },
      quickHasher: (track) async => track.title == 'A' ? null : 'sample',
      cache: MediaHashCache.inMemory(),
    );

    expect(report, isNotNull);
    expect(fullCalls, 2);
    expect(report!.hashedFiles, 2);
    expect(report.prefilteredFiles, 0);
  });

  test('quick phase progress is reported before full hashing', () async {
    final a = await _write('a.mp3', List<int>.filled(256, 1));
    final b = await _write('b.mp3', List<int>.filled(256, 2));
    final phases = <bool>[];
    final report = await scanDuplicateReport(
      tracks: [_track(a.path), _track(b.path)],
      hasher: _fileHasher,
      quickHasher: (_) async => 'same-sample',
      cache: MediaHashCache.inMemory(),
      onProgress: (progress) => phases.add(progress.isQuickPhase),
    );

    expect(report, isNotNull);
    expect(phases.first, isTrue);
    expect(phases.last, isFalse);
  });
}

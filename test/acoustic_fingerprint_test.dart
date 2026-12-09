import 'dart:io';

import 'package:audio_player/models/acoustic_fingerprint.dart';
import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/services/acoustic_fingerprint_cache.dart';
import 'package:audio_player/services/acoustic_fingerprint_service.dart';
import 'package:audio_player/services/acoustic_scanner.dart';
import 'package:flutter_test/flutter_test.dart';

AudioTrack _track(
  int id, {
  int duration = 180000,
  int size = 1000,
  int dateAdded = 1,
  String? data,
}) {
  return AudioTrack(
    id: id,
    title: 'Track $id',
    artist: 'Artist',
    uri: 'content://media/track/$id',
    duration: duration,
    size: size,
    dateAdded: dateAdded,
    data: data ?? '/music/track-$id.mp3',
  );
}

AcousticFingerprintEntry _entry(
  int id, {
  String? fingerprint,
  int durationMs = 180000,
  int size = 1000,
  int dateAdded = 1,
  int savedAt = 10,
}) {
  return AcousticFingerprintEntry(
    fingerprint: fingerprint ?? 'fingerprint-$id-abcdefghijklmnop',
    durationMs: durationMs,
    size: size,
    dateAdded: dateAdded,
    savedAt: savedAt,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AcousticFingerprintEntry', () {
    test('round-trips through JSON', () {
      final source = _entry(1);
      final restored = AcousticFingerprintEntry.tryParse(source.toJson());

      expect(restored, isNotNull);
      expect(restored!.fingerprint, source.fingerprint);
      expect(restored.durationMs, source.durationMs);
      expect(restored.size, source.size);
      expect(restored.dateAdded, source.dateAdded);
      expect(restored.savedAt, source.savedAt);
      expect(restored.algorithm, 1);
    });

    test('rejects broken and unusable entries', () {
      expect(AcousticFingerprintEntry.tryParse(null), isNull);
      expect(AcousticFingerprintEntry.tryParse(<String, Object?>{}), isNull);
      expect(
        AcousticFingerprintEntry.tryParse(<String, Object?>{
          'fingerprint': 'short',
          'durationMs': 1000,
          'size': 10,
          'dateAdded': 1,
        }),
        isNull,
      );
      expect(
        AcousticFingerprintEntry.tryParse(<String, Object?>{
          'fingerprint': 'has whitespace inside the fingerprint value',
          'durationMs': 1000,
          'size': 10,
          'dateAdded': 1,
        }),
        isNull,
      );
      expect(
        AcousticFingerprintEntry.tryParse(<String, Object?>{
          'fingerprint': 'A' * 32,
          'durationMs': 1000,
          'size': 10,
          'dateAdded': 1,
          'algorithm': 2,
        }),
        isNull,
      );
      expect(
        AcousticFingerprintEntry.tryParse(<String, Object?>{
          'fingerprint': 'A' * 32,
          'durationMs': 0,
          'size': 10,
          'dateAdded': 1,
        }),
        isNull,
      );
    });
  });

  group('AcousticFingerprintCache', () {
    test('uses size and dateAdded as invalidation keys', () {
      final cache = AcousticFingerprintCache.inMemory();
      final track = _track(1);
      cache.put(track, _entry(1));

      expect(cache.lookup(track), isNotNull);
      expect(cache.lookup(_track(1, size: 2000)), isNull);
      expect(cache.lookup(_track(1, dateAdded: 2)), isNull);
      expect(cache.lookup(_track(1, data: '/music/other.mp3')), isNull);
    });

    test('does not cache tracks without size or dateAdded', () {
      final cache = AcousticFingerprintCache.inMemory();
      final track = _track(1, size: 0, dateAdded: 0);
      cache.put(track, _entry(1, size: 0, dateAdded: 0));

      expect(cache.length, 0);
      expect(cache.lookup(track), isNull);
    });

    test('persists and reloads entries', () async {
      final directory = await Directory.systemTemp.createTemp(
        'neonwave_acoustic_test_',
      );
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });

      final track = _track(7);
      final cache = await AcousticFingerprintCache.open(directory: directory);
      cache.put(track, _entry(7));
      await cache.save();

      final reopened =
          await AcousticFingerprintCache.open(directory: directory);
      final restored = reopened.lookup(track);
      expect(restored, isNotNull);
      expect(restored!.fingerprint, _entry(7).fingerprint);
    });
  });

  group('AcousticDuplicateGroup', () {
    test('confidence is the weakest member', () {
      final group = AcousticDuplicateGroup(
        members: <AcousticGroupMember>[
          AcousticGroupMember(track: _track(1), similarity: 1),
          AcousticGroupMember(track: _track(2), similarity: 0.95),
          AcousticGroupMember(track: _track(3), similarity: 0.84),
        ],
      );

      expect(group.confidence, 0.84);
      expect(group.fileCount, 3);
      expect(group.representative.id, 1);
    });
  });

  group('AcousticScanReport.withoutTrackIds', () {
    test('keeps groups with two files and promotes a new representative', () {
      final report = AcousticScanReport(
        groups: <AcousticDuplicateGroup>[
          AcousticDuplicateGroup(
            members: <AcousticGroupMember>[
              AcousticGroupMember(track: _track(1), similarity: 1),
              AcousticGroupMember(track: _track(2), similarity: 0.95),
              AcousticGroupMember(track: _track(3), similarity: 0.9),
            ],
          ),
        ],
        totalTracks: 3,
        checkedFiles: 3,
      );

      final updated = report.withoutTrackIds(<int>{1});

      expect(updated.groups, hasLength(1));
      final members = updated.groups.single.members;
      expect(members.map((member) => member.track.id), <int>[2, 3]);
      expect(members.first.similarity, 1);
      expect(updated.groups.single.representative.id, 2);
      expect(updated.totalTracks, 2);
      expect(updated.checkedFiles, 2);
    });

    test('drops groups that have fewer than two files left', () {
      final report = AcousticScanReport(
        groups: <AcousticDuplicateGroup>[
          AcousticDuplicateGroup(
            members: <AcousticGroupMember>[
              AcousticGroupMember(track: _track(1), similarity: 1),
              AcousticGroupMember(track: _track(2), similarity: 0.9),
            ],
          ),
        ],
        totalTracks: 2,
        checkedFiles: 2,
      );

      final updated = report.withoutTrackIds(<int>{2});

      expect(updated.groups, isEmpty);
      expect(updated.hasGroups, isFalse);
      expect(updated.totalTracks, 1);
    });

    test('returns the same report when nothing was removed', () {
      final report = AcousticScanReport(
        groups: <AcousticDuplicateGroup>[
          AcousticDuplicateGroup(
            members: <AcousticGroupMember>[
              AcousticGroupMember(track: _track(1), similarity: 1),
              AcousticGroupMember(track: _track(2), similarity: 0.9),
            ],
          ),
        ],
      );

      expect(identical(report.withoutTrackIds(<int>{}), report), isTrue);
    });
  });

  group('scanAcousticDuplicates', () {
    test('uses cache, fingerprints new tracks and groups results', () async {
      final tracks = <AudioTrack>[
        _track(1),
        _track(2),
        _track(3, size: 2000),
        _track(4, size: 3000),
        _track(5, size: 4000),
      ];
      final cache =
          AcousticFingerprintCache.inMemory(<String, AcousticFingerprintEntry>{
        AcousticFingerprintCache.identityFor(tracks[0]): _entry(1),
        AcousticFingerprintCache.identityFor(tracks[1]): _entry(2),
      });
      final progress = <AcousticScanProgress>[];
      final fingerprinted = <int>[];

      final report = await scanAcousticDuplicates(
        tracks: tracks,
        cache: cache,
        fingerprinter: (track, {maxSeconds = 90}) async {
          fingerprinted.add(track.id);
          return AcousticFingerprintResult(
            fingerprint: 'fingerprint-${track.id}-abcdefghijklmnop',
            durationMs: track.duration,
            decodedMs: 90000,
            sampleRate: 44100,
          );
        },
        grouper: (fingerprints, durationsMs) async {
          expect(fingerprints, hasLength(5));
          expect(durationsMs, hasLength(5));
          return <int>[0, 0, 1, 1, 2];
        },
        similarity: (left, right) async => 0.91,
        onProgress: progress.add,
      );

      expect(report, isNotNull);
      expect(report!.checkedFiles, 5);
      expect(report.cacheHits, 2);
      expect(report.fingerprintedFiles, 3);
      expect(report.failedFiles, 0);
      expect(report.groups, hasLength(2));
      expect(report.groups[0].fileCount, 2);
      expect(report.groups[1].fileCount, 2);
      expect(report.groups[0].confidence, 0.91);
      expect(fingerprinted, unorderedEquals(<int>[3, 4, 5]));
      expect(cache.length, 5);
      expect(progress.last.checked, 5);
      expect(progress.last.total, 5);
    });

    test('counts failed files and continues', () async {
      final tracks = <AudioTrack>[
        _track(1),
        _track(2, size: 2000),
        _track(3, size: 3000),
      ];
      final report = await scanAcousticDuplicates(
        tracks: tracks,
        fingerprinter: (track, {maxSeconds = 90}) async {
          if (track.id == 2) throw const AcousticFingerprintException('broken');
          return AcousticFingerprintResult(
            fingerprint: 'fingerprint-${track.id}-abcdefghijklmnop',
            durationMs: track.duration,
            decodedMs: 90000,
            sampleRate: 44100,
          );
        },
        grouper: (fingerprints, durationsMs) async {
          expect(fingerprints, hasLength(2));
          return <int>[0, 1];
        },
        similarity: (left, right) async => 0.9,
      );

      expect(report, isNotNull);
      expect(report!.checkedFiles, 3);
      expect(report.failedFiles, 1);
      expect(report.fingerprintedFiles, 2);
      expect(report.groups, isEmpty);
    });

    test('returns null when cancelled', () async {
      var calls = 0;
      final report = await scanAcousticDuplicates(
        tracks: <AudioTrack>[_track(1), _track(2, size: 2000)],
        fingerprinter: (track, {maxSeconds = 90}) async {
          return AcousticFingerprintResult(
            fingerprint: 'fingerprint-${track.id}-abcdefghijklmnop',
            durationMs: track.duration,
            decodedMs: 90000,
            sampleRate: 44100,
          );
        },
        grouper: (fingerprints, durationsMs) async => const <int>[],
        similarity: (left, right) async => 0.9,
        isCancelled: () => calls++ > 0,
      );

      expect(report, isNull);
    });

    test('does not group a single readable track', () async {
      final report = await scanAcousticDuplicates(
        tracks: <AudioTrack>[_track(1)],
        fingerprinter: (track, {maxSeconds = 90}) async {
          return AcousticFingerprintResult(
            fingerprint: 'fingerprint-${track.id}-abcdefghijklmnop',
            durationMs: track.duration,
            decodedMs: 90000,
            sampleRate: 44100,
          );
        },
        grouper: (fingerprints, durationsMs) async {
          fail('grouper must not be called for one track');
        },
        similarity: (left, right) async => 0.9,
      );

      expect(report, isNotNull);
      expect(report!.groups, isEmpty);
      expect(report.checkedFiles, 1);
    });

    test('runs at most two workers and keeps library order', () async {
      final tracks = <AudioTrack>[
        for (var index = 1; index <= 6; index++)
          _track(index, size: 1000 + index),
      ];
      var active = 0;
      var maxActive = 0;

      final report = await scanAcousticDuplicates(
        tracks: tracks,
        workers: 5,
        fingerprinter: (track, {maxSeconds = 90}) async {
          active++;
          if (active > maxActive) maxActive = active;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          active--;
          return AcousticFingerprintResult(
            fingerprint: 'fingerprint-${track.id}-abcdefghijklmnop',
            durationMs: track.duration,
            decodedMs: 90000,
            sampleRate: 44100,
          );
        },
        grouper: (fingerprints, durationsMs) async {
          expect(fingerprints, hasLength(6));
          return List<int>.generate(6, (_) => 0);
        },
        similarity: (left, right) async => 0.93,
      );

      expect(maxActive, 2);
      expect(report, isNotNull);
      expect(report!.groups, hasLength(1));
      expect(
        report.groups.single.members.map((member) => member.track.id),
        <int>[1, 2, 3, 4, 5, 6],
      );
    });
  });

  group('AcousticEngineDiagnostics', () {
    test('разбирает успешную диагностику движка', () {
      final diagnostics = AcousticEngineDiagnostics.fromMap(
        const <String, dynamic>{
          'available': true,
          'version': 'neonwave_fp 0.1.0',
          'abis': 'arm64-v8a',
          'nativeLibraryDir': '/data/app/lib/arm64',
          'libraryPresent': true,
          'extractNativeLibs': false,
        },
      );

      expect(diagnostics.available, isTrue);
      expect(diagnostics.version, 'neonwave_fp 0.1.0');
      expect(diagnostics.error, isNull);
      expect(diagnostics.abis, 'arm64-v8a');
      expect(diagnostics.libraryPresent, isTrue);
      expect(diagnostics.extractNativeLibs, isFalse);
    });

    test('сохраняет ошибку загрузки библиотеки', () {
      final diagnostics = AcousticEngineDiagnostics.fromMap(
        const <String, dynamic>{
          'available': false,
          'error': 'UnsatisfiedLinkError: dlopen failed',
          'libraryPresent': false,
        },
      );

      expect(diagnostics.available, isFalse);
      expect(diagnostics.error, contains('UnsatisfiedLinkError'));
      expect(diagnostics.libraryPresent, isFalse);
    });
  });
}

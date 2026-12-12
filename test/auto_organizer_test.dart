import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/models/auto_organizer.dart';
import 'package:flutter_test/flutter_test.dart';

AudioTrack _track({
  String title = 'Song',
  String? data = '/storage/emulated/0/Download/song.mp3',
  String uri = 'content://media/external/audio/media/1',
  int duration = 180000,
  int? size = 4096,
  int? dateAdded = 100,
}) {
  return AudioTrack(
    id: title.hashCode,
    title: title,
    artist: 'Artist',
    uri: uri,
    duration: duration,
    size: size,
    dateAdded: dateAdded,
    data: data,
  );
}

void main() {
  group('AutoOrganizerSettings filters', () {
    const settings = AutoOrganizerSettings();

    test('defaults are safe: disabled, all formats, no duration limit', () {
      expect(settings.mode, AutoOrganizerMode.off);
      expect(settings.enabled, isFalse);
      expect(settings.onlyNew, isTrue);
      expect(settings.runOnRefresh, isTrue);
      expect(settings.minDurationMs, 0);
      expect(settings.extensions, isEmpty);
      expect(settings.allows(_track(duration: 1)), isTrue);
    });

    test('requires explicit preview acknowledgement to be enabled', () {
      const copy = AutoOrganizerSettings(mode: AutoOrganizerMode.copy);
      expect(copy.enabled, isFalse);
      expect(
        copy.copyWith(previewAcknowledged: true).enabled,
        isTrue,
      );
    });

    test('applies minimum duration', () {
      const limited = AutoOrganizerSettings(minDurationMs: 60000);
      expect(limited.allows(_track(duration: 59999)), isFalse);
      expect(limited.allows(_track(duration: 60000)), isTrue);
    });

    test('applies extension filter case-insensitively', () {
      const flacOnly = AutoOrganizerSettings(extensions: {'flac'});
      expect(
        flacOnly.allows(_track(data: '/Music/song.FLAC')),
        isTrue,
      );
      expect(
        flacOnly.allows(_track(data: '/Music/song.mp3')),
        isFalse,
      );
      expect(
        flacOnly.allows(_track(data: null, uri: 'content://x/song.flac')),
        isTrue,
      );
      expect(
        flacOnly.allows(_track(data: null, uri: 'content://x/1')),
        isFalse,
      );
    });
  });

  group('AutoOrganizerSettings keys and names', () {
    test('stable key changes only with path, size or date', () {
      final a = _track();
      final b = _track();
      final c = _track(size: 9999);
      expect(
        AutoOrganizerSettings.trackKey(a),
        AutoOrganizerSettings.trackKey(b),
      );
      expect(
        AutoOrganizerSettings.trackKey(a),
        isNot(AutoOrganizerSettings.trackKey(c)),
      );
    });

    test('falls back to the URI when the path is missing', () {
      final track = _track(data: null, uri: 'content://media/external/10');
      final key = AutoOrganizerSettings.trackKey(track);
      expect(key, contains('content://media/external/10'));
    });

    test('keeps the original file name when available', () {
      expect(
        AutoOrganizerSettings.fileNameFor(_track()),
        'song.mp3',
      );
      expect(
        AutoOrganizerSettings.fileNameFor(
          _track(data: '/Music/Artist - Song (Live).flac'),
        ),
        'Artist - Song (Live).flac',
      );
    });

    test('uses URI name, then title with a safe extension', () {
      expect(
        AutoOrganizerSettings.fileNameFor(
          _track(data: null, uri: 'content://tree/document/name.opus'),
        ),
        'name.opus',
      );
      expect(
        AutoOrganizerSettings.fileNameFor(
          _track(data: null, uri: 'content://media/external/12345', title: 'A/B'),
        ),
        'A_B.mp3',
      );
      expect(
        AutoOrganizerSettings.fileNameFor(
          _track(data: null, uri: 'content://media/external/12345',
              title: 'Mr. Brightside'),
        ),
        'Mr. Brightside.mp3',
      );
      expect(
        AutoOrganizerSettings.fileNameFor(
          _track(data: '/Music/Artist - Song', title: 'Artist - Song'),
        ),
        'Artist - Song.mp3',
      );
    });

    test('sanitizes characters Android rejects', () {
      expect(
        AutoOrganizerSettings.fileNameFor(
          _track(data: '/Music/a:b*c?d.mp3'),
        ),
        'a_b_c_d.mp3',
      );
    });
  });

  group('AutoOrganizerSettings serialization', () {
    test('round-trips all fields', () {
      const settings = AutoOrganizerSettings(
        mode: AutoOrganizerMode.move,
        onlyNew: false,
        runOnRefresh: false,
        minDurationMs: 30000,
        extensions: {'mp3', 'flac'},
        previewAcknowledged: true,
        lastRunAt: 1234,
        lastResult: 'скопировано 3',
        lastCopied: 3,
        lastSkipped: 2,
        lastFailed: 1,
      );
      final decoded = AutoOrganizerSettings.fromJson(settings.toJson());
      expect(decoded.mode, AutoOrganizerMode.move);
      expect(decoded.onlyNew, isFalse);
      expect(decoded.runOnRefresh, isFalse);
      expect(decoded.minDurationMs, 30000);
      expect(decoded.extensions, {'mp3', 'flac'});
      expect(decoded.previewAcknowledged, isTrue);
      expect(decoded.lastRunAt, 1234);
      expect(decoded.lastResult, 'скопировано 3');
      expect(decoded.lastCopied, 3);
      expect(decoded.lastSkipped, 2);
      expect(decoded.lastFailed, 1);
    });

    test('tolerates broken data and unknown values', () {
      final fromNull = AutoOrganizerSettings.fromJson(null);
      expect(fromNull.mode, AutoOrganizerMode.off);
      expect(fromNull.onlyNew, isTrue);

      final broken = AutoOrganizerSettings.fromJson({
        'mode': 'explode',
        'onlyNew': 'yes',
        'runOnRefresh': 0,
        'minDurationMs': -5,
        'extensions': ['mp3', 'exe', 42],
        'previewAcknowledged': 'true',
        'lastRunAt': 'soon',
      });
      expect(broken.mode, AutoOrganizerMode.off);
      expect(broken.onlyNew, isTrue);
      expect(broken.runOnRefresh, isTrue);
      expect(broken.minDurationMs, 0);
      expect(broken.extensions, {'mp3'});
      expect(broken.previewAcknowledged, isFalse);
      expect(broken.lastRunAt, isNull);
    });

    test('mode parses storage values', () {
      expect(AutoOrganizerModeInfo.parse('copy'), AutoOrganizerMode.copy);
      expect(AutoOrganizerModeInfo.parse('move'), AutoOrganizerMode.move);
      expect(AutoOrganizerModeInfo.parse('off'), AutoOrganizerMode.off);
      expect(AutoOrganizerModeInfo.parse(null), AutoOrganizerMode.off);
    });
  });

  group('AutoOrganizerRun summary', () {
    test('describes an empty run and an error', () {
      expect(
        const AutoOrganizerRun(requested: 0).describe(),
        contains('Новых файлов'),
      );
      expect(
        const AutoOrganizerRun(requested: 0, error: 'permission').describe(),
        contains('Нет доступа'),
      );
      expect(
        const AutoOrganizerRun(requested: 0, error: 'delete_failed').describe(),
        contains('Копии сохранены'),
      );
      expect(
        const AutoOrganizerRun(requested: 0, error: 'library_loading')
            .describe(),
        contains('обновляется'),
      );
      expect(
        const AutoOrganizerRun(requested: 0, error: 'unsupported').describe(),
        contains('Перенос недоступен'),
      );
      expect(
        const AutoOrganizerRun(requested: 0, error: 'busy').describe(),
        contains('Другая операция'),
      );
      expect(
        const AutoOrganizerRun(
          requested: 4,
          copied: 2,
          skipped: 1,
          failed: 1,
          deleted: 2,
          pending: 1,
        ).describe(),
        allOf(
          contains('скопировано 2'),
          contains('уже были в папке 1'),
          contains('ошибок 1'),
          contains('удалено 2'),
          contains('ожидают подтверждения 1'),
        ),
      );
    });

    test('is not ok when cancelled or failed', () {
      expect(const AutoOrganizerRun(requested: 1, deleted: 1).ok, isTrue);
      expect(
        const AutoOrganizerRun(requested: 1, cancelled: true).ok,
        isFalse,
      );
      expect(
        const AutoOrganizerRun(requested: 1, error: 'copy_failed').ok,
        isFalse,
      );
    });
  });

  group('PendingMoveEntry', () {
    test('round-trips the fields needed to retry deletion', () {
      const entry = PendingMoveEntry(
        id: 7,
        uri: 'content://media/external/audio/media/7',
        size: 2048,
        path: '/storage/emulated/0/Music/a.mp3',
        dateAdded: 123,
        copyUri: 'content://storage/document/copied',
        sha256: 'sha256-of-copy',
      );
      final decoded = PendingMoveEntry.fromJson(entry.toJson());
      expect(decoded, isNotNull);
      expect(decoded!.id, 7);
      expect(decoded.uri, entry.uri);
      expect(decoded.size, 2048);
      expect(decoded.path, entry.path);
      expect(decoded.dateAdded, 123);
      expect(decoded.copyUri, entry.copyUri);
      expect(decoded.sha256, entry.sha256);
    });

    test('rejects broken entries instead of crashing', () {
      expect(PendingMoveEntry.fromJson(null), isNull);
      expect(PendingMoveEntry.fromJson('broken'), isNull);
      expect(PendingMoveEntry.fromJson({'id': '7', 'uri': 'x'}), isNull);
      expect(PendingMoveEntry.fromJson({'id': 7, 'uri': ''}), isNull);
      final minimal = PendingMoveEntry.fromJson({'id': 7, 'uri': 'x'});
      expect(minimal, isNotNull);
      expect(minimal!.size, 0);
      expect(minimal.path, isNull);
      expect(minimal.copyUri, isNull);
      expect(minimal.sha256, isNull);
    });
  });
}

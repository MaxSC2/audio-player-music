import 'package:audio_player/models/quarantine_entry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  QuarantineEntry entry({
    required String uri,
    int movedAt = 100,
    String name = 'song.mp3',
    int size = 1234,
  }) {
    return QuarantineEntry(
      id: uri,
      originalPath: '/storage/emulated/0/Music/$name',
      originalUri: 'content://media/external/audio/media/1',
      fileName: name,
      quarantineUri: uri,
      size: size,
      movedAt: movedAt,
      folderName: 'Duplicates',
      sha256: 'abc123',
    );
  }

  test('round-trips every field needed for restore', () {
    final source = entry(uri: 'content://tree/document/song.mp3');
    final restored = QuarantineEntry.fromJson(source.toJson());

    expect(restored, isNotNull);
    expect(restored!.id, source.id);
    expect(restored.originalPath, source.originalPath);
    expect(restored.originalUri, source.originalUri);
    expect(restored.fileName, source.fileName);
    expect(restored.quarantineUri, source.quarantineUri);
    expect(restored.size, source.size);
    expect(restored.movedAt, source.movedAt);
    expect(restored.folderName, source.folderName);
    expect(restored.sha256, source.sha256);
  });

  test('rejects entries without a quarantine URI', () {
    expect(QuarantineEntry.fromJson(null), isNull);
    expect(QuarantineEntry.fromJson(<String, Object?>{}), isNull);
    expect(
      QuarantineEntry.fromJson(<String, Object?>{'quarantineUri': '   '}),
      isNull,
    );
  });

  test('falls back to the quarantine URI and source name', () {
    final restored = QuarantineEntry.fromJson(<String, Object?>{
      'quarantineUri': 'content://tree/document/copy.mp3',
      'originalPath': '/Music/Artist/Song.mp3',
    });

    expect(restored, isNotNull);
    expect(restored!.id, 'content://tree/document/copy.mp3');
    expect(restored.displayName, 'copy.mp3');
    expect(restored.originalName, 'Song.mp3');
  });

  test('parses manifest entries and keeps SHA-256', () {
    final parsed = QuarantineEntry.fromManifestJson(<String, Object?>{
      'uri': 'content://tree/document/copy.mp3',
      'originalPath': '/Music/Artist/Song.mp3',
      'originalUri': 'content://media/external/audio/media/7',
      'fileName': 'Song.mp3',
      'size': 9876,
      'sha256': 'deadbeef',
      'movedAt': 123,
    }, folderName: 'Duplicates');

    expect(parsed, isNotNull);
    expect(parsed!.id, 'content://tree/document/copy.mp3');
    expect(parsed.quarantineUri, 'content://tree/document/copy.mp3');
    expect(parsed.originalPath, '/Music/Artist/Song.mp3');
    expect(parsed.size, 9876);
    expect(parsed.sha256, 'deadbeef');
    expect(parsed.folderName, 'Duplicates');
    expect(
      QuarantineEntry.fromManifestJson(<String, Object?>{'uri': '  '}),
      isNull,
    );
  });

  test('decodeList dedupes by id and sorts newest first', () {
    final entries = <Object?>[
      entry(uri: 'a', movedAt: 1).toJson(),
      entry(uri: 'b', movedAt: 3).toJson(),
      entry(uri: 'a', movedAt: 2).toJson(),
      'broken',
    ];

    final decoded = QuarantineEntry.decodeList(entries);

    expect(decoded.map((e) => e.id), ['b', 'a']);
    expect(decoded.first.movedAt, 3);
  });

  test('decodeList caps the journal and tolerates broken JSON', () {
    final many = <Object?>[
      for (var i = 0; i < QuarantineEntry.maxEntries + 25; i++)
        entry(uri: 'file-$i', movedAt: i).toJson(),
    ];

    expect(QuarantineEntry.decodeList(many), hasLength(QuarantineEntry.maxEntries));
    expect(QuarantineEntry.decodeList('{not json'), isEmpty);
    expect(QuarantineEntry.decodeList('[]'), isEmpty);
  });
}

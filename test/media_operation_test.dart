import 'package:audio_player/models/media_operation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  MediaOperation operation({
    String id = 'op-1',
    MediaOperationKind kind = MediaOperationKind.copy,
    int at = 100,
  }) {
    return MediaOperation(
      id: id,
      kind: kind,
      at: at,
      automatic: true,
      requested: 5,
      copied: 3,
      skipped: 1,
      failed: 1,
      deleted: 2,
      pending: 1,
      bytes: 12345,
      destination: 'Music',
      error: 'permission',
      cancelled: true,
    );
  }

  test('round-trips every field', () {
    final source = operation();
    final restored = MediaOperation.fromJson(source.toJson());

    expect(restored, isNotNull);
    expect(restored!.id, source.id);
    expect(restored.kind, source.kind);
    expect(restored.at, source.at);
    expect(restored.automatic, isTrue);
    expect(restored.requested, 5);
    expect(restored.copied, 3);
    expect(restored.skipped, 1);
    expect(restored.failed, 1);
    expect(restored.deleted, 2);
    expect(restored.pending, 1);
    expect(restored.bytes, 12345);
    expect(restored.destination, 'Music');
    expect(restored.error, 'permission');
    expect(restored.cancelled, isTrue);
  });

  test('rejects unknown kinds and broken entries', () {
    expect(MediaOperation.fromJson(null), isNull);
    expect(MediaOperation.fromJson(<String, Object?>{}), isNull);
    expect(
      MediaOperation.fromJson(<String, Object?>{
        'id': 'x',
        'kind': 'unknown',
        'at': 1,
      }),
      isNull,
    );
  });

  test('clamps negative counters and fills a missing id', () {
    final restored = MediaOperation.fromJson(<String, Object?>{
      'kind': 'delete',
      'at': 42,
      'requested': -5,
      'deleted': -1,
    });

    expect(restored, isNotNull);
    expect(restored!.id, '42-delete');
    expect(restored.requested, 0);
    expect(restored.deleted, 0);
    expect(restored.destination, isNull);
    expect(restored.error, isNull);
  });

  test('describes each operation without hiding failures', () {
    expect(operation().describe(), contains('Скопировано: 3 из 5'));
    expect(operation().describe(), contains('ошибок: 1'));

    expect(
      operation(kind: MediaOperationKind.quarantine).describe(),
      contains('В карантин: 3'),
    );
    expect(
      operation(kind: MediaOperationKind.autoMove).describe(),
      contains('ждут подтверждения: 1'),
    );
    expect(
      operation(kind: MediaOperationKind.restore).describe(),
      contains('Возвращено: 3 из 5'),
    );
    expect(
      operation(kind: MediaOperationKind.importManifest).describe(),
      'Импортировано записей: 3',
    );
    expect(
      operation(kind: MediaOperationKind.forgetManifest).describe(),
      'Забыто записей: 2',
    );
  });

  test('decodeList dedupes by id and sorts newest first', () {
    final decoded = MediaOperation.decodeList(<Object?>[
      operation(id: 'a', at: 1).toJson(),
      operation(id: 'b', at: 3).toJson(),
      operation(id: 'a', at: 2).toJson(),
      'broken',
    ]);

    expect(decoded.map((entry) => entry.id), ['b', 'a']);
    expect(decoded.first.at, 3);
  });

  test('decodeList caps the history and tolerates broken JSON', () {
    final many = <Object?>[
      for (var i = 0; i < MediaOperation.maxEntries + 20; i++)
        operation(id: 'op-$i', at: i).toJson(),
    ];

    expect(
      MediaOperation.decodeList(many),
      hasLength(MediaOperation.maxEntries),
    );
    expect(MediaOperation.decodeList('{not json'), isEmpty);
    expect(MediaOperation.decodeList('[]'), isEmpty);
    expect(MediaOperation.decodeList(<String, Object?>{}), isEmpty);
  });

  test('encodeList round-trips through JSON text', () {
    final source = <MediaOperation>[
      operation(id: 'a', at: 5),
      operation(id: 'b', at: 7),
    ];

    final decoded = MediaOperation.decodeList(
      MediaOperation.encodeList(source),
    );

    expect(decoded.map((entry) => entry.id), ['b', 'a']);
    expect(decoded.first.bytes, 12345);
  });

  test('now creates a unique id and the current timestamp', () {
    final before = DateTime.now().millisecondsSinceEpoch;
    final first = MediaOperation.now(kind: MediaOperationKind.delete);
    final second = MediaOperation.now(kind: MediaOperationKind.delete);

    expect(first.id, isNot(second.id));
    expect(first.id, contains('delete'));
    expect(first.at, greaterThanOrEqualTo(before));
    expect(first.automatic, isFalse);
  });
}

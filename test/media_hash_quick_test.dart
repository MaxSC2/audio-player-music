import 'dart:io';
import 'dart:typed_data';

import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/services/media_hash_service.dart';
import 'package:flutter_test/flutter_test.dart';

late Directory _tempDir;
var _nextId = 1;

AudioTrack _track(String path) {
  return AudioTrack(
    id: _nextId++,
    title: 'Song',
    artist: 'Artist',
    uri: 'content://media/external/audio/media/$_nextId',
    duration: 120000,
    data: path,
  );
}

Future<File> _write(String name, Uint8List bytes) async {
  final file = File('${_tempDir.path}/$name');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Uint8List _filled(int length, int value) =>
    Uint8List.fromList(List<int>.filled(length, value));

void main() {
  const service = MediaHashService();
  const size = 512 * 1024;

  setUp(() async {
    _nextId = 1;
    _tempDir = await Directory.systemTemp.createTemp('neonwave_quick_hash_');
  });

  tearDown(() async {
    await _tempDir.delete(recursive: true);
  });

  test('identical files have the same quick signature', () async {
    final bytes = _filled(size, 7);
    final a = await _write('a.mp3', bytes);
    final b = await _write('b.mp3', Uint8List.fromList(bytes));

    final left = await service.quickSignature(_track(a.path));
    final right = await service.quickSignature(_track(b.path));

    expect(left, isNotNull);
    expect(left, right);
  });

  test('difference in the first block changes the signature', () async {
    final first = _filled(size, 1);
    final second = Uint8List.fromList(first);
    second[0] = 2;
    final a = await _write('a.mp3', first);
    final b = await _write('b.mp3', second);

    final left = await service.quickSignature(_track(a.path));
    final right = await service.quickSignature(_track(b.path));

    expect(left, isNotNull);
    expect(left, isNot(right));
  });

  test('difference in the middle changes the signature', () async {
    final first = _filled(size, 1);
    final second = Uint8List.fromList(first);
    // Середина вне первого и последнего 64-КиБ блоков.
    second[size ~/ 2] = 2;
    final a = await _write('a.mp3', first);
    final b = await _write('b.mp3', second);

    final left = await service.quickSignature(_track(a.path));
    final right = await service.quickSignature(_track(b.path));

    expect(left, isNotNull);
    expect(left, isNot(right));
  });

  test('missing file has no quick signature', () async {
    final signature = await service.quickSignature(
      _track('${_tempDir.path}/missing.mp3'),
    );

    expect(signature, isNull);
  });

  test('track without a path has no quick signature', () async {
    final track = AudioTrack(
      id: 99,
      title: 'Song',
      artist: 'Artist',
      uri: 'content://media/external/audio/media/99',
      duration: 120000,
    );

    expect(await service.quickSignature(track), isNull);
  });
}

import 'package:audio_player/core/track_folders.dart';
import 'package:audio_player/models/audio_track.dart';
import 'package:flutter_test/flutter_test.dart';

var _nextId = 1;

AudioTrack _track(String? path, {String title = 'Song'}) {
  return AudioTrack(
    id: _nextId++,
    title: title,
    artist: 'Artist',
    uri: 'content://media/external/audio/media/$_nextId',
    duration: 120000,
    data: path,
  );
}

void main() {
  setUp(() => _nextId = 1);

  test('folderPathOfTrack returns the parent folder', () {
    expect(
      folderPathOfTrack(_track('/storage/emulated/0/Music/Rock/song.mp3')),
      '/storage/emulated/0/Music/Rock',
    );
    expect(
      folderPathOfTrack(_track(r'C:\Music\Rock\song.mp3')),
      'C:/Music/Rock',
    );
    expect(folderPathOfTrack(_track('song.mp3')), isNull);
    expect(folderPathOfTrack(_track(null)), isNull);
  });

  test('groupTracksByFolder keeps track order and sorts folders', () {
    final first = _track('/music/zeta/a.mp3', title: 'A');
    final second = _track('/music/alpha/b.mp3', title: 'B');
    final third = _track('/music/zeta/c.mp3', title: 'C');
    final folders = groupTracksByFolder([first, second, third]);

    expect(folders.map((folder) => folder.name), ['alpha', 'zeta']);
    expect(folders.last.tracks.map((track) => track.title), ['A', 'C']);
  });

  test('tracks without a path are collected into a fallback folder', () {
    final folders = groupTracksByFolder([
      _track(null),
      _track('song.mp3'),
      _track('/music/album/song.mp3'),
    ]);

    expect(folders.first.name, 'album');
    expect(folders.last.name, TrackFolder.unknownPath);
    expect(folders.last.isUnknown, isTrue);
    expect(folders.last.tracks, hasLength(2));
  });

  test('folderName handles roots and trailing separators', () {
    expect(folderName('/storage/emulated/0/Music'), 'Music');
    expect(folderName('/storage/emulated/0/Music/'), 'Music');
    expect(folderName(TrackFolder.unknownPath), TrackFolder.unknownPath);
  });
}

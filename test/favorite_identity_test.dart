import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/models/favorite_identity.dart';
import 'package:flutter_test/flutter_test.dart';

AudioTrack track({required int id, String? path, String title = 'Song'}) =>
    AudioTrack(
      id: id,
      title: title,
      artist: 'Artist',
      album: 'Album',
      uri: path == null ? 'content://media/$id' : 'file://$path',
      data: path,
      duration: 180000,
    );

void main() {
  test('legacy MediaStore IDs migrate to path keys', () {
    final result = reconcileFavorites(
      tracks: [track(id: 7, path: '/music/song.mp3')],
      legacyIds: {7},
      stableKeys: const {},
      keysAreAuthoritative: false,
    );

    expect(result.tracks.single.isFavorite, isTrue);
    expect(result.ids, {7});
    expect(result.keys, {'path:/music/song.mp3'});
  });

  test('path key survives a changed MediaStore ID', () {
    final key = favoriteKeyForTrack(track(id: 7, path: '/music/song.mp3'));
    final result = reconcileFavorites(
      tracks: [track(id: 91, path: '/music/song.mp3')],
      legacyIds: {7},
      stableKeys: {key},
      keysAreAuthoritative: true,
    );

    expect(result.tracks.single.isFavorite, isTrue);
    expect(result.ids, {91});
  });

  test('authoritative keys prevent a reused ID favoriting another track', () {
    final result = reconcileFavorites(
      tracks: [track(id: 7, path: '/music/other.mp3')],
      legacyIds: {7},
      stableKeys: {'path:/music/song.mp3'},
      keysAreAuthoritative: true,
    );

    expect(result.tracks.single.isFavorite, isFalse);
    expect(result.ids, isEmpty);
    expect(result.keys, {'path:/music/song.mp3'});
  });

  test('metadata fallback is deterministic when path is unavailable', () {
    expect(
      favoriteKeyForTrack(track(id: 1, title: ' SONG ')),
      favoriteKeyForTrack(track(id: 2, title: 'song')),
    );
  });
}

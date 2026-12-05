import 'audio_track.dart';

/// A filesystem path survives MediaStore ID changes caused by rescans.
/// Metadata is a fallback for tracks whose provider does not expose a path.
String favoriteKeyForTrack(AudioTrack track) {
  final path = track.data?.trim();
  if (path != null && path.isNotEmpty) {
    return 'path:${path.replaceAll('\\', '/')}';
  }

  String normalize(String value) => value.trim().toLowerCase();
  return 'meta:${normalize(track.title)}|${normalize(track.artist)}|'
      '${normalize(track.album ?? '')}|${track.duration}';
}

class FavoriteReconciliation {
  const FavoriteReconciliation({
    required this.tracks,
    required this.ids,
    required this.keys,
  });

  final List<AudioTrack> tracks;
  final Set<int> ids;
  final Set<String> keys;
}

/// Reattaches saved favorites to the current library and migrates legacy IDs.
/// Once stable keys exist, IDs are no longer trusted because MediaStore can
/// reuse them for a different file after a rescan.
FavoriteReconciliation reconcileFavorites({
  required List<AudioTrack> tracks,
  required Set<int> legacyIds,
  required Set<String> stableKeys,
  required bool keysAreAuthoritative,
}) {
  final ids = <int>{};
  // Keep keys for temporarily unavailable files so a partial MediaStore scan
  // does not silently drop their favorites. Explicit deletion removes a key.
  final keys = Set<String>.from(stableKeys);
  final marked = <AudioTrack>[];

  for (final track in tracks) {
    final key = favoriteKeyForTrack(track);
    final favorite = stableKeys.contains(key) ||
        (!keysAreAuthoritative && legacyIds.contains(track.id));
    if (favorite) {
      ids.add(track.id);
      keys.add(key);
    }
    marked.add(track.copyWith(isFavorite: favorite));
  }

  return FavoriteReconciliation(tracks: marked, ids: ids, keys: keys);
}

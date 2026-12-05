import '../models/audio_track.dart';

/// A conservative metadata-based duplicate candidate group.
///
/// This does not compare audio bytes. Tracks are grouped by normalized title
/// and artist, then split when the duration differs by more than the allowed
/// tolerance. The caller must present candidates for review before deletion.
class DuplicateTrackGroup {
  const DuplicateTrackGroup({required this.tracks});

  final List<AudioTrack> tracks;

  int get durationDifferenceMs {
    final durations = tracks.map((track) => track.duration).toList()..sort();
    return durations.last - durations.first;
  }

  bool get sameKnownSize {
    final sizes = tracks.map((track) => track.size).toSet();
    return sizes.length == 1 && !sizes.contains(null) && sizes.first! > 0;
  }
}

List<DuplicateTrackGroup> findDuplicateGroups(
  Iterable<AudioTrack> source, {
  int durationToleranceMs = 2000,
}) {
  final byMetadata = <String, List<AudioTrack>>{};
  final seenIds = <int>{};

  for (final track in source) {
    if (!seenIds.add(track.id) || track.duration <= 0) continue;
    final title = _normalizeMetadata(track.title);
    final artist = _normalizeMetadata(track.artist);
    if (title.isEmpty || artist.isEmpty || _isUnknown(artist)) continue;
    (byMetadata['$title\u0000$artist'] ??= <AudioTrack>[]).add(track);
  }

  final groups = <DuplicateTrackGroup>[];
  for (final tracks in byMetadata.values) {
    if (tracks.length < 2) continue;
    tracks.sort((a, b) {
      final byDuration = a.duration.compareTo(b.duration);
      return byDuration != 0 ? byDuration : a.id.compareTo(b.id);
    });

    var cluster = <AudioTrack>[];
    var clusterStart = 0;
    for (final track in tracks) {
      if (cluster.isNotEmpty &&
          track.duration - clusterStart > durationToleranceMs) {
        if (cluster.length > 1) {
          groups.add(DuplicateTrackGroup(tracks: cluster));
        }
        cluster = <AudioTrack>[];
      }
      if (cluster.isEmpty) clusterStart = track.duration;
      cluster.add(track);
    }
    if (cluster.length > 1) groups.add(DuplicateTrackGroup(tracks: cluster));
  }

  groups.sort((a, b) {
    final byCount = b.tracks.length.compareTo(a.tracks.length);
    if (byCount != 0) return byCount;
    final byArtist = a.tracks.first.artist.toLowerCase().compareTo(
          b.tracks.first.artist.toLowerCase(),
        );
    return byArtist != 0
        ? byArtist
        : a.tracks.first.title.toLowerCase().compareTo(
              b.tracks.first.title.toLowerCase(),
            );
  });
  return groups;
}

String _normalizeMetadata(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

bool _isUnknown(String value) =>
    value == 'unknown' ||
    value == 'unknown artist' ||
    value == 'неизвестный исполнитель';

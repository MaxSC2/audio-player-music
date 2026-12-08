import '../models/audio_track.dart';

/// Папка медиатеки и все её треки в исходном порядке.
class TrackFolder {
  const TrackFolder({
    required this.path,
    required this.name,
    required this.tracks,
  });

  /// Полный путь папки или «Без папки» для треков без пути.
  final String path;

  /// Короткое имя для заголовка.
  final String name;

  final List<AudioTrack> tracks;

  bool get isUnknown => path == unknownPath;

  static const String unknownPath = 'Без папки';
}

/// Возвращает родительскую папку файла.
///
/// `content://`-URI и обычные пути нормализуются одинаково: обратные слэши
/// заменяются на прямые. Если пути нет или он не содержит папки, вернётся
/// `null`.
String? folderPathOfTrack(AudioTrack track) {
  final raw = track.data?.trim();
  if (raw == null || raw.isEmpty) return null;
  final normalized = raw.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/');
  if (index <= 0) return null;
  return normalized.substring(0, index);
}

/// Короткое имя папки для показа пользователю.
String folderName(String path) {
  if (path == TrackFolder.unknownPath) return TrackFolder.unknownPath;
  final normalized = path.replaceAll('\\', '/');
  final parts = normalized.split('/').where((part) => part.isNotEmpty).toList();
  return parts.isEmpty ? path : parts.last;
}

/// Группирует треки по родительским папкам.
///
/// Порядок треков внутри папки сохраняется, папки сортируются по пути без
/// учёта регистра. Треки без пути попадают в «Без папки».
List<TrackFolder> groupTracksByFolder(Iterable<AudioTrack> tracks) {
  final grouped = <String, List<AudioTrack>>{};
  for (final track in tracks) {
    final path = folderPathOfTrack(track) ?? TrackFolder.unknownPath;
    (grouped[path] ??= <AudioTrack>[]).add(track);
  }
  final folders = grouped.entries
      .map(
        (entry) => TrackFolder(
          path: entry.key,
          name: folderName(entry.key),
          tracks: entry.value,
        ),
      )
      .toList(growable: false);
  folders.sort((left, right) {
    if (left.isUnknown != right.isUnknown) {
      return left.isUnknown ? 1 : -1;
    }
    return left.path.toLowerCase().compareTo(right.path.toLowerCase());
  });
  return folders;
}

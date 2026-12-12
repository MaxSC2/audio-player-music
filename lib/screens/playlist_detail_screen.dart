import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../features/mini_player/mini_player.dart';
import '../features/now_playing/now_playing_route.dart';
import '../models/audio_track.dart';
import '../models/custom_playlist.dart';
import '../providers/player_provider.dart';
import '../ui/theme.dart';
import '../widgets/cached_artwork.dart';
import '../widgets/playlist_picker_sheet.dart';
import '../widgets/track_tile.dart';

class PlaylistDetailScreen extends StatelessWidget {
  final String playlistId;

  const PlaylistDetailScreen({super.key, required this.playlistId});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final isSmart = playlistId.startsWith('smart_');

    CustomPlaylist? playlist;
    List<AudioTrack> tracks = [];

    if (isSmart) {
      if (playlistId == 'smart_added') {
        playlist = CustomPlaylist(
          id: 'smart_added',
          name: 'Недавно добавленные',
          trackIds: const [],
          createdAt: 0,
        );
        tracks = player.smartRecentlyAdded;
      } else if (playlistId == 'smart_played') {
        playlist = CustomPlaylist(
          id: 'smart_played',
          name: 'Недавно сыгранные',
          trackIds: const [],
          createdAt: 0,
        );
        tracks = player.smartRecentlyPlayed;
      } else if (playlistId == 'smart_most') {
        playlist = CustomPlaylist(
          id: 'smart_most',
          name: 'Часто прослушиваемые',
          trackIds: const [],
          createdAt: 0,
        );
        tracks = player.smartMostPlayed;
      } else if (playlistId == 'smart_top_week') {
        playlist = CustomPlaylist(
          id: 'smart_top_week',
          name: 'Топ недели',
          trackIds: const [],
          createdAt: 0,
        );
        tracks = player.smartTopWeek();
      } else if (playlistId == 'smart_fresh') {
        playlist = CustomPlaylist(
          id: 'smart_fresh',
          name: 'Свежее',
          trackIds: const [],
          createdAt: 0,
        );
        tracks = player.smartFresh();
      } else if (playlistId == 'smart_skipped') {
        playlist = CustomPlaylist(
          id: 'smart_skipped',
          name: 'Часто пропускаемые',
          trackIds: const [],
          createdAt: 0,
        );
        tracks = player.smartSkipped();
      } else if (playlistId == 'smart_deep_cuts') {
        playlist = CustomPlaylist(
          id: 'smart_deep_cuts',
          name: 'Неизведанное',
          trackIds: const [],
          createdAt: 0,
        );
        tracks = player.smartDeepCuts();
      }
    } else {
      final index = player.playlists.indexWhere((p) => p.id == playlistId);
      if (index >= 0) {
        playlist = player.playlists[index];
        tracks = player.tracksOfPlaylist(playlist);
      }
    }

    if (playlist == null) {
      return Scaffold(
        backgroundColor: AppTheme.background,
        appBar: AppBar(title: const Text('Плейлист')),
        body: Center(
          child: Text(
            'Плейлист не найден',
            style: TextStyle(color: AppTheme.textSecondary),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: Text(
          playlist.name,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        actions: isSmart
            ? [
                if (tracks.isNotEmpty)
                  IconButton(
                    icon: Icon(
                      Icons.playlist_play_rounded,
                      color: AppTheme.accentCyan,
                    ),
                    tooltip: 'Добавить в очередь',
                    onPressed: () async {
                      await player.addManyToQueueNext(tracks);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Добавлено в очередь: ${tracks.length}',
                          ),
                          duration: const Duration(seconds: 1),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                  ),
              ]
            : [
                if (tracks.isNotEmpty)
                  IconButton(
                    icon: Icon(
                      Icons.playlist_play_rounded,
                      color: AppTheme.accentCyan,
                    ),
                    tooltip: 'Добавить в очередь',
                    onPressed: () async {
                      await player.addManyToQueueNext(tracks);
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Добавлено в очередь: ${tracks.length}',
                          ),
                          duration: const Duration(seconds: 1),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                  ),
                IconButton(
                  icon: Icon(
                    Icons.playlist_add_rounded,
                    color: AppTheme.accentGreen,
                  ),
                  tooltip: 'Добавить треки',
                  onPressed: () => _addTracks(context, player, playlist!),
                ),
                PopupMenuButton<String>(
                  icon: Icon(
                    Icons.more_vert_rounded,
                    color: AppTheme.textSecondary,
                  ),
                  color: AppTheme.surfaceLight,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: AppTheme.cardBorder),
                  ),
                  onSelected: (value) async {
                    // B18: локальная non-null переменная вместо `playlist!`
                    // в асинхронном колбэке (плейлист мог удалиться).
                    final pl = playlist;
                    if (pl == null) return;
                    if (value == 'add') {
                      await _addTracks(context, player, pl);
                    } else if (value == 'rename') {
                      await _renamePlaylist(context, player, pl);
                    } else if (value == 'delete') {
                      final ok = await _confirmDelete(context);
                      if (ok == true && context.mounted) {
                        player.deletePlaylist(pl.id);
                        if (context.mounted) Navigator.pop(context);
                      }
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'add',
                      child: Row(
                        children: [
                          Icon(
                            Icons.playlist_add_rounded,
                            color: AppTheme.accentGreen,
                            size: 18,
                          ),
                          const SizedBox(width: 10),
                          const Text('Добавить треки'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'rename',
                      child: Row(
                        children: [
                          Icon(
                            Icons.edit_rounded,
                            color: AppTheme.accentCyan,
                            size: 18,
                          ),
                          const SizedBox(width: 10),
                          const Text('Переименовать'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(
                            Icons.delete_rounded,
                            color: AppTheme.accentPink,
                            size: 18,
                          ),
                          const SizedBox(width: 10),
                          const Text('Удалить плейлист'),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: MiniPlayer(
          onExpand: () => Navigator.of(context).push(nowPlayingRoute()),
        ),
      ),
      body: Column(
        children: [
          // Header
          Container(
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: AppTheme.cardGradient,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppTheme.cardBorder),
            ),
            child: Column(
              children: [
                tracks.isNotEmpty
                    ? ClipOval(
                        child: CachedArtwork(
                          trackId: tracks.first.id,
                          width: 72,
                          height: 72,
                          radius: 0,
                        ),
                      )
                    : Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: AppTheme.pinkPurpleGradient,
                        ),
                        child: const Icon(
                          Icons.queue_music_rounded,
                          color: Colors.white,
                          size: 36,
                        ),
                      ),
                const SizedBox(height: 12),
                Text(
                  playlist.name,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  '${tracks.length} ${_plural(tracks.length)}',
                  style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
                ),
                const SizedBox(height: 16),
                if (tracks.isNotEmpty)
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () {
                            player.playFromPlaylist(tracks, 0);
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text(
                            'Слушать',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            player.playShuffled(tracks);
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.textPrimary,
                            side: BorderSide(color: AppTheme.cardBorder),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.shuffle_rounded, size: 20),
                          label: const Text('Перемешать'),
                        ),
                      ),
                    ],
                  ),
                if (!isSmart) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => _addTracks(context, player, playlist!),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.accentCyan,
                        side: BorderSide(
                          color: AppTheme.accentCyan.withValues(alpha: 0.5),
                        ),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: const Icon(Icons.playlist_add_rounded),
                      label: Text(
                        tracks.isEmpty ? 'Добавить треки' : 'Добавить ещё',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),

          // Tracks
          Expanded(
            child: tracks.isEmpty
                ? Center(
                    child: Text(
                      'В плейлисте пока нет треков.\nДобавьте их кнопкой выше',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
                    ),
                  )
                : ListView.builder(
                    padding: EdgeInsets.only(
                      bottom: 16 + MediaQuery.viewPaddingOf(context).bottom,
                    ),
                    itemCount: tracks.length,
                    itemBuilder: (context, trackIndex) {
                      final track = tracks[trackIndex];
                      final isCurrent = player.currentTrack?.id == track.id;

                      final currentPlaylist = playlist;
                      return TrackTile(
                        track: track,
                        isPlaying: isCurrent && player.isPlaying,
                        isCurrent: isCurrent,
                        extraTrailing: (!isSmart && currentPlaylist != null)
                            ? IconButton(
                                icon: Icon(
                                  Icons.remove_circle_outline_rounded,
                                  color: AppTheme.textMuted,
                                  size: 20,
                                ),
                                tooltip: 'Убрать из плейлиста',
                                onPressed: () {
                                  player.removeFromPlaylist(
                                    currentPlaylist.id,
                                    track.id,
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        '«${track.title}» убран из плейлиста',
                                      ),
                                      duration: const Duration(seconds: 1),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                },
                              )
                            : null,
                        onTap: () {
                          player.playFromPlaylist(tracks, trackIndex);
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _addTracks(
    BuildContext context,
    PlayerProvider player,
    CustomPlaylist playlist,
  ) async {
    final picked = await TrackPickSheet.show(
      context,
      disabledIds: playlist.trackIds.toSet(),
      title: 'Добавить в «${playlist.name}»',
    );
    if (picked == null || picked.isEmpty || !context.mounted) return;

    final byId = <int, AudioTrack>{
      for (final track in player.visibleTracks) track.id: track,
    };
    final selected = <AudioTrack>[
      for (final id in picked)
        if (byId[id] != null) byId[id]!,
    ];
    final added = await player.addTracksToPlaylist(playlist.id, selected);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added == 0
              ? 'Эти треки уже есть в плейлисте'
              : 'Добавлено в «${playlist.name}»: $added',
        ),
        duration: const Duration(seconds: 1),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _renamePlaylist(
    BuildContext context,
    PlayerProvider player,
    CustomPlaylist playlist,
  ) async {
    final controller = TextEditingController(text: playlist.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.cardBorder),
        ),
        title: Text(
          'Переименовать плейлист',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: TextStyle(color: AppTheme.textPrimary),
          decoration: InputDecoration(
            filled: true,
            fillColor: AppTheme.surfaceLight,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Отмена',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(
              'Сохранить',
              style: TextStyle(
                color: AppTheme.accentLight,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name != null && name.isNotEmpty && context.mounted) {
      player.renamePlaylist(playlist.id, name);
    }
  }

  Future<bool?> _confirmDelete(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.cardBorder),
        ),
        title: Text(
          'Удалить плейлист?',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'Треки в библиотеке останутся, удалится только плейлист.',
          style: TextStyle(color: AppTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Отмена',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Удалить',
              style: TextStyle(color: AppTheme.accentPink),
            ),
          ),
        ],
      ),
    );
  }

  String _plural(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod10 == 1 && mod100 != 11) return 'трек';
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
      return 'трека';
    }
    return 'треков';
  }
}

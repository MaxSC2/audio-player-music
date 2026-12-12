import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../features/mini_player/mini_player.dart';
import '../features/now_playing/now_playing_route.dart';
import '../models/ignore_rule.dart';
import '../providers/player_provider.dart';
import '../ui/theme.dart';
import '../widgets/neon_snack.dart';
import '../widgets/track_tile.dart';

/// Экран просмотра треков выбранной папки с действиями «Слушать»,
/// «Перемешать», «В очередь» и «Скрыть папку».
class FolderDetailScreen extends StatelessWidget {
  final String folderPath;

  const FolderDetailScreen({super.key, required this.folderPath});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final tracks = player.tracksInFolder(folderPath);
    final parts = folderPath.split('/');
    final folderName = parts.isNotEmpty && parts.last.isNotEmpty
        ? parts.last
        : folderPath;

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: Text(
          folderName,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        actions: [
          if (tracks.isNotEmpty)
            IconButton(
              tooltip: 'Добавить в очередь',
              icon: Icon(
                Icons.playlist_play_rounded,
                color: AppTheme.accentCyan,
              ),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                await player.addManyToQueueNext(tracks);
                showNeonSnackOn(
                  messenger,
                  'Папка «$folderName» добавлена в очередь (${tracks.length})',
                  icon: Icons.playlist_play_rounded,
                  accent: AppTheme.accentCyan,
                );
              },
            ),
          IconButton(
            tooltip: 'Скрыть папку из плеера',
            icon: Icon(
              Icons.folder_off_rounded,
              color: AppTheme.accentAmber,
            ),
            onPressed: () => _confirmIgnoreFolder(
              context,
              player,
              folderName,
              tracks.length,
            ),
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
          Container(
            margin: const EdgeInsets.all(16),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: AppTheme.cardGradient,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppTheme.cardBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 54,
                      height: 54,
                      decoration: BoxDecoration(
                        gradient: AppTheme.cyanGreenGradient,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.folder_rounded,
                        color: Colors.white,
                        size: 30,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            folderName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 19,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            folderPath,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: AppTheme.textMuted,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${tracks.length} ${_pluralTracks(tracks.length)}',
                            style: TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (tracks.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () => player.playFromPlaylist(tracks, 0),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 13),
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
                          onPressed: () => player.playShuffled(tracks),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.textPrimary,
                            side: BorderSide(color: AppTheme.cardBorder),
                            padding: const EdgeInsets.symmetric(vertical: 13),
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
                ],
              ],
            ),
          ),
          Expanded(
            child: tracks.isEmpty
                ? Center(
                    child: Text(
                      'В этой папке нет видимых треков',
                      style: TextStyle(color: AppTheme.textMuted, fontSize: 14),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 16),
                    itemCount: tracks.length,
                    itemBuilder: (context, index) {
                      final track = tracks[index];
                      final isCurrent = player.currentTrack?.id == track.id;
                      return TrackTile(
                        track: track,
                        isPlaying: isCurrent && player.isPlaying,
                        isCurrent: isCurrent,
                        onTap: () => player.playFromPlaylist(tracks, index),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmIgnoreFolder(
    BuildContext context,
    PlayerProvider player,
    String label,
    int count,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.cardBorder),
        ),
        title: Text(
          'Скрыть папку «$label»?',
          style: TextStyle(color: AppTheme.textPrimary),
        ),
        content: Text(
          'Из библиотеки и очереди будут скрыты все треки этой папки ($count). '
          'Файлы останутся на устройстве. Вернуть можно в Настройках → Игнор-лист.',
          style: TextStyle(color: AppTheme.textMuted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(
              'Отмена',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dctx, true),
            child: const Text('Скрыть папку'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await player.addIgnoreRule(
      path: folderPath,
      type: IgnoreRuleType.folder,
      label: label,
      keepCurrentPlaying: true,
    );
    if (!context.mounted) return;
    Navigator.of(context).pop();
    showNeonSnackOn(
      messenger,
      'Папка «$label» скрыта из плеера',
      icon: Icons.folder_off_rounded,
      accent: AppTheme.accentAmber,
    );
  }

  String _pluralTracks(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod10 == 1 && mod100 != 11) return 'трек';
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
      return 'трека';
    }
    return 'треков';
  }
}

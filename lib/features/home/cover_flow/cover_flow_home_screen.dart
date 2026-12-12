import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../core/ui_style.dart';
import '../../../models/audio_track.dart';
import '../../../providers/player_provider.dart';
import '../../../ui/theme.dart';
import '../../../widgets/three_d_visualizer.dart';
import '../../../widgets/cover_flow_card.dart';
import '../../../widgets/cover_flow_carousel.dart';
import '../../../widgets/marquee_text.dart';
import '../../../widgets/queue_sheet.dart';
import '../../../widgets/seek_slider.dart';
import '../../../widgets/three_d_background.dart';
import '../../../widgets/track_actions_sheet.dart';
import '../../library/library_tabs.dart';
import '../../library/personal_dj_sheet.dart';
import 'cover_flow_player_sheet.dart';
import '../../settings/settings_screen.dart';
import '../../../core/debug_log.dart';

class CoverFlowHomeScreen extends StatefulWidget {
  const CoverFlowHomeScreen({super.key});

  @override
  State<CoverFlowHomeScreen> createState() => _CoverFlowHomeScreenState();
}

class _CoverFlowHomeScreenState extends State<CoverFlowHomeScreen> {
  PageController? _controller;
  int _lastSyncedKey = -1;
  bool _programmatic = false;

  int _targetIndex(PlayerProvider player) {
    final albums = player.albums;
    if (albums.isNotEmpty) {
      final album = player.currentTrack?.album;
      if (album == null) return 0;
      final i = albums.indexOf(album);
      return i < 0 ? 0 : i;
    }
    final id = player.currentTrack?.id;
    if (id == null) return 0;
    final i = player.visibleTracks.indexWhere((t) => t.id == id);
    return i < 0 ? 0 : i;
  }

  void _onPageChanged(int index) {
    // Свайп карусели — только просмотр. Воспроизведение — явный тап по карточке.
    // Раньше здесь был отложенный автозапуск: программные события страниц
    // протекали при быстрых переключениях и запускали «1-й трек альбома».
    if (_programmatic) {
      _programmatic = false;
    }
  }

  void _openLibrary() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: Colors.black.a * (0.45)),
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.92,
        child: Container(
          decoration: const BoxDecoration(
            color: Color(0xE60F101C),
            borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            border: Border(top: BorderSide(color: Colors.white10, width: 1)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 2),
                child: Text(
                  'Библиотека',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              const Expanded(child: LibraryTabs(threeD: true)),
              const SizedBox(height: 6),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final player = context.read<PlayerProvider>();
      await player.ensureNotificationPermission();
      if (!player.hasLibrary) player.requestPermission();
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _openFullPlayer(BuildContext context) {
    CoverFlowPlayerSheet.show(context);
  }

  @override
  Widget build(BuildContext context) {
    DebugLog.rebuild('CoverFlowHome');
    final player = context.read<PlayerProvider>();
    final view = context.select<
      PlayerProvider,
      ({
        AudioTrack? track,
        bool isPlaying,
        bool playingVisuals,
        bool shuffleMode,
        PlayerRepeatMode repeatMode,
        int dataEpoch,
        int libraryLen,
        bool isFav,
      })
    >((p) {
      final t = p.currentTrack;
      return (
        track: t,
        isPlaying: p.isPlaying,
        playingVisuals: p.playingVisuals,
        shuffleMode: p.shuffleMode,
        repeatMode: p.repeatMode,
        dataEpoch: p.dataEpoch,
        libraryLen: p.allTracks.length,
        isFav: t != null && p.isFavorite(t.id),
      );
    });
    final track = view.track;

    final albumEntries = player.albumEntries;
    final useAlbums = albumEntries.isNotEmpty;
    final tracks = player.visibleTracks;

    final targetIndex = _targetIndex(player);
    _controller ??= PageController(
      viewportFraction: 0.4,
      initialPage: targetIndex,
    );

    if (_lastSyncedKey != targetIndex) {
      _lastSyncedKey = targetIndex;
      _programmatic = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _controller == null) return;
        final c = _controller!;
        if (c.hasClients && (c.page ?? 0).round() != targetIndex) {
          c.animateToPage(
            targetIndex,
            duration: const Duration(milliseconds: 460),
            curve: Curves.easeOutCubic,
          );
        } else {
          _programmatic = false;
        }
      });
    }

    return Scaffold(
      backgroundColor: AppTheme.background,
      body: ThreeDBackground(
        child: SafeArea(
          child: Column(
            children: [
              _buildTopBar(),
              // Full-screen carousel with equalizer behind
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    if (tracks.isEmpty && !useAlbums) {
                      return Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircularProgressIndicator(color: AppTheme.accent),
                            const SizedBox(height: 16),
                            Text(
                              'Сканируем музыку...',
                              style: TextStyle(color: AppTheme.textSecondary),
                            ),
                            const SizedBox(height: 12),
                            TextButton.icon(
                              onPressed: () => context
                                  .read<PlayerProvider>()
                                  .requestPermission(),
                              icon: Icon(
                                Icons.folder_open_rounded,
                                color: AppTheme.accentLight,
                                size: 18,
                              ),
                              label: const Text('Запросить доступ'),
                            ),
                          ],
                        ),
                      );
                    }
                    final cardW = (constraints.maxWidth * 0.44)
                        .clamp(150.0, 210.0)
                        .toDouble();
                    final cardH = (cardW * 1.28)
                        .clamp(0.0, constraints.maxHeight - 12)
                        .toDouble();
                    final barsW = constraints.maxWidth;
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        IgnorePointer(
                          child: Center(
                            child: ThreeDVisualizer(
                              isPlaying: view.playingVisuals,
                              width: barsW,
                              height: constraints.maxHeight,
                              barCount: 19,
                            ),
                          ),
                        ),
                        CoverFlowCarousel(
                          itemCount: useAlbums
                              ? albumEntries.length
                              : tracks.length,
                          initialIndex: targetIndex,
                          controller: _controller,
                          cardWidth: cardW,
                          cardHeight: cardH,
                          onPageChanged: _onPageChanged,
                          itemBuilder: (context, index) {
                            final item = useAlbums
                                ? albumEntries[index].tracks.first
                                : tracks[index];
                            return CoverFlowCard(
                              track: item,
                              width: cardW,
                              height: cardH,
                              isCurrent: item.id == track?.id,
                              onTap: () {
                                if (useAlbums) {
                                  final albumTracks =
                                      albumEntries[index].tracks;
                                  if (albumTracks.isNotEmpty) {
                                    player.playFromPlaylist(albumTracks, 0);
                                  }
                                } else {
                                  player.playFromPlaylist(tracks, index);
                                }
                              },
                            );
                          },
                        ),
                      ],
                    );
                  },
                ),
              ),
              // Track info
              if (track != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 26),
                  child: GestureDetector(
                    onTap: () => _openFullPlayer(context),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              MarqueeText(
                                text: track.title,
                                style: TextStyle(
                                  color: AppTheme.textPrimary,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                track.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppTheme.textSecondary,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.keyboard_arrow_up_rounded,
                            color: AppTheme.textSecondary,
                          ),
                          onPressed: () => _openFullPlayer(context),
                          tooltip: 'Открыть плеер',
                        ),
                        IconButton(
                          icon: Icon(
                            view.isFav
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            color: view.isFav
                                ? AppTheme.accentPink
                                : AppTheme.textSecondary,
                          ),
                          onPressed: player.toggleFavoriteCurrent,
                          tooltip: 'В избранное',
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.more_vert_rounded,
                            color: AppTheme.textSecondary,
                          ),
                          onPressed: () => TrackActionsSheet.show(context, track),
                          tooltip: 'Действия с треком',
                        ),
                      ],
                    ),
                  ),
                ),
              // Progress (B8: единый SeekSlider)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 26),
                child: SeekSlider(
                  player: player,
                  activeColor: AppTheme.accent,
                  inactiveColor: AppTheme.surfaceLight,
                  thumbColor: AppTheme.accentLight,
                  thumbRadius: 7,
                  trackHeight: 4,
                  overlayOpacity: 0.15,
                  timeColor: AppTheme.textMuted,
                  timeFontSize: 11,
                  showRemaining: true,
                ),
              ),
              // Controls
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.shuffle_rounded),
                      color: view.shuffleMode
                          ? AppTheme.accentCyan
                          : AppTheme.textSecondary,
                      iconSize: 26,
                      onPressed: player.toggleShuffle,
                      tooltip: 'Перемешать',
                    ),
                    const SizedBox(width: 18),
                    IconButton(
                      icon: Icon(
                        Icons.skip_previous_rounded,
                        color: AppTheme.textPrimary,
                      ),
                      iconSize: 42,
                      onPressed: player.previous,
                      tooltip: 'Предыдущий',
                    ),
                    const SizedBox(width: 14),
                    IconButton(
                      icon: Icon(
                        view.isPlaying
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_filled_rounded,
                        color: AppTheme.accentLight,
                      ),
                      iconSize: 70,
                      onPressed: player.togglePlay,
                      tooltip: view.isPlaying ? 'Пауза' : 'Играть',
                    ),
                    const SizedBox(width: 14),
                    IconButton(
                      icon: Icon(
                        Icons.skip_next_rounded,
                        color: AppTheme.textPrimary,
                      ),
                      iconSize: 42,
                      onPressed: player.next,
                      tooltip: 'Следующий',
                    ),
                    const SizedBox(width: 18),
                    IconButton(
                      icon: Icon(
                        view.repeatMode == PlayerRepeatMode.one
                            ? Icons.repeat_one_rounded
                            : Icons.repeat_rounded,
                        color: view.repeatMode != PlayerRepeatMode.off
                            ? AppTheme.accentCyan
                            : AppTheme.textSecondary,
                      ),
                      iconSize: 26,
                      onPressed: player.toggleRepeat,
                      tooltip: 'Повтор',
                    ),
                  ],
                ),
              ),
              // Bottom actions: Personal DJ + Library
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  GestureDetector(
                    onTap: () {
                      showModalBottomSheet(
                        context: context,
                        backgroundColor: AppTheme.surface,
                        isScrollControlled: true,
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(24),
                          ),
                        ),
                        builder: (_) => const PersonalDJSheet(),
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.accent.withValues(
                          alpha: AppTheme.accent.a * (0.18),
                        ),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: AppTheme.accent.withValues(
                            alpha: AppTheme.accent.a * (0.4),
                          ),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            color: AppTheme.accentLight,
                            size: 19,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Personal DJ',
                            style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  GestureDetector(
                    onTap: _openLibrary,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(
                          alpha: Colors.white.a * (0.07),
                        ),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: Colors.white10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.list_rounded,
                            color: AppTheme.textSecondary,
                            size: 19,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Библиотека',
                            style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 4, 0),
      child: Row(
        children: [
          ShaderMask(
            shaderCallback: (bounds) =>
                AppTheme.primaryGradient.createShader(bounds),
            child: const Text(
              'Cover Flow',
              style: TextStyle(
                color: Colors.white,
                fontSize: 21,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.3,
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            icon: Icon(
              Icons.queue_music_rounded,
              color: AppTheme.textSecondary,
            ),
            onPressed: () {
              showModalBottomSheet<void>(
                context: context,
                backgroundColor: AppTheme.surface,
                isScrollControlled: true,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                ),
                builder: (_) => const QueueSheet(),
              );
            },
            tooltip: 'Очередь',
          ),
          IconButton(
            icon: Icon(
              Icons.view_agenda_outlined,
              color: AppTheme.textSecondary,
            ),
            onPressed: () => context.read<UiStyleController>().setStyle(
              PlayerUIStyle.simple,
            ),
            tooltip: 'Простой интерфейс',
          ),
          IconButton(
            icon: Icon(Icons.settings_rounded, color: AppTheme.textSecondary),
            onPressed: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
            },
            tooltip: 'Настройки',
          ),
        ],
      ),
    );
  }
}

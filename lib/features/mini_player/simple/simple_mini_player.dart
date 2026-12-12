import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../../models/audio_track.dart';
import '../../../providers/player_provider.dart';
import '../../../ui/theme.dart';
import '../../../widgets/animated_waveform.dart';
import '../../../widgets/cached_artwork.dart';
import '../../../core/debug_log.dart';

class SimpleMiniPlayer extends StatelessWidget {
  final VoidCallback onExpand;

  const SimpleMiniPlayer({super.key, required this.onExpand});

  @override
  Widget build(BuildContext context) {
    DebugLog.rebuild('SimpleMini');
    // read() — объект провайдера неизменен, подписки не создаёт: методы и
    // positionTick читаем напрямую. Реактивные поля — через select, чтобы
    // уведомления (громкость/♥/жанры) не перестраивали весь мини-плеер.
    final player = context.read<PlayerProvider>();
    final track = context.select<PlayerProvider, AudioTrack?>(
      (p) => p.currentTrack,
    );
    final isPlaying = context.select<PlayerProvider, bool>(
      (p) => p.isPlaying,
    );

    if (track == null) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Container(
        decoration: BoxDecoration(
          gradient: AppTheme.miniPlayerGradient,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppTheme.cardBorder, width: 0.8),
          boxShadow: [
            BoxShadow(
              color: AppTheme.accent.withValues(
                alpha: AppTheme.accent.a * (0.15),
              ),
              blurRadius: 20,
              spreadRadius: 2,
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: GestureDetector(
            onHorizontalDragEnd: (details) {
              final v = details.primaryVelocity ?? 0;
              if (v <= -320) {
                HapticFeedback.lightImpact();
                unawaited(player.next());
              } else if (v >= 320) {
                HapticFeedback.lightImpact();
                unawaited(player.previous(restartCurrent: false));
              }
            },
            child: InkWell(
              onTap: onExpand,
              borderRadius: BorderRadius.circular(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      // Mini Album Art
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          gradient: AppTheme.pinkPurpleGradient,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: CachedArtwork(
                          trackId: track.id,
                          width: 44,
                          height: 44,
                          radius: 12,
                        ),
                      ),
                      const SizedBox(width: 12),

                      // Track Info
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              style: TextStyle(
                                color: AppTheme.textPrimary,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              track.artist,
                              style: TextStyle(
                                color: AppTheme.textSecondary,
                                fontSize: 12,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),

                      // Animated Waveform (playing indicator)
                      AnimatedWaveform(
                        isPlaying: player.playingVisuals,
                        barCount: 4,
                        height: 20,
                        width: 24,
                      ),
                      const SizedBox(width: 10),

                      // Play/Pause Button
                      InkWell(
                        onTap: player.togglePlay,
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: AppTheme.primaryGradient,
                          ),
                          child: Icon(
                            isPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 26,
                          ),
                        ),
                      ),

                      // Next Button
                      InkWell(
                        onTap: player.next,
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppTheme.surfaceLight,
                            border: Border.all(
                              color: AppTheme.cardBorder,
                              width: 0.8,
                            ),
                          ),
                          child: Icon(
                            Icons.skip_next_rounded,
                            color: AppTheme.textPrimary,
                            size: 22,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Progress Line
                AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  height: 3,
                  margin: const EdgeInsets.only(top: 2),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        AppTheme.accent.withValues(
                          alpha: AppTheme.accent.a * (0.1),
                        ),
                        AppTheme.accentCyan.withValues(
                          alpha: AppTheme.accentCyan.a * (0.1),
                        ),
                      ],
                    ),
                  ),
                  child: ValueListenableBuilder<Duration>(
                    valueListenable: player.positionTick,
                    builder: (_, pos, __) {
                      final durMs = player.duration.inMilliseconds;
                      final frac = durMs > 0
                          ? (pos.inMilliseconds / durMs)
                              .clamp(0.0, 1.0)
                              .toDouble()
                          : 0.0;
                      return FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: frac,
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: AppTheme.primaryGradient,
                            borderRadius: const BorderRadius.only(
                              bottomLeft: Radius.circular(20),
                              bottomRight: Radius.circular(20),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
            ),
          ),
        ),
      ),
    );
  }
}

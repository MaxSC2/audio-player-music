import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../models/audio_track.dart';
import '../../../providers/player_provider.dart';
import '../../../widgets/cached_artwork.dart';
import '../../../widgets/marquee_text.dart';
import '../../now_playing/cinematic/cinematic_player_body.dart';
import '../../../core/debug_log.dart';

/// Компактный cinematic-мини: арт, название, play/pause, next + свайп треков.
class CinematicMiniPlayer extends StatefulWidget {
  final VoidCallback onExpand;

  const CinematicMiniPlayer({super.key, required this.onExpand});

  @override
  State<CinematicMiniPlayer> createState() => _CinematicMiniPlayerState();
}

class _CinematicMiniPlayerState extends State<CinematicMiniPlayer> {
  double _dragDx = 0;

  @override
  Widget build(BuildContext context) {
    DebugLog.rebuild('CinematicMini');
    final player = context.read<PlayerProvider>();
    final track = context.select<PlayerProvider, AudioTrack?>(
      (p) => p.currentTrack,
    );
    final isPlaying = context.select<PlayerProvider, bool>(
      (p) => p.isPlaying,
    );
    if (track == null) return const SizedBox.shrink();

    final accent = cinematicAccent(context, track.id);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: GestureDetector(
        onTap: widget.onExpand,
        onHorizontalDragUpdate: (details) {
          setState(() {
            _dragDx = (_dragDx + details.delta.dx).clamp(-42.0, 42.0);
          });
        },
        onHorizontalDragEnd: (details) {
          final v = details.primaryVelocity ?? 0;
          final goNext = _dragDx <= -26 || v <= -320;
          final goPrev = _dragDx >= 26 || v >= 320;
          setState(() => _dragDx = 0);
          if (!goNext && !goPrev) return;
          HapticFeedback.lightImpact();
          if (goNext) {
            unawaited(player.next());
          } else {
            unawaited(player.previous(restartCurrent: false));
          }
        },
        onHorizontalDragCancel: () => setState(() => _dragDx = 0),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(_dragDx * 0.4, 0, 0),
          height: 62,
          decoration: BoxDecoration(
            color: const Color(0xE60D0D11),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: accent.withValues(alpha: 0.38)),
            boxShadow: [
              BoxShadow(
                color: accent.withValues(alpha: 0.16),
                blurRadius: 16,
                spreadRadius: -2,
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Stack(
              children: [
                Row(
                  children: [
                    const SizedBox(width: 8),
                    CachedArtwork(
                      trackId: track.id,
                      width: 46,
                      height: 46,
                      radius: 12,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          MarqueeText(
                            text: track.title,
                            style: const TextStyle(
                              color: CinematicTheme.text,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            track.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: CinematicTheme.textDim,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: isPlaying ? 'Пауза' : 'Воспроизвести',
                      onPressed: player.togglePlay,
                      icon: Icon(
                        isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: CinematicTheme.text,
                        size: 28,
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Следующий',
                      onPressed: player.next,
                      icon: const Icon(
                        Icons.skip_next_rounded,
                        color: CinematicTheme.textSoft,
                        size: 23,
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ValueListenableBuilder<Duration>(
                    valueListenable: player.positionTick,
                    builder: (_, pos, __) {
                      final durMs = player.duration.inMilliseconds;
                      final frac = durMs > 0
                          ? (pos.inMilliseconds / durMs)
                              .clamp(0.0, 1.0)
                              .toDouble()
                          : 0.0;
                      return LinearProgressIndicator(
                        value: frac,
                        minHeight: 2,
                        backgroundColor: Colors.transparent,
                        valueColor: AlwaysStoppedAnimation<Color>(accent),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

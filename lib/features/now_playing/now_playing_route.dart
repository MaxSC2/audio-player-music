import 'package:flutter/material.dart';

import 'now_playing_screen.dart';

/// Маршрут полноэкранного плеера.
///
/// Страница не появляется как обычный новый экран: она вырастает из области
/// мини-плеера — снизу, с лёгким увеличением и скруглением. При закрытии
/// анимация проигрывается в обратную сторону, и плеер складывается обратно
/// к мини-плееру.
Route<void> nowPlayingRoute() {
  return PageRouteBuilder<void>(
    settings: const RouteSettings(name: 'NowPlaying'),
    transitionDuration: const Duration(milliseconds: 340),
    reverseTransitionDuration: const Duration(milliseconds: 280),
    pageBuilder: (_, __, ___) => const NowPlayingScreen(),
    transitionsBuilder: (_, animation, __, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      final scale = Tween<double>(begin: 0.90, end: 1).animate(curved);
      final slide = Tween<Offset>(
        begin: const Offset(0, 0.09),
        end: Offset.zero,
      ).animate(curved);
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: slide,
          child: ScaleTransition(
            scale: scale,
            alignment: Alignment.bottomCenter,
            child: AnimatedBuilder(
              animation: curved,
              builder: (context, inner) => ClipRRect(
                borderRadius: BorderRadius.circular(26 * (1 - curved.value)),
                child: inner,
              ),
              child: child,
            ),
          ),
        ),
      );
    },
  );
}

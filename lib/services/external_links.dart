import 'package:url_launcher/url_launcher.dart';

import '../models/audio_track.dart';

/// Безопасные переходы во внешние приложения.
///
/// YouTube открывается только как поиск: приложение не извлекает аудио,
/// не скачивает видео и не пытается играть его внутри плеера.
class ExternalLinks {
  const ExternalLinks._();

  /// Ссылка на поиск YouTube по исполнителю и названию.
  static Uri youtubeSearchUri(AudioTrack track) {
    final parts = <String>[
      if (track.artist.trim().isNotEmpty &&
          track.artist.trim().toLowerCase() != 'unknown artist' &&
          track.artist.trim().toLowerCase() != 'stream')
        track.artist.trim(),
      if (track.title.trim().isNotEmpty) track.title.trim(),
    ];
    final query = parts.isEmpty ? track.title.trim() : parts.join(' ');
    return Uri.https('www.youtube.com', '/results', {
      'search_query': query,
    });
  }

  /// Открывает YouTube (приложение или браузер). Возвращает `false`,
  /// если Android не смог обработать ссылку.
  static Future<bool> openYouTubeSearch(AudioTrack track) async {
    try {
      return await launchUrl(
        youtubeSearchUri(track),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      return false;
    }
  }

  /// Для потоков разрешаем только HTTPS: HTTP-радио отключено осознанно,
  /// чтобы не включать cleartext-трафик для всего приложения.
  static bool isSecureStreamUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        uri.scheme.toLowerCase() == 'https' &&
        uri.host.isNotEmpty;
  }
}

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../core/debug_log.dart';
import '../models/audio_track.dart';

/// SHA-256 содержимого трека.
///
/// Для обычного файла читаем путь напрямую. Если путь недоступен (scoped
/// storage/content URI), просим нативную часть прочитать поток через
/// ContentResolver. Ошибка чтения возвращает null и не роняет скан.
class MediaHashService {
  const MediaHashService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('neonwave/media_tools');

  final MethodChannel _channel;

  Future<String?> hashTrack(AudioTrack track) async {
    final path = track.data?.trim();
    if (path != null && path.isNotEmpty) {
      try {
        final file = File(path);
        if (await file.exists()) {
          final digest = await sha256.bind(file.openRead()).first;
          return digest.toString();
        }
      } catch (e, st) {
        DebugLog.log('hash: не удалось прочитать $path', e, st);
      }
    }

    final uri = track.uri.trim();
    if (uri.startsWith('content://')) {
      try {
        return await _channel.invokeMethod<String>('hashUri', {'uri': uri});
      } catch (e, st) {
        DebugLog.log('hash: нативное чтение URI не удалось', e, st);
      }
    }
    return null;
  }
}

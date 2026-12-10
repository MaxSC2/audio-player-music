import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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

  /// Размер одного блока для быстрой проверки.
  static const int quickBlockBytes = 64 * 1024;

  /// Быстрый отпечаток по началу, середине и концу файла.
  ///
  /// Нужен только для отсева: если отпечатки различаются, файлы точно не
  /// идентичны. Совпадение отпечатков не доказывает копию — такие файлы
  /// затем проверяются полным SHA-256. Для `content://` без прямого пути
  /// возвращает `null`, и файл идёт на полную проверку.
  Future<String?> quickSignature(AudioTrack track) async {
    final path = track.data?.trim();
    if (path == null || path.isEmpty) return null;
    RandomAccessFile? file;
    try {
      final source = File(path);
      if (!await source.exists()) return null;
      final length = await source.length();
      if (length <= 0) return null;
      file = await source.open();
      final positions = <int>{
        0,
        if (length > quickBlockBytes) length - quickBlockBytes,
        if (length > quickBlockBytes * 2) (length - quickBlockBytes) ~/ 2,
      };
      final bytes = BytesBuilder(copy: false);
      final lengthBytes = ByteData(8)..setUint64(0, length);
      bytes.add(lengthBytes.buffer.asUint8List());
      for (final position in positions) {
        await file.setPosition(position);
        bytes.add(await file.read(quickBlockBytes));
      }
      return sha256.convert(bytes.takeBytes()).toString();
    } catch (e, st) {
      DebugLog.log('quick hash: не удалось прочитать ${track.data}', e, st);
      return null;
    } finally {
      await file?.close();
    }
  }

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
        // Если MediaStore отдал устаревший URI, ContentResolver может
        // открывать поток бесконечно. Ограничиваем ожидание, чтобы скан
        // не зависал навсегда и кнопки не оставались заблокированными.
        return await _channel
            .invokeMethod<String>('hashUri', {'uri': uri})
            .timeout(const Duration(seconds: 60));
      } catch (e, st) {
        DebugLog.log('hash: нативное чтение URI не удалось', e, st);
      }
    }
    return null;
  }
}

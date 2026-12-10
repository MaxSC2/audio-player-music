import 'dart:async';

import 'package:flutter/services.dart';

import '../models/audio_track.dart';

class AcousticFingerprintResult {
  const AcousticFingerprintResult({
    required this.fingerprint,
    required this.durationMs,
    required this.decodedMs,
    required this.sampleRate,
  });

  final String fingerprint;
  final int durationMs;
  final int decodedMs;
  final int sampleRate;
}

class AcousticFingerprintException implements Exception {
  const AcousticFingerprintException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AcousticCancelledException implements Exception {
  const AcousticCancelledException();
}

/// Состояние native-движка для экрана дублей и диагностики.
class AcousticEngineDiagnostics {
  const AcousticEngineDiagnostics({
    required this.available,
    this.version,
    this.error,
    this.abis,
    this.nativeLibraryDir,
    this.libraryPresent,
    this.extractNativeLibs,
  });

  factory AcousticEngineDiagnostics.fromMap(Map<String, dynamic> map) {
    return AcousticEngineDiagnostics(
      available: map['available'] == true,
      version: map['version']?.toString(),
      error: map['error']?.toString(),
      abis: map['abis']?.toString(),
      nativeLibraryDir: map['nativeLibraryDir']?.toString(),
      libraryPresent: map['libraryPresent'] as bool?,
      extractNativeLibs: map['extractNativeLibs'] as bool?,
    );
  }

  final bool available;
  final String? version;
  final String? error;
  final String? abis;
  final String? nativeLibraryDir;
  final bool? libraryPresent;
  final bool? extractNativeLibs;
}

/// Мост к Kotlin-декодеру и Rust-движку отпечатков.
///
/// На не-Android платформах канал отсутствует: [isAvailable] вернёт false,
/// а сканирование просто не запустится.
class AcousticFingerprintService {
  const AcousticFingerprintService();

  static const MethodChannel _channel = MethodChannel('neonwave/acoustic');

  /// Вызывается, когда пользователь нажал «Остановить» в уведомлении.
  static void Function()? onCancelRequested;

  static bool _handlerInstalled = false;

  static void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'cancelRequested') {
        onCancelRequested?.call();
      }
    });
  }

  static const int defaultMaxSeconds = 90;
  static const double defaultThreshold = 0.78;
  static const int defaultMaxShift = 16;

  /// Включает foreground-режим, чтобы Android не замораживал скан при
  /// свёрнутом приложении. Возвращает `false`, если сервис недоступен —
  /// тогда скан всё равно работает, но только на переднем плане.
  ///
  /// Один и тот же сервис используется и для акустического скана, и для
  /// проверки SHA-256; [title] задаёт заголовок уведомления.
  Future<bool> startForegroundScan(
    int total, {
    String title = 'Сканирование медиатеки',
  }) async {
    _installHandler();
    try {
      return await _channel.invokeMethod<bool>(
            'startForegroundScan',
            <String, Object>{'total': total, 'title': title},
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> updateForegroundScan({
    required int checked,
    required int total,
    String? title,
  }) async {
    try {
      await _channel.invokeMethod<void>(
        'updateForegroundScan',
        <String, Object>{
          'checked': checked,
          'total': total,
          if (title != null) 'title': title,
        },
      );
    } catch (_) {
      // Прогресс в уведомлении — не критичная часть скана.
    }
  }

  Future<void> stopForegroundScan() async {
    try {
      await _channel.invokeMethod<void>('stopForegroundScan');
    } catch (_) {
      // Сервис мог уже остановиться вместе с процессом.
    }
  }

  Future<bool> isAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Возвращает подробности загрузки `libneonwave_fp.so`: точную ошибку,
  /// ABI и наличие файла в каталоге native-библиотек.
  Future<AcousticEngineDiagnostics> diagnostics({bool retry = false}) async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>(
        'diagnostics',
        <String, Object>{'retry': retry},
      );
      return AcousticEngineDiagnostics.fromMap(
        map ?? const <String, dynamic>{},
      );
    } on MissingPluginException {
      return const AcousticEngineDiagnostics(
        available: false,
        error: 'Канал neonwave/acoustic не зарегистрирован',
      );
    } on PlatformException catch (error) {
      return AcousticEngineDiagnostics(
        available: false,
        error: '${error.code}: ${error.message ?? 'ошибка канала'}',
      );
    } catch (error) {
      return AcousticEngineDiagnostics(
        available: false,
        error: error.toString(),
      );
    }
  }

  Future<String?> version() async {
    try {
      return await _channel.invokeMethod<String>('version');
    } catch (_) {
      return null;
    }
  }

  Future<AcousticFingerprintResult> fingerprint(
    AudioTrack track, {
    int maxSeconds = defaultMaxSeconds,
  }) async {
    final data = track.data?.trim();
    final source = data != null && data.isNotEmpty ? data : track.uri.trim();
    if (source.isEmpty) {
      throw const AcousticFingerprintException('У трека нет пути к файлу');
    }

    try {
      // Декодирование 90 секунд аудио на слабом устройстве может занять
      // заметное время, но не должно длиться бесконечно: иначе скан
      // навсегда остаётся активным и блокирует кнопки.
      final response = await _channel
          .invokeMapMethod<String, dynamic>(
            'fingerprint',
            <String, Object>{
              'path': source,
              'uri': track.uri.trim(),
              'maxSeconds': maxSeconds,
            },
          )
          .timeout(const Duration(seconds: 120));
      final fingerprint = response?['fingerprint']?.toString().trim() ?? '';
      if (fingerprint.isEmpty) {
        throw const AcousticFingerprintException('Пустой отпечаток');
      }
      return AcousticFingerprintResult(
        fingerprint: fingerprint,
        durationMs: (response?['durationMs'] as num?)?.toInt() ?? 0,
        decodedMs: (response?['decodedMs'] as num?)?.toInt() ?? 0,
        sampleRate: (response?['sampleRate'] as num?)?.toInt() ?? 0,
      );
    } on PlatformException catch (error) {
      if (error.code == 'cancelled') {
        throw const AcousticCancelledException();
      }
      throw AcousticFingerprintException(
        error.message ?? 'Не удалось прочитать аудио',
      );
    }
  }

  Future<List<int>> group({
    required List<String> fingerprints,
    required List<int> durationsMs,
    double threshold = defaultThreshold,
    int maxShift = defaultMaxShift,
  }) async {
    if (fingerprints.isEmpty) return const <int>[];
    try {
      final labels = await _channel.invokeListMethod<int>(
        'group',
        <String, Object>{
          'fingerprints': fingerprints.join('\n'),
          'durations': durationsMs.join(','),
          'threshold': threshold,
          'maxShift': maxShift,
        },
      );
      return labels ?? const <int>[];
    } on PlatformException catch (error) {
      throw AcousticFingerprintException(
        error.message ?? 'Не удалось сравнить отпечатки',
      );
    }
  }

  Future<double> similarity(String left, String right) async {
    if (left.isEmpty || right.isEmpty) return 0;
    try {
      final score = await _channel.invokeMethod<double>(
        'similarity',
        <String, Object>{'left': left, 'right': right},
      );
      return (score ?? 0).clamp(0.0, 1.0);
    } catch (_) {
      return 0;
    }
  }

  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } catch (_) {
      // Отмена — не критичная операция: скан всё равно завершится сам.
    }
  }
}

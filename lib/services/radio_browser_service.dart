import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/radio_station.dart';

/// Ошибка каталога: все зеркала Radio Browser недоступны или ответили
/// некорректно. Экран радио показывает её вместе с кнопкой «Повторить».
class RadioCatalogException implements Exception {
  final String message;
  const RadioCatalogException(this.message);

  @override
  String toString() => message;
}

/// Клиент открытого каталога Radio Browser.
///
/// Каталог бесплатный и не требует API-ключа. Зеркала опрашиваются по
/// очереди: если первое недоступно, пробуем следующее. Наружу отдаются
/// только HTTPS-станции — HTTP-потоки в приложении отключены.
class RadioBrowserService {
  RadioBrowserService({
    http.Client? client,
    List<String>? mirrors,
    Duration timeout = const Duration(seconds: 7),
  })  : _client = client ?? http.Client(),
        _mirrors = mirrors ?? defaultMirrors,
        _timeout = timeout;

  static const defaultMirrors = <String>[
    'https://de1.api.radio-browser.info',
    'https://nl1.api.radio-browser.info',
    'https://at1.api.radio-browser.info',
    'https://fi1.api.radio-browser.info',
  ];

  final http.Client _client;
  final List<String> _mirrors;
  final Duration _timeout;

  Future<List<RadioStation>> popular({int limit = 60}) {
    return search(limit: limit);
  }

  Future<List<RadioStation>> search({
    String query = '',
    String? tag,
    int limit = 60,
  }) async {
    final parameters = <String, String>{
      'limit': limit.clamp(1, 100).toString(),
      'hidebroken': 'true',
      'order': 'clickcount',
      'reverse': 'true',
    };
    final cleanQuery = query.trim();
    if (cleanQuery.isNotEmpty) parameters['name'] = cleanQuery;
    final cleanTag = tag?.trim() ?? '';
    if (cleanTag.isNotEmpty) parameters['tag'] = cleanTag;

    Object? lastError;
    for (final mirror in _mirrors) {
      try {
        final base = Uri.parse(mirror);
        final uri = base.replace(
          path:
              '${base.path.replaceFirst(RegExp(r'/$'), '')}/json/stations/search',
          queryParameters: parameters,
        );
        final response = await _client.get(
          uri,
          headers: const <String, String>{
            'Accept': 'application/json',
            'User-Agent': 'NeonWave/1.1 (Android)',
          },
        ).timeout(_timeout);
        if (response.statusCode < 200 || response.statusCode >= 300) {
          lastError = 'HTTP ${response.statusCode}';
          continue;
        }
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is! List) {
          lastError = 'неожиданный формат ответа';
          continue;
        }
        final stations = <RadioStation>[];
        final seenUrls = <String>{};
        for (final item in decoded) {
          if (item is! Map) continue;
          final station = RadioStation.fromRadioBrowser(
            Map<String, dynamic>.from(item),
          );
          if (station == null) continue;
          if (!seenUrls.add(station.url)) continue;
          stations.add(station);
        }
        return stations;
      } catch (error) {
        lastError = error;
      }
    }
    throw RadioCatalogException(
      'Каталог радио сейчас недоступен'
      '${lastError == null ? '' : ' ($lastError)'}. '
      'Избранные станции и ручная ссылка работают без каталога.',
    );
  }

  void dispose() {
    _client.close();
  }
}

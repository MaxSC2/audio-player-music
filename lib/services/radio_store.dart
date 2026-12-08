import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/radio_station.dart';

/// Локальное хранилище избранных станций и последнего каталога.
///
/// Каталог кэшируется, чтобы список открывался даже без сети. Избранное
/// хранится отдельно и не зависит от доступности Radio Browser.
class RadioStore {
  static const _favoritesKey = 'radio_favorites_v1';
  static const _catalogKey = 'radio_catalog_cache_v1';

  Future<List<RadioStation>> loadFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    return _decode(prefs.getString(_favoritesKey));
  }

  Future<void> saveFavorites(List<RadioStation> stations) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _favoritesKey,
      jsonEncode(stations.map((station) => station.toJson()).toList()),
    );
  }

  Future<List<RadioStation>> loadCatalog() async {
    final prefs = await SharedPreferences.getInstance();
    return _decode(prefs.getString(_catalogKey));
  }

  Future<void> saveCatalog(List<RadioStation> stations) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _catalogKey,
      jsonEncode(
        stations.take(80).map((station) => station.toJson()).toList(),
      ),
    );
  }

  List<RadioStation> _decode(String? raw) {
    if (raw == null || raw.isEmpty) return const <RadioStation>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <RadioStation>[];
      final stations = <RadioStation>[];
      final seen = <String>{};
      for (final item in decoded) {
        if (item is! Map) continue;
        try {
          final station = RadioStation.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (seen.add(station.url)) stations.add(station);
        } on FormatException {
          // Старая HTTP-запись: молча пропускаем.
        }
      }
      return stations;
    } catch (_) {
      return const <RadioStation>[];
    }
  }
}

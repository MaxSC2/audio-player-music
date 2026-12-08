/// Интернет-радиостанция из каталога Radio Browser или добавленная вручную.
///
/// Приложение поддерживает только HTTPS-потоки: HTTP-радио требует
/// cleartext-трафика для всего приложения и поэтому сознательно отключено.
class RadioStation {
  final String id;
  final String name;
  final String url;
  final String? favicon;
  final List<String> tags;
  final String? country;
  final String? codec;
  final int bitrate;
  final String? homepage;
  final bool lastCheckOk;
  final bool isLocal;

  const RadioStation({
    required this.id,
    required this.name,
    required this.url,
    this.favicon,
    this.tags = const <String>[],
    this.country,
    this.codec,
    this.bitrate = 0,
    this.homepage,
    this.lastCheckOk = true,
    this.isLocal = false,
  });

  /// Разбирает ответ Radio Browser. Возвращает `null` для не-HTTPS станций,
  /// чтобы они не попадали в каталог и избранное.
  static RadioStation? fromRadioBrowser(Map<String, dynamic> json) {
    final resolved = _text(json['url_resolved']).isNotEmpty
        ? _text(json['url_resolved'])
        : _text(json['url']);
    if (!isSecureUrl(resolved)) return null;
    final uuid = _text(json['stationuuid']);
    final name = _text(json['name']);
    if (name.isEmpty) return null;
    return RadioStation(
      id: uuid.isEmpty ? resolved : uuid,
      name: name,
      url: resolved,
      favicon: _secureOptional(json['favicon']),
      tags: _parseTags(json['tags']),
      country: _optional(json['country']),
      codec: _optional(json['codec']),
      bitrate: _intValue(json['bitrate']),
      homepage: _secureOptional(json['homepage']),
      lastCheckOk: _boolValue(json['lastcheckok'], fallback: true),
    );
  }

  static RadioStation? local({required String name, required String url}) {
    if (!isSecureUrl(url)) return null;
    final cleanName = name.trim();
    return RadioStation(
      id: 'local:${DateTime.now().microsecondsSinceEpoch}',
      name: cleanName.isEmpty ? Uri.parse(url).host : cleanName,
      url: url.trim(),
      isLocal: true,
    );
  }

  factory RadioStation.fromJson(Map<String, dynamic> json) {
    final url = _text(json['url']);
    if (!isSecureUrl(url)) {
      throw const FormatException('Только HTTPS-потоки');
    }
    return RadioStation(
      id: _text(json['id']).isEmpty ? url : _text(json['id']),
      name: _text(json['name']).isEmpty
          ? Uri.parse(url).host
          : _text(json['name']),
      url: url,
      favicon: _secureOptional(json['favicon']),
      tags: _parseTags(json['tags']),
      country: _optional(json['country']),
      codec: _optional(json['codec']),
      bitrate: _intValue(json['bitrate']),
      homepage: _secureOptional(json['homepage']),
      lastCheckOk: _boolValue(json['lastCheckOk'], fallback: true),
      isLocal: json['isLocal'] == true,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'url': url,
      if (favicon != null) 'favicon': favicon,
      'tags': tags,
      if (country != null) 'country': country,
      if (codec != null) 'codec': codec,
      'bitrate': bitrate,
      if (homepage != null) 'homepage': homepage,
      'lastCheckOk': lastCheckOk,
      'isLocal': isLocal,
    };
  }

  String get subtitle {
    final parts = <String>[
      if (tags.isNotEmpty) tags.take(3).join(', '),
      if (country != null && country!.isNotEmpty) country!,
      if (bitrate > 0) '$bitrate кбит/с',
    ];
    return parts.join(' · ');
  }

  String get initials {
    final clean = name.trim();
    if (clean.isEmpty) return '?';
    return clean.substring(0, 1).toUpperCase();
  }

  static bool isSecureUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    return uri != null &&
        uri.scheme.toLowerCase() == 'https' &&
        uri.host.isNotEmpty;
  }

  static String _text(Object? value) {
    if (value == null) return '';
    return value.toString().trim();
  }

  static String? _optional(Object? value) {
    final text = _text(value);
    return text.isEmpty ? null : text;
  }

  static String? _secureOptional(Object? value) {
    final text = _text(value);
    return isSecureUrl(text) ? text : null;
  }

  static List<String> _parseTags(Object? value) {
    if (value is List) {
      return value
          .map((tag) => tag.toString().trim())
          .where((tag) => tag.isNotEmpty)
          .toSet()
          .toList(growable: false);
    }
    final text = _text(value);
    if (text.isEmpty) return const <String>[];
    return text
        .split(',')
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty)
        .toSet()
        .toList(growable: false);
  }

  static int _intValue(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(_text(value)) ?? 0;
  }

  static bool _boolValue(Object? value, {required bool fallback}) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    final text = _text(value).toLowerCase();
    if (text == 'true' || text == '1') return true;
    if (text == 'false' || text == '0') return false;
    return fallback;
  }
}

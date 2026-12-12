import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/rescue_store.dart';
import '../ui/theme.dart';

class PaletteColors {
  final Color background;
  final Color accent;
  final Color accentLight;
  final Color accentCyan;
  final Color accentPink;
  final Color accentGreen;
  final Color accentAmber;

  const PaletteColors({
    required this.background,
    required this.accent,
    required this.accentLight,
    required this.accentCyan,
    required this.accentPink,
    required this.accentGreen,
    required this.accentAmber,
  });

  PaletteColors copyWith({
    Color? background,
    Color? accent,
    Color? accentCyan,
    Color? accentPink,
    Color? accentGreen,
    Color? accentAmber,
  }) => PaletteColors(
    background: background ?? this.background,
    accent: accent ?? this.accent,
    accentLight: _lighten(accent ?? this.accent),
    accentCyan: accentCyan ?? this.accentCyan,
    accentPink: accentPink ?? this.accentPink,
    accentGreen: accentGreen ?? this.accentGreen,
    accentAmber: accentAmber ?? this.accentAmber,
  );

  static Color _lighten(Color c) {
    final hsl = HSLColor.fromColor(c);
    return hsl.withLightness((hsl.lightness * 1.4).clamp(0.0, 1.0)).toColor();
  }

  String encode() => [
    background.toARGB32(),
    accent.toARGB32(),
    accentLight.toARGB32(),
    accentCyan.toARGB32(),
    accentPink.toARGB32(),
    accentGreen.toARGB32(),
    accentAmber.toARGB32(),
  ].join(',');

  static PaletteColors decode(String raw) {
    final parts = raw.split(',');
    if (parts.length != 7) {
      throw const FormatException('palette must contain 7 ARGB32 colors');
    }
    Color c(int i) {
      final value = int.tryParse(parts[i]);
      if (value == null || value < 0 || value > 0xFFFFFFFF) {
        throw const FormatException('palette contains an invalid color');
      }
      return Color(value);
    }

    return PaletteColors(
      background: c(0),
      accent: c(1),
      accentLight: c(2),
      accentCyan: c(3),
      accentPink: c(4),
      accentGreen: c(5),
      accentAmber: c(6),
    );
  }
}

class PaletteController extends ChangeNotifier {
  PaletteController({
    Future<SharedPreferences>? prefsFuture,
    RescueStore? rescue,
  }) : _prefsFuture = prefsFuture,
       _rescue = rescue;

  final Future<SharedPreferences>? _prefsFuture;
  final RescueStore? _rescue;

  static const _modeKey = 'palette_mode';
  static const _customKey = 'palette_custom';
  static const _themeKey = 'theme_mode';

  static const List<PaletteColors> presets = [
    // Neon — по умолчанию
    PaletteColors(
      background: Color(0xFF0B0C14),
      accent: Color(0xFFA855F7),
      accentLight: Color(0xFFC084FC),
      accentCyan: Color(0xFF06B6D4),
      accentPink: Color(0xFFEC4899),
      accentGreen: Color(0xFF10B981),
      accentAmber: Color(0xFFF59E0B),
    ),
    // Киберпанк
    PaletteColors(
      background: Color(0xFF0E0817),
      accent: Color(0xFFF472B6),
      accentLight: Color(0xFFF9A8D4),
      accentCyan: Color(0xFF22D3EE),
      accentPink: Color(0xFFFB7185),
      accentGreen: Color(0xFF34D399),
      accentAmber: Color(0xFFFBBF24),
    ),
    // Океан
    PaletteColors(
      background: Color(0xFF060D1A),
      accent: Color(0xFF3B82F6),
      accentLight: Color(0xFF60A5FA),
      accentCyan: Color(0xFF2DD4BF),
      accentPink: Color(0xFFF472B6),
      accentGreen: Color(0xFF34D399),
      accentAmber: Color(0xFFFACC15),
    ),
    // Закат
    PaletteColors(
      background: Color(0xFF150A08),
      accent: Color(0xFFF97316),
      accentLight: Color(0xFFFDBA74),
      accentCyan: Color(0xFF38BDF8),
      accentPink: Color(0xFFF43F5E),
      accentGreen: Color(0xFF4ADE80),
      accentAmber: Color(0xFFFBBF24),
    ),
    // Мята
    PaletteColors(
      background: Color(0xFF06130E),
      accent: Color(0xFF10B981),
      accentLight: Color(0xFF34D399),
      accentCyan: Color(0xFF14B8A6),
      accentPink: Color(0xFFEC4899),
      accentGreen: Color(0xFF4ADE80),
      accentAmber: Color(0xFFF59E0B),
    ),
    // Полночь
    PaletteColors(
      background: Color(0xFF05070F),
      accent: Color(0xFF6366F1),
      accentLight: Color(0xFF818CF8),
      accentCyan: Color(0xFF22D3EE),
      accentPink: Color(0xFFF472B6),
      accentGreen: Color(0xFF34D399),
      accentAmber: Color(0xFFFBBF24),
    ),
    // Лава
    PaletteColors(
      background: Color(0xFF16080A),
      accent: Color(0xFFEF4444),
      accentLight: Color(0xFFF87171),
      accentCyan: Color(0xFFFB923C),
      accentPink: Color(0xFFF43F5E),
      accentGreen: Color(0xFFFBBF24),
      accentAmber: Color(0xFFF97316),
    ),
    // Лес
    PaletteColors(
      background: Color(0xFF06100B),
      accent: Color(0xFF22C55E),
      accentLight: Color(0xFF4ADE80),
      accentCyan: Color(0xFF14B8A6),
      accentPink: Color(0xFFFB7185),
      accentGreen: Color(0xFFA3E635),
      accentAmber: Color(0xFFF59E0B),
    ),
    // Роза
    PaletteColors(
      background: Color(0xFF120609),
      accent: Color(0xFFE879F9),
      accentLight: Color(0xFFF0ABFC),
      accentCyan: Color(0xFF67E8F9),
      accentPink: Color(0xFFF472B6),
      accentGreen: Color(0xFF86EFAC),
      accentAmber: Color(0xFFFCD34D),
    ),
  ];

  static const List<String> presetNames = [
    'Neon',
    'Киберпанк',
    'Океан',
    'Закат',
    'Мята',
    'Полночь',
    'Лава',
    'Лес',
    'Роза',
  ];

  SharedPreferences? _prefs;
  int _index = 0; // -1 = своя палитра
  bool _light = false;
  PaletteColors? _custom;
  bool _modeTouched = false;
  bool _lightTouched = false;

  int get index => _index;
  bool get isCustom => _index < 0;
  bool get light => _light;
  String? get customEncoded => _custom?.encode();
  PaletteColors get active =>
      isCustom ? (_custom ?? presets.first) : presets[_index];

  Future<void> init() async {
    final rescue = _rescue;
    if (rescue != null) await rescue.ready;

    final rescueMode = rescue != null && rescue.use(_modeKey)
        ? rescue.get(_modeKey)
        : null;
    final rescueLight = rescue != null && rescue.use(_themeKey)
        ? rescue.get(_themeKey)
        : null;
    final rescueCustomUsed = rescue?.use(_customKey) ?? false;
    final rescueCustom = rescueCustomUsed ? rescue!.get(_customKey) : null;

    if (!_modeTouched && rescueMode is int) {
      _index = rescueMode;
    }
    if (!_lightTouched && rescueLight is bool) {
      _light = rescueLight;
    }
    if (rescueCustomUsed && _custom == null) {
      if (rescueCustom is String && rescueCustom.isNotEmpty) {
        try {
          _custom = PaletteColors.decode(rescueCustom);
        } catch (_) {
          _custom = null;
        }
      }
    }

    try {
      _prefs = await (_prefsFuture ?? SharedPreferences.getInstance()).timeout(
        const Duration(seconds: 2),
      );
    } catch (_) {
      _prefs = null;
    }

    if (!_modeTouched && rescueMode == null) {
      final saved = _prefs?.get(_modeKey);
      _index = saved is int ? saved : 0;
    }
    if (!_lightTouched && rescueLight == null) {
      final saved = _prefs?.get(_themeKey);
      _light = saved is bool ? saved : false;
    }
    if (!rescueCustomUsed && _custom == null) {
      final rawValue = _prefs?.get(_customKey);
      final raw = rawValue is String ? rawValue : null;
      if (raw != null && raw.isNotEmpty) {
        try {
          _custom = PaletteColors.decode(raw);
        } catch (_) {
          // Corrupted preference must never prevent the application from
          // starting. Drop only the invalid custom palette and keep presets.
          _custom = null;
          try {
            await _prefs?.remove(_customKey);
          } catch (_) {}
          rescue?.set(_customKey, null);
        }
      }
    }
    // Preserve _index == -1 when a custom palette is loaded; clamp only invalid
    // indices or a missing custom palette.
    if (_index < -1 ||
        _index >= presets.length ||
        (_index == -1 && _custom == null)) {
      _index = 0;
    }
    if (_modeTouched || _lightTouched) _persist();
    _apply();
  }

  void setMode(bool light) {
    _light = light;
    _lightTouched = true;
    try {
      _prefs?.setBool(_themeKey, light);
    } catch (_) {}
    _rescue?.set(_themeKey, light);
    _apply();
  }

  void select(int i) {
    _index = i;
    _modeTouched = true;
    _persist();
    _apply();
  }

  /// Редактирование слота своей палитры. [color] применяется к конкретному
  /// слоту, остальные берутся из текущей активной палитры.
  void editSlot({
    Color? background,
    Color? accent,
    Color? accentCyan,
    Color? accentPink,
    Color? accentGreen,
    Color? accentAmber,
  }) {
    _custom ??= active;
    _custom = _custom!.copyWith(
      background: background,
      accent: accent,
      accentCyan: accentCyan,
      accentPink: accentPink,
      accentGreen: accentGreen,
      accentAmber: accentAmber,
    );
    _index = -1;
    _modeTouched = true;
    _persist();
    _apply();
  }

  void resetCustom() {
    _custom = null;
    _index = 0;
    _modeTouched = true;
    _persist();
    _apply();
  }

  /// Восстанавливает палитру и режим темы из JSON-бэкапа профиля.
  void importBackup({
    int? index,
    bool? light,
    String? customEncoded,
  }) {
    if (customEncoded != null && customEncoded.isNotEmpty) {
      try {
        _custom = PaletteColors.decode(customEncoded);
      } catch (_) {}
    }
    if (index != null) {
      if (index == -1 && _custom != null) {
        _index = -1;
      } else if (index >= 0 && index < presets.length) {
        _index = index;
      }
      _modeTouched = true;
    }
    if (light != null) {
      _light = light;
      _lightTouched = true;
      try {
        _prefs?.setBool(_themeKey, light);
      } catch (_) {}
      _rescue?.set(_themeKey, light);
    }
    _persist();
    _apply();
  }

  void _persist() {
    try {
      _prefs?.setInt(_modeKey, _index);
      if (_custom != null) {
        _prefs?.setString(_customKey, _custom!.encode());
      } else {
        _prefs?.remove(_customKey);
      }
    } catch (_) {}
    _rescue?.setAll({
      _modeKey: _index,
      _customKey: _custom?.encode(),
      _themeKey: _light,
    });
  }

  void _apply() {
    final p = active;
    AppTheme.applyMode(light: _light);
    if (!_light) {
      AppTheme.applyBackground(p.background);
    }
    AppTheme.applyAccents(
      accent: p.accent,
      accentLight: p.accentLight,
      accentCyan: p.accentCyan,
      accentPink: p.accentPink,
      accentGreen: p.accentGreen,
      accentAmber: p.accentAmber,
    );
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: _light ? Brightness.dark : Brightness.light,
        statusBarBrightness: _light ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: _light
            ? Brightness.dark
            : Brightness.light,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
    );
    notifyListeners();
  }
}

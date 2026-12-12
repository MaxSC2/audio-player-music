import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/player_provider.dart';
import '../ui/theme.dart';

class EqualizerDialog extends StatefulWidget {
  const EqualizerDialog({super.key});

  @override
  State<EqualizerDialog> createState() => _EqualizerDialogState();
}

class _EqualizerDialogState extends State<EqualizerDialog> {
  static const List<String> _builtInPresets = <String>[
    'Flat (Стандарт)',
    'X-Bass',
    'Bass Boost',
    'Treble Boost',
    'X-Wide',
    'Reverb',
    'Rock',
    'Pop',
    'Jazz',
    'Classical',
    'Electronic',
    'Hip-Hop',
    'Acoustic',
    'Dance',
    'Bass & Treble',
    'Vocal Clarity',
    'Classic Rock',
    'Soft Rock',
    'Reggae',
    'Soul',
    'Country',
    'Lounge',
    'Piano',
    'Opera',
  ];

  int _tab = 0; // 0 = Полосы (10), 1 = Пресеты
  late List<double> _draftGains;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    final player = context.read<PlayerProvider>();
    _draftGains = List<double>.from(player.activeEqualizerGains);
  }

  void _syncFromProvider(PlayerProvider player) {
    if (_dragging) return;
    final current = player.activeEqualizerGains;
    if (current.length == _draftGains.length) {
      var same = true;
      for (var i = 0; i < current.length; i++) {
        if ((current[i] - _draftGains[i]).abs() > 0.05) {
          same = false;
          break;
        }
      }
      if (!same) {
        _draftGains = List<double>.from(current);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    _syncFromProvider(player);
    final activePreset = player.equalizerPreset;
    final enabled = player.equalizerEnabled;

    return AlertDialog(
      backgroundColor: AppTheme.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: AppTheme.cardBorder),
      ),
      titlePadding: const EdgeInsets.fromLTRB(18, 16, 12, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              gradient: enabled ? AppTheme.primaryGradient : null,
              color: enabled ? null : AppTheme.surfaceLight,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              Icons.graphic_eq_rounded,
              color: enabled ? Colors.white : AppTheme.textMuted,
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Эквалайзер',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  enabled ? activePreset : 'Выключен',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: enabled ? AppTheme.accentCyan : AppTheme.textMuted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: enabled,
            activeTrackColor: AppTheme.accent,
            onChanged: (value) => unawaited(player.setEqualizerEnabled(value)),
          ),
        ],
      ),
      content: SizedBox(
        width: double.maxFinite,
        height: 430,
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: _ModeTabButton(
                    label: '10 полос',
                    icon: Icons.tune_rounded,
                    selected: _tab == 0,
                    onTap: () => setState(() => _tab = 0),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _ModeTabButton(
                    label: 'Пресеты',
                    icon: Icons.library_music_rounded,
                    selected: _tab == 1,
                    onTap: () => setState(() => _tab = 1),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: _tab == 0
                  ? _buildGraphicBands(player, enabled)
                  : _buildPresetsList(player, activePreset),
            ),
          ],
        ),
      ),
      actions: [
        if (activePreset != 'Flat (Стандарт)' ||
            _draftGains.any((g) => g.abs() > 0.05))
          TextButton(
            onPressed: () {
              setState(() {
                _draftGains = List<double>.filled(10, 0.0);
              });
              player.setEqualizerPreset('Flat (Стандарт)');
            },
            child: Text(
              'Сбросить (Flat)',
              style: TextStyle(color: AppTheme.accentCyan),
            ),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            'Закрыть',
            style: TextStyle(color: AppTheme.textSecondary),
          ),
        ),
      ],
    );
  }

  Widget _buildGraphicBands(PlayerProvider player, bool enabled) {
    return Column(
      children: [
        Expanded(
          child: Opacity(
            opacity: enabled ? 1.0 : 0.45,
            child: LayoutBuilder(
              builder: (context, constraints) {
                const minColWidth = 34.0;
                const totalNeeded = minColWidth * 10;
                final colWidth = constraints.maxWidth >= totalNeeded
                    ? constraints.maxWidth / 10
                    : minColWidth;
                final row = Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: List.generate(10, (index) {
                    final gain = _draftGains[index];
                    final sign = gain > 0.05 ? '+' : '';
                    return SizedBox(
                      width: colWidth,
                      child: Column(
                        children: [
                          Text(
                            '$sign${gain.toStringAsFixed(0)}',
                            style: TextStyle(
                              color: gain.abs() > 0.05
                                  ? AppTheme.accentLight
                                  : AppTheme.textMuted,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 3.0,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6.5,
                                ),
                                overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 13,
                                ),
                                activeTrackColor: AppTheme.accent,
                                inactiveTrackColor: AppTheme.surfaceLight,
                                thumbColor: AppTheme.accentCyan,
                              ),
                              child: RotatedBox(
                                quarterTurns: 3,
                                child: Slider(
                                  min: -12.0,
                                  max: 12.0,
                                  value: gain.clamp(-12.0, 12.0),
                                  onChangeStart: (_) {
                                    _dragging = true;
                                  },
                                  onChanged: (value) {
                                    setState(() {
                                      _draftGains[index] = value;
                                    });
                                    unawaited(
                                      player.previewCustomEqualizerBand(
                                        index,
                                        value,
                                      ),
                                    );
                                  },
                                  onChangeEnd: (value) {
                                    _dragging = false;
                                    _draftGains[index] = value;
                                    unawaited(
                                      player.setCustomEqualizerGains(
                                        List<double>.from(_draftGains),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            PlayerProvider.eqBandLabels[index],
                            style: TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                );

                if (constraints.maxWidth >= totalNeeded) {
                  return row;
                }
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: row,
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: AppTheme.surfaceLight,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: player.xBoost
                  ? AppTheme.accentPink.withValues(alpha: 0.6)
                  : AppTheme.cardBorder,
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.bolt_rounded,
                size: 18,
                color: player.xBoost ? AppTheme.accentPink : AppTheme.textMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'X-Boost (+6 дБ усиление)',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Switch(
                value: player.xBoost,
                activeTrackColor: AppTheme.accentPink,
                onChanged: (_) => player.toggleXBoost(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPresetsList(PlayerProvider player, String activePreset) {
    final presets = <String>[
      PlayerProvider.customEqPresetName,
      ..._builtInPresets,
    ];
    return ListView.builder(
      itemCount: presets.length,
      itemBuilder: (context, idx) {
        final name = presets[idx];
        final isCustom = name == PlayerProvider.customEqPresetName;
        final gains = isCustom
            ? player.customEqualizerGains
            : PlayerProvider.eqGainsFor(name);
        final isSelected = activePreset == name;

        return Container(
          margin: const EdgeInsets.symmetric(vertical: 3),
          decoration: BoxDecoration(
            color: isSelected
                ? AppTheme.accent.withValues(alpha: AppTheme.accent.a * 0.18)
                : AppTheme.surfaceLight,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected ? AppTheme.accent : Colors.transparent,
              width: 1.2,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              dense: true,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              title: Text(
                name,
                style: TextStyle(
                  color:
                      isSelected ? AppTheme.accentLight : AppTheme.textPrimary,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  fontSize: 13.5,
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: gains.map((g) {
                      final h = 20 * ((g + 12) / 24).clamp(0.1, 1.0);
                      return Container(
                        width: 3,
                        height: h,
                        margin: const EdgeInsets.symmetric(horizontal: 1),
                        decoration: BoxDecoration(
                          gradient: isSelected
                              ? AppTheme.primaryGradient
                              : LinearGradient(
                                  colors: [
                                    AppTheme.textMuted,
                                    AppTheme.textSecondary,
                                  ],
                                ),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(width: 8),
                  if (isSelected)
                    Icon(
                      Icons.check_circle_rounded,
                      color: AppTheme.accent,
                      size: 19,
                    ),
                ],
              ),
              onTap: () {
                if (isCustom) {
                  unawaited(
                    player.setCustomEqualizerGains(player.customEqualizerGains),
                  );
                } else {
                  player.setEqualizerPreset(name);
                }
                setState(() {
                  _draftGains = List<double>.from(gains);
                });
              },
            ),
          ),
        );
      },
    );
  }
}

class _ModeTabButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _ModeTabButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppTheme.accent.withValues(alpha: 0.18)
          : AppTheme.surfaceLight,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected ? AppTheme.accent : AppTheme.cardBorder,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? AppTheme.accentLight : AppTheme.textMuted,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected
                        ? AppTheme.textPrimary
                        : AppTheme.textSecondary,
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

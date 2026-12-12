import 'dart:io';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import '../../providers/player_provider.dart';
import '../../models/auto_organizer.dart';
import '../../state/palette_controller.dart';
import '../../ui/theme.dart';
import '../../widgets/color_picker_dialog.dart';
import '../../widgets/equalizer_dialog.dart';
import '../../widgets/neon_snack.dart';
import '../../core/debug_log.dart';
import '../../core/ui_style.dart';
import '../library/ignore_rules_screen.dart';
import '../library/media_organizer_screen.dart';
import '../library/auto_organizer_screen.dart';
import '../library/quarantine_screen.dart';
import '../library/operation_history_screen.dart';
import '../radio/radio_screen.dart';
import '../../services/external_links.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final uiStyle = context.watch<UiStyleController>();
    final palette = context.watch<PaletteController>();

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(title: const Text('Настройки')),
      body: ListView(
        padding: EdgeInsets.only(
          bottom: 24 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: [
          const _SectionHeader('Система'),

          // Media service status (diagnostic)
          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.notifications_active_rounded),
              title: Text(
                'Медиа-сервис (шторка/локскрин)',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                player.mediaServiceReady
                    ? 'Активен'
                    : (player.mediaServiceError ?? 'Недоступен'),
                style: TextStyle(
                  color: player.mediaServiceReady
                      ? AppTheme.accentCyan
                      : AppTheme.accentPink,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),

          const _SectionHeader('Интерфейс'),

          _SettingsCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _TileTitle(
                    icon: Icons.palette_outlined,
                    title: 'Стиль интерфейса',
                  ),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 8.0;
                      final tileWidth = (constraints.maxWidth - gap) / 2;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          SizedBox(
                            width: tileWidth,
                            child: _StyleChoice(
                              icon: Icons.view_agenda_outlined,
                              label: 'Простой',
                              subtitle: 'Список и обложка',
                              selected:
                                  uiStyle.style == PlayerUIStyle.simple,
                              onTap: () =>
                                  uiStyle.setStyle(PlayerUIStyle.simple),
                            ),
                          ),
                          SizedBox(
                            width: tileWidth,
                            child: _StyleChoice(
                              icon: Icons.album_rounded,
                              label: '3D Cover',
                              subtitle: 'Обложки в глубине',
                              selected:
                                  uiStyle.style == PlayerUIStyle.coverFlow3D,
                              onTap: () =>
                                  uiStyle.setStyle(PlayerUIStyle.coverFlow3D),
                            ),
                          ),
                          SizedBox(
                            width: tileWidth,
                            child: _StyleChoice(
                              icon: Icons.movie_outlined,
                              label: 'Кино',
                              subtitle: 'Атмосферная сцена',
                              selected:
                                  uiStyle.style == PlayerUIStyle.cinematic,
                              onTap: () =>
                                  uiStyle.setStyle(PlayerUIStyle.cinematic),
                            ),
                          ),
                          SizedBox(
                            width: tileWidth,
                            child: _StyleChoice(
                              icon: Icons.auto_awesome_rounded,
                              label: 'Неон',
                              subtitle: 'Градиенты и свечение',
                              selected: uiStyle.style == PlayerUIStyle.neon,
                              onTap: () =>
                                  uiStyle.setStyle(PlayerUIStyle.neon),
                            ),
                          ),
                          SizedBox(
                            width: tileWidth,
                            child: _StyleChoice(
                              icon: Icons.style_rounded,
                              label: 'Cardwave',
                              subtitle: 'Музыка как колода карт',
                              selected: uiStyle.style == PlayerUIStyle.cardWave,
                              onTap: () =>
                                  uiStyle.setStyle(PlayerUIStyle.cardWave),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Долгое нажатие на мини-плеер — быстрый переключатель.',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                  ),
                  if (uiStyle.style == PlayerUIStyle.cinematic) ...[
                    const SizedBox(height: 12),
                    const _TileTitle(
                      icon: Icons.movie_outlined,
                      title: 'Тема Cinematic',
                    ),
                    const SizedBox(height: 8),
                    _CinematicThemePicker(uiStyle: uiStyle),
                  ],
                ],
              ),
            ),
          ),

          const _SectionHeader('Оформление'),

          // Пресеты палитр
          _SettingsCard(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _TileTitle(
                    icon: Icons.palette_outlined,
                    title: 'Палитра',
                  ),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 8.0;
                      const columns = 4;
                      final tileWidth =
                          (constraints.maxWidth - gap * (columns - 1)) /
                          columns;
                      final cards = <Widget>[
                        for (var i = 0;
                            i < PaletteController.presets.length;
                            i++)
                          _PaletteCard(
                            gradientColors: [
                              PaletteController.presets[i].accent,
                              PaletteController.presets[i].accentCyan,
                            ],
                            name: PaletteController.presetNames[i],
                            selected:
                                !palette.isCustom && palette.index == i,
                            onTap: () => palette.select(i),
                          ),
                        _PaletteCard(
                          gradientColors: [
                            palette.active.accent,
                            palette.active.accentCyan,
                          ],
                          name: 'Своя',
                          selected: palette.isCustom,
                          onTap: () =>
                              _showCustomPalette(context, palette),
                        ),
                      ];
                      return Wrap(
                        spacing: gap,
                        runSpacing: 10,
                        children: [
                          for (final card in cards)
                            SizedBox(width: tileWidth, child: card),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          label: Text('Тёмная'),
                          icon: Icon(Icons.dark_mode_outlined, size: 18),
                        ),
                        ButtonSegment(
                          value: true,
                          label: Text('Светлая'),
                          icon: Icon(Icons.light_mode_outlined, size: 18),
                        ),
                      ],
                      selected: {palette.light},
                      showSelectedIcon: false,
                      style: SegmentedButton.styleFrom(
                        selectedBackgroundColor: AppTheme.accent,
                        selectedForegroundColor: Colors.white,
                        backgroundColor: AppTheme.surfaceLight,
                        foregroundColor: AppTheme.textSecondary,
                        side: BorderSide(color: AppTheme.cardBorder),
                        visualDensity: VisualDensity.compact,
                      ),
                      onSelectionChanged: (sel) => palette.setMode(sel.first),
                    ),
                  ),
                ],
              ),
            ),
          ),

          const _SectionHeader('Уведомления'),
          SwitchListTile(
            secondary: Icon(Icons.tune_rounded, color: AppTheme.accentCyan),
            title: Text(
              'Кастомные кнопки в шторке',
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 15),
            ),
            subtitle: Text(
              'Избранное / перемешать / повтор на медиа-карточке. Отключите, если карточка не появляется (Android 16+)',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
            value: player.notifCustomActions,
            activeThumbColor: AppTheme.accent,
            onChanged: (v) => player.setNotifCustomActions(v),
          ),
          ListTile(
            leading: Icon(
              Icons.notifications_active_outlined,
              color: AppTheme.accentAmber,
            ),
            title: Text(
              'Разрешение на уведомления',
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 15),
            ),
            subtitle: Text(
              'Открыть системные настройки уведомлений приложения',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
            onTap: openAppSettings,
          ),
          const _SectionHeader('Воспроизведение'),

          // Default speed
          _SettingsCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _TileTitle(
                  icon: Icons.speed_rounded,
                  title: 'Скорость по умолчанию',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [0.5, 0.75, 1.0, 1.25, 1.5, 2.0].map((speed) {
                    final selected = player.defaultSpeed == speed;
                    return ChoiceChip(
                      label: Text(
                        '${speed.toStringAsFixed(2)}x'.replaceFirst('.00', 'x'),
                      ),
                      selected: selected,
                      selectedColor: AppTheme.accent,
                      backgroundColor: AppTheme.surfaceLight,
                      labelStyle: TextStyle(
                        color: selected ? Colors.white : AppTheme.textSecondary,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                      side: BorderSide.none,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      onSelected: (_) => player.setDefaultSpeed(speed),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),

          // Equalizer preset
          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.graphic_eq_rounded),
              title: Text(
                'Эквалайзер',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                player.equalizerPreset,
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () {
                showDialog(
                  context: context,
                  builder: (_) => const EqualizerDialog(),
                );
              },
            ),
          ),

          // E3-часть 2: автобаланс громкости между треками.
          _SettingsCard(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const _TileIcon(Icons.balance_rounded),
                  title: Text(
                    'Автобаланс громкости',
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                    ),
                  ),
                  subtitle: Text(
                    player.autoBalance
                        ? 'Учится на ваших правках громкости'
                        : 'Тихие треки — громче, громкие — тише',
                    style: TextStyle(
                      color: AppTheme.textMuted,
                      fontSize: 13,
                    ),
                  ),
                  value: player.autoBalance,
                  activeTrackColor: AppTheme.accent,
                  onChanged: player.setAutoBalance,
                ),
                if (player.autoBalance)
                  ListTile(
                    leading: const _TileIcon(Icons.restart_alt_rounded),
                    title: Text(
                      'Сбросить выученные поправки',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    trailing: Icon(
                      Icons.chevron_right_rounded,
                      color: AppTheme.textMuted,
                    ),
                    onTap: () => player.resetBalanceFixes(),
                  ),
              ],
            ),
          ),

          // Resume playback
          _SettingsCard(
            child: SwitchListTile(
              secondary: const _TileIcon(Icons.play_circle_outline_rounded),
              title: Text(
                'Продолжать воспроизведение',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Возобновлять последний трек с места остановки',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              value: player.resumePlayback,
              activeTrackColor: AppTheme.accent,
              onChanged: player.setResumePlayback,
            ),
          ),

          const _SectionHeader('Стриминг'),

          // Online radio (HTTPS only)
          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.radio_rounded),
              title: Text(
                'Онлайн-радио',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Каталог станций и избранное · только HTTPS',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    settings: const RouteSettings(name: 'Radio'),
                    builder: (_) => const RadioScreen(),
                  ),
                );
              },
            ),
          ),

          // Play from URL
          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.link_rounded),
              title: Text(
                'Воспроизвести по ссылке',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Вставьте прямую ссылку на аудиофайл',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => _showUrlDialog(context, player),
            ),
          ),

          const _SectionHeader('Библиотека'),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.visibility_off_rounded),
              title: Text(
                'Игнор-лист',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                player.ignoreRules.isEmpty
                    ? 'Скрывать папки и файлы из библиотеки'
                    : 'Правил: ${player.ignoreRules.length} · '
                        'скрыто треков: ${player.ignoredTrackCount}',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => IgnoreRulesScreen.open(context),
            ),
          ),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.inventory_2_outlined),
              title: Text(
                'Карантин дублей',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                player.quarantineEntryCount == 0
                    ? 'Вернуть перемещённые дубли'
                    : 'Записей: ${player.quarantineEntryCount} · файлы '
                        'остаются в папке карантина',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => QuarantineScreen.open(context),
            ),
          ),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.drive_file_move_rounded),
              title: Text(
                'Собрать в одну папку',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Копировать или перенести всю медиатеку',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => MediaOrganizerScreen.open(context),
            ),
          ),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.autorenew_rounded),
              title: Text(
                'Авто-организация',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                switch (player.autoOrganizerSettings.mode) {
                  AutoOrganizerMode.off =>
                    'Выключена · новые файлы не копируются',
                  AutoOrganizerMode.copy =>
                    'Копирование · ${player.organizerDestinationName ?? 'папка не выбрана'}',
                  AutoOrganizerMode.move =>
                    'Перенос · ${player.organizerDestinationName ?? 'папка не выбрана'}',
                },
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => AutoOrganizerScreen.open(context),
            ),
          ),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.history_rounded),
              title: Text(
                'История операций',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                player.mediaOperationCount == 0
                    ? 'Копирования, переносы, удаления и карантин'
                    : 'Записей: ${player.mediaOperationCount} · '
                        'последние действия с медиатекой',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => OperationHistoryScreen.open(context),
            ),
          ),

          // Default sort order
          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.sort_rounded),
              title: Text(
                'Сортировка по умолчанию',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                _sortLabel(player.sortOrder),
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () {
                showModalBottomSheet(
                  context: context,
                  backgroundColor: AppTheme.surface,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(24),
                    ),
                  ),
                  builder: (ctx) => SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: SortOrder.values.map((order) {
                        final selected = player.sortOrder == order;
                        return ListTile(
                          leading: Icon(
                            selected
                                ? Icons.radio_button_checked_rounded
                                : Icons.radio_button_off_rounded,
                            color: selected
                                ? AppTheme.accent
                                : AppTheme.textMuted,
                          ),
                          title: Text(
                            _sortLabel(order),
                            style: TextStyle(
                              color: selected
                                  ? AppTheme.accentLight
                                  : AppTheme.textPrimary,
                              fontWeight: selected
                                  ? FontWeight.bold
                                  : FontWeight.w500,
                            ),
                          ),
                          onTap: () {
                            player.sortOrder = order;
                            Navigator.pop(ctx);
                          },
                        );
                      }).toList(),
                    ),
                  ),
                );
              },
            ),
          ),

          // Hide unknown artist
          _SettingsCard(
            child: SwitchListTile(
              secondary: const _TileIcon(Icons.person_off_rounded),
              title: Text(
                'Скрывать "Unknown Artist"',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Не показывать треки без исполнителя',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              value: player.hideUnknownArtist,
              activeTrackColor: AppTheme.accent,
              onChanged: player.setHideUnknownArtist,
            ),
          ),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.restart_alt_rounded),
              title: Text(
                'Сбросить настройки медиатеки',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Игнор-лист, папки, авто-организация и журналы',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => _confirmMediaReset(context, player),
            ),
          ),

          const _SectionHeader('Профиль и данные'),

          _SettingsCard(
            child: SwitchListTile(
              secondary: const _TileIcon(Icons.cloud_off_rounded),
              title: Text(
                'Только офлайн',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Не запрашивать жанры в iTunes/MusicBrainz',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              value: player.offlineMetadataOnly,
              activeTrackColor: AppTheme.accent,
              onChanged: player.setOfflineMetadataOnly,
            ),
          ),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.backup_rounded),
              title: Text(
                'Резервная копия профиля',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Избранное, плейлисты, история, закладки, EQ и стиль',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => _exportBackup(context, player, uiStyle, palette),
            ),
          ),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.settings_backup_restore_rounded),
              title: Text(
                'Восстановить из копии',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Из последнего файла или вставленного JSON',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => _importBackup(context, player, uiStyle, palette),
            ),
          ),

          const _SectionHeader('Статистика'),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.file_download_rounded),
              title: Text(
                'Импорт плейлиста (M3U)',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Загрузить плейлист из файла M3U/M3U8',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => _showImportM3UDialog(context, player),
            ),
          ),

          // F1: экспорт (симметрично импорту) — очередь или плейлист в M3U.
          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.ios_share_rounded),
              title: Text(
                'Экспорт плейлиста (M3U)',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Скопировать очередь или плейлист как M3U',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => _showExportM3UDialog(context, player),
            ),
          ),

          _SettingsCard(
            child: ListTile(
              leading: const _TileIcon(Icons.bar_chart_rounded),
              title: Text(
                'Экспорт статистики',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              subtitle: Text(
                'Сформировать отчёт о прослушивании',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
              ),
              trailing: Icon(
                Icons.chevron_right_rounded,
                color: AppTheme.textMuted,
              ),
              onTap: () => _showExportDialog(context, player),
            ),
          ),

          // B17: диагностический каркас — только в debug-сборках
          // (в release эти тумблеры не имеют смысла и раздували прод-код).
          if (kDebugMode) ...[
          const _SectionHeader('Диагностика (v41)'),

          _SettingsCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const _TileTitle(
                      icon: Icons.bug_report_rounded,
                      title: 'PlaybackState',
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () {
                        final text =
                            '${player.mediaDiagnostics}\n'
                            '\nЖурнал:\n'
                            '${player.mediaDebugLog.take(15).join('\n')}';
                        Clipboard.setData(ClipboardData(text: text));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Диагностика скопирована'),
                          ),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('Копировать'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.accent,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    player.lastPlaybackError == null
                        ? 'Ошибки воспроизведения: нет'
                        : 'Последняя ошибка воспроизведения: '
                            '${player.lastPlaybackError}\n'
                            'Событий: ${player.playbackErrorCount}',
                    style: TextStyle(
                      color: player.lastPlaybackError == null
                          ? AppTheme.textSecondary
                          : AppTheme.accentPink,
                      fontSize: 12,
                      fontFamily: 'monospace',
                      height: 1.5,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    player.mediaDiagnostics,
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                      fontFamily: 'monospace',
                      height: 1.5,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'UI-нагрузка: ${player.notifyPerSecond} notify/s '
                    '(норма <5; десятки = шторм перестроений)',
                    style: TextStyle(
                      color: player.notifyPerSecond > 10
                          ? AppTheme.accentPink
                          : AppTheme.textSecondary,
                      fontSize: 12,
                      fontFamily: 'monospace',
                      height: 1.5,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Журнал публикации состояния (последние записи сверху):',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                  ),
                ),
                const SizedBox(height: 4),
                ...player.mediaDebugLog
                    .take(15)
                    .map(
                      (line) => Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 1,
                        ),
                        child: Text(
                          line,
                          style: TextStyle(
                            color: AppTheme.textMuted,
                            fontSize: 11,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                    ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'Источники нотификаций (всего):',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                  ),
                ),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    player.notifySourcesReport,
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                      fontFamily: 'monospace',
                      height: 1.5,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Text(
                        'Ребилды виджетов (всего):',
                        style: TextStyle(
                          color: AppTheme.textMuted,
                          fontSize: 12,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: DebugLog.resetRebuilds,
                        icon: const Icon(Icons.refresh_rounded, size: 14),
                        label: const Text(
                          'Сброс',
                          style: TextStyle(fontSize: 12),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.accent,
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                ValueListenableBuilder<int>(
                  valueListenable: DebugLog.version,
                  builder: (_, __, ___) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      DebugLog.rebuildsReport,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 11,
                        fontFamily: 'monospace',
                        height: 1.5,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Text(
                        'Лог ошибок:',
                        style: TextStyle(
                          color: AppTheme.textMuted,
                          fontSize: 12,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () {
                          final text = DebugLog.entries.join('\n');
                          if (text.isEmpty) return;
                          Clipboard.setData(ClipboardData(text: text));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Лог скопирован'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.copy_rounded, size: 14),
                        label: const Text(
                          'Копировать',
                          style: TextStyle(fontSize: 12),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.accent,
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: DebugLog.clear,
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 14,
                        ),
                        label: const Text(
                          'Очистить',
                          style: TextStyle(fontSize: 12),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.textMuted,
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                ValueListenableBuilder<int>(
                  valueListenable: DebugLog.version,
                  builder: (_, __, ___) {
                    final entries = DebugLog.entries.take(30).toList();
                    if (entries.isEmpty) {
                      return Padding(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          'Ошибок не зафиксировано',
                          style: TextStyle(
                            color: AppTheme.textMuted,
                            fontSize: 11,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      );
                    }
                    return Column(
                      children: entries
                          .map(
                            (line) => Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 1,
                              ),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  line,
                                  style: TextStyle(
                                    color: line.startsWith('  ↳')
                                        ? AppTheme.textMuted
                                        : AppTheme.accentPink,
                                    fontSize: 10,
                                    fontFamily: 'monospace',
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    );
                  },
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Text(
                        'Автозапись сессии:',
                        style: TextStyle(
                          color: AppTheme.textMuted,
                          fontSize: 12,
                        ),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () {
                          final text = DebugLog.sessionText;
                          if (text.isEmpty) return;
                          Clipboard.setData(ClipboardData(text: text));
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Сессия скопирована'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.copy_rounded, size: 14),
                        label: const Text(
                          'Копировать',
                          style: TextStyle(fontSize: 12),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.accent,
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: DebugLog.clearSession,
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 14,
                        ),
                        label: const Text(
                          'Очистить',
                          style: TextStyle(fontSize: 12),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.textMuted,
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                ValueListenableBuilder<int>(
                  valueListenable: DebugLog.version,
                  builder: (_, __, ___) {
                    final lines =
                        DebugLog.session.reversed.take(12).toList();
                    return SwitchListTile(
                      secondary:
                          const _TileIcon(Icons.fiber_smart_record_rounded),
                      title: Text(
                        DebugLog.recording
                            ? 'Запись идёт (${lines.length} строк)'
                            : 'Запись сессии замеров',
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Раз в секунду: UI/растр avg+max, notify/s, топы',
                            style: TextStyle(
                              color: AppTheme.textMuted,
                              fontSize: 12,
                            ),
                          ),
                          if (lines.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            ...lines.map(
                              (line) => Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: Text(
                                  line,
                                  style: TextStyle(
                                    color: AppTheme.textSecondary,
                                    fontSize: 10,
                                    fontFamily: 'monospace',
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      value: DebugLog.recording,
                      activeThumbColor: AppTheme.accentPink,
                      onChanged: DebugLog.setRecording,
                    );
                  },
                ),
                const SizedBox(height: 8),
                _DebugSwitch(
                  icon: Icons.notifications_off_rounded,
                  title: 'Выключить нотификации провайдера',
                  subtitle: 'Kill-switch: rebuild storm?',
                  value: player.debugNoNotify,
                  onChanged: player.setDebugNoNotify,
                ),
                _DebugSwitch(
                  icon: Icons.bar_chart_rounded,
                  title: 'Выключить визуализаторы',
                  subtitle: 'Kill-switch: анимации виджетов?',
                  value: player.debugNoVisualizers,
                  onChanged: player.setDebugNoVisualizers,
                ),
                _DebugSwitch(
                  icon: Icons.blur_off_rounded,
                  title: 'Выключить блюр/фильтры',
                  subtitle: 'Kill-switch: saveLayer в карусели и фоне?',
                  value: player.debugNoImageFilters,
                  onChanged: player.setDebugNoImageFilters,
                ),
                _DebugSwitch(
                  icon: Icons.music_off_rounded,
                  title: 'Сухой аудиотракт',
                  subtitle: 'Kill-switch: EQ/эффекты и щелчок?',
                  value: player.debugNoAudioEffects,
                  onChanged: player.setDebugNoAudioEffects,
                ),
                const SizedBox(height: 8),
                ValueListenableBuilder<bool>(
                  valueListenable: player.perfOverlay,
                  builder: (_, show, __) => SwitchListTile(
                    secondary: const _TileIcon(Icons.speed_rounded),
                    title: Text(
                      'FPS-метр',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      'Оверлей производительности для замера лагов',
                      style: TextStyle(
                        color: AppTheme.textMuted,
                        fontSize: 12,
                      ),
                    ),
                    value: show,
                    activeThumbColor: AppTheme.accent,
                    onChanged: player.setPerfOverlay,
                  ),
                ),
              ],
            ),
          ),
          ], // B17: конец debug-секции

          const _SectionHeader('О приложении'),

          _SettingsCard(
            child: Column(
              children: [
                const _AppVersionTile(),
                ListTile(
                  leading: const _TileIcon(Icons.favorite_rounded),
                  title: Text(
                    'Работает офлайн, вся музыка — только на вашем устройстве',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showUrlDialog(BuildContext context, PlayerProvider player) {
    final urlController = TextEditingController();
    final titleController = TextEditingController();
    String? errorText;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            'Воспроизвести по ссылке',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: urlController,
                autofocus: true,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText: 'Ссылка на аудио (mp3/m4a/ogg...)',
                  labelStyle: TextStyle(color: AppTheme.textMuted),
                  hintText: 'https://...',
                  hintStyle: TextStyle(color: AppTheme.textMuted),
                  errorText: errorText,
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: AppTheme.cardBorder),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: AppTheme.accent),
                  ),
                ),
                style: TextStyle(color: AppTheme.textPrimary),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: titleController,
                decoration: InputDecoration(
                  labelText: 'Название (необязательно)',
                  labelStyle: TextStyle(color: AppTheme.textMuted),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: AppTheme.cardBorder),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: AppTheme.accent),
                  ),
                ),
                style: TextStyle(color: AppTheme.textPrimary),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(
                'Отмена',
                style: TextStyle(color: AppTheme.textSecondary),
              ),
            ),
            FilledButton(
              onPressed: () {
                final url = urlController.text.trim();
                if (url.isEmpty) return;
                if (!ExternalLinks.isSecureStreamUrl(url)) {
                  setDialogState(() {
                    errorText =
                        'Нужна HTTPS-ссылка: HTTP-потоки отключены.';
                  });
                  return;
                }
                final title = titleController.text.trim();
                player.playUrl(url, title: title);
                Navigator.of(dialogContext).pop();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Воспроизведение по ссылке...'),
                    duration: Duration(seconds: 2),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.accent,
                foregroundColor: Colors.black,
              ),
              child: const Text(
                'Играть',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    ).then((_) {
      urlController.dispose();
      titleController.dispose();
    });
  }

  /// F1: выбор источника (очередь или плейлист) и копирование M3U в буфер.
  void _showExportM3UDialog(BuildContext context, PlayerProvider player) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.cardBorder),
        ),
        title: Text(
          'Экспорт M3U',
          style: TextStyle(color: AppTheme.textPrimary, fontSize: 17),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.queue_music_rounded),
                title: Text(
                  'Текущая очередь (${player.playlist.length})',
                  style: const TextStyle(fontSize: 14),
                ),
                onTap: () async {
                  final text = player.queueAsM3U;
                  Navigator.pop(ctx);
                  await Clipboard.setData(ClipboardData(text: text));
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('M3U очереди скопирован в буфер'),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
              ),
              for (final pl in player.playlists)
                ListTile(
                  leading: const Icon(Icons.playlist_play_rounded),
                  title: Text(
                    pl.name,
                    style: const TextStyle(fontSize: 14),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    '${pl.trackIds.length} треков',
                    style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                  ),
                  onTap: () async {
                    final tracks = player.playlistTracks(pl.id);
                    final text = player.exportM3U(tracks, name: pl.name);
                    Navigator.pop(ctx);
                    await Clipboard.setData(ClipboardData(text: text));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('M3U «${pl.name}» скопирован в буфер'),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showImportM3UDialog(BuildContext context, PlayerProvider player) {
    final contentController = TextEditingController();
    final nameController = TextEditingController();
    var loading = false;

    showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(
            'Импорт M3U',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Вставьте содержимое M3U/M3U8 (список ссылок/путей):',
                  style: TextStyle(
                    color: AppTheme.textMuted,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: contentController,
                  autofocus: true,
                  maxLines: 6,
                  minLines: 3,
                  keyboardType: TextInputType.multiline,
                  decoration: InputDecoration(
                    labelText: 'Содержимое M3U',
                    labelStyle: TextStyle(color: AppTheme.textMuted),
                    hintText: '#EXTM3U\n/path/to/track.mp3\nhttps://...',
                    hintStyle: TextStyle(color: AppTheme.textMuted, fontSize: 11),
                    filled: true,
                    fillColor: AppTheme.background,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppTheme.cardBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppTheme.accent),
                    ),
                  ),
                  style: TextStyle(color: AppTheme.textPrimary, fontSize: 12),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameController,
                  decoration: InputDecoration(
                    labelText: 'Название плейлиста (необязательно)',
                    labelStyle: TextStyle(color: AppTheme.textMuted),
                    filled: true,
                    fillColor: AppTheme.background,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppTheme.cardBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: AppTheme.accent),
                    ),
                  ),
                  style: TextStyle(color: AppTheme.textPrimary),
                ),
                if (loading) ...[
                  const SizedBox(height: 10),
                  const Center(child: CircularProgressIndicator()),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: loading
                  ? null
                  : () => Navigator.of(dialogContext).pop(),
              child: Text(
                'Отмена',
                style: TextStyle(color: AppTheme.textSecondary),
              ),
            ),
            FilledButton(
              onPressed: loading
                  ? null
                  : () async {
                      final content = contentController.text.trim();
                      if (content.isEmpty) return;
                      setDialogState(() => loading = true);
                      final count = await player.importM3U(
                        content,
                        name: nameController.text.trim(),
                      );
                      if (!dialogContext.mounted) return;
                      Navigator.of(dialogContext).pop();
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            count > 0
                                ? 'Импортировано треков: $count'
                                : 'Не удалось сопоставить треки с библиотекой',
                          ),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.accent,
                foregroundColor: Colors.black,
              ),
              child: const Text(
                'Импорт',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    ).then((_) {
      contentController.dispose();
      nameController.dispose();
    });
  }

  void _showExportDialog(BuildContext context, PlayerProvider player) {
    final now = DateTime.now();
    final profile = player.listeningTimeProfile;
    final total = player.totalListeningTime;
    final sb = StringBuffer()
      ..writeln('NeonWave — статистика прослушивания')
      ..writeln(
        'Дата отчёта: ${now.day}.${now.month}.${now.year} ${now.hour}:${now.minute}',
      )
      ..writeln()
      ..writeln('Всего прослушиваний: ${player.totalPlays}')
      ..writeln('Уникальных треков: ${player.uniqueTracksListened}')
      ..writeln(
        'Время прослушивания: ${total.inHours} ч ${total.inMinutes % 60} мин',
      )
      ..writeln(
        'Профиль: утро ${profile.morning} · день ${profile.day} · вечер ${profile.evening}',
      )
      ..writeln()
      ..writeln('ТОП-10 треков:');
    for (final t in player.topTracks(limit: 10)) {
      sb.writeln('  ${t.track.artist} — ${t.track.title} (${t.plays})');
    }
    sb.writeln();
    sb.writeln('ТОП-10 исполнителей:');
    for (final a in player.topArtists(limit: 10)) {
      sb.writeln('  ${a.artist} (${a.plays})');
    }
    final history = player.historyEntries.take(25).toList();
    if (history.isNotEmpty) {
      sb.writeln();
      sb.writeln('Последние 25 из истории:');
      for (final e in history) {
        final t = e.time;
        sb.writeln(
          '  ${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')} '
          '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} — '
          '${e.track.artist} — ${e.track.title}',
        );
      }
    }

    final report = sb.toString();

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          'Статистика',
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SizedBox(
          width: double.maxFinite,
          height: 340,
          child: SingleChildScrollView(
            child: SelectableText(
              report,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 12,
                fontFamily: 'monospace',
                height: 1.5,
              ),
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: report));
              if (dialogContext.mounted) {
                ScaffoldMessenger.of(dialogContext).showSnackBar(
                  const SnackBar(
                    content: Text('Отчёт скопирован'),
                    duration: Duration(seconds: 2),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            },
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: Text(
              'Копировать',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          ),
          FilledButton(
            onPressed: () async {
              try {
                final dir = await getApplicationDocumentsDirectory();
                final stamp =
                    '${now.year}${now.month.toString().padLeft(2, '0')}'
                    '${now.day.toString().padLeft(2, '0')}_'
                    '${now.hour.toString().padLeft(2, '0')}'
                    '${now.minute.toString().padLeft(2, '0')}';
                final file = File('${dir.path}/neonwave_stats_$stamp.txt');
                await file.writeAsString(report);
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    SnackBar(
                      content: Text('Сохранено: ${file.path}'),
                      duration: const Duration(seconds: 4),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              } catch (e) {
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    SnackBar(
                      content: Text('Не удалось сохранить: $e'),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              }
            },
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.accent,
              foregroundColor: Colors.black,
            ),
            child: const Text(
              'Сохранить файл',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  static const String _backupFileName = 'neonwave_profile_backup.json';

  Map<String, dynamic> _uiBackup(
    UiStyleController uiStyle,
    PaletteController palette,
  ) =>
      <String, dynamic>{
        'style': uiStyle.style.name,
        'cinematicTheme': uiStyle.cinematicTheme.name,
        'paletteIndex': palette.index,
        'paletteLight': palette.light,
        if (palette.customEncoded != null)
          'paletteCustom': palette.customEncoded,
      };

  Future<File> _backupFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/$_backupFileName');
  }

  Future<void> _exportBackup(
    BuildContext context,
    PlayerProvider player,
    UiStyleController uiStyle,
    PaletteController palette,
  ) async {
    final json = player.exportProfileBackup(ui: _uiBackup(uiStyle, palette));
    String? savedPath;
    try {
      final file = await _backupFile();
      await file.writeAsString(json, flush: true);
      savedPath = file.path;
    } catch (_) {}
    await Clipboard.setData(ClipboardData(text: json));
    if (!context.mounted) return;
    showNeonSnack(
      context,
      savedPath != null
          ? 'Копия сохранена и скопирована в буфер'
          : 'Копия скопирована в буфер обмена',
      icon: Icons.backup_rounded,
      accent: AppTheme.accentGreen,
    );
  }

  Future<void> _importBackup(
    BuildContext context,
    PlayerProvider player,
    UiStyleController uiStyle,
    PaletteController palette,
  ) async {
    final controller = TextEditingController();
    String? fileJson;
    try {
      final file = await _backupFile();
      if (await file.exists()) fileJson = await file.readAsString();
    } catch (_) {}
    if (!context.mounted) {
      controller.dispose();
      return;
    }
    final source = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Восстановить профиль'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Данные объединяются с текущими: ничего не удаляется.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: controller,
              maxLines: 5,
              minLines: 3,
              decoration: const InputDecoration(
                hintText: 'Вставьте JSON резервной копии',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          if (fileJson != null)
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, fileJson),
              child: const Text('Из файла'),
            ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Из текста'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (source == null || source.isEmpty || !context.mounted) return;
    try {
      final result = await player.importProfileBackup(source);
      final ui = result.ui;
      if (ui != null) {
        final style = ui['style'];
        for (final s in PlayerUIStyle.values) {
          if (s.name == style) await uiStyle.setStyle(s);
        }
        final theme = ui['cinematicTheme'];
        for (final t in CinematicThemeMode.values) {
          if (t.name == theme) await uiStyle.setCinematicTheme(t);
        }
        palette.importBackup(
          index: (ui['paletteIndex'] as num?)?.toInt(),
          light: ui['paletteLight'] is bool ? ui['paletteLight'] as bool : null,
          customEncoded: ui['paletteCustom'] as String?,
        );
      }
      if (!context.mounted) return;
      showNeonSnack(
        context,
        result.describe(),
        icon: Icons.settings_backup_restore_rounded,
        accent: AppTheme.accentGreen,
      );
    } on FormatException catch (e) {
      if (!context.mounted) return;
      showNeonSnack(
        context,
        e.message,
        icon: Icons.error_outline_rounded,
        accent: AppTheme.accentPink,
      );
    }
  }

  void _showCustomPalette(BuildContext context, PaletteController palette) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setState) {
            final active = palette.active;
            final slots = <_PaletteSlotData>[
              _PaletteSlotData(
                'Основной',
                active.accent,
                (c) => palette.editSlot(accent: c),
              ),
              _PaletteSlotData(
                'Бирюзовый',
                active.accentCyan,
                (c) => palette.editSlot(accentCyan: c),
              ),
              _PaletteSlotData(
                'Розовый',
                active.accentPink,
                (c) => palette.editSlot(accentPink: c),
              ),
              _PaletteSlotData(
                'Зелёный',
                active.accentGreen,
                (c) => palette.editSlot(accentGreen: c),
              ),
              _PaletteSlotData(
                'Янтарный',
                active.accentAmber,
                (c) => palette.editSlot(accentAmber: c),
              ),
              _PaletteSlotData(
                'Фон',
                active.background,
                (c) => palette.editSlot(background: c),
              ),
            ];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Своя палитра',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Меняйте цвета — превью и весь плеер обновятся сразу',
                      style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                    ),
                    const SizedBox(height: 16),

                    // Живое превью
                    _PalettePreview(colors: active),
                    const SizedBox(height: 18),

                    // Круги цветов
                    Center(
                      child: Wrap(
                        spacing: 14,
                        runSpacing: 14,
                        alignment: WrapAlignment.center,
                        children: [
                          for (final slot in slots)
                            _PaletteCircle(
                              data: slot,
                              onTap: () => _pickColor(ctx, slot.color, (c) {
                                slot.apply(c);
                                setState(() {});
                              }),
                            ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 18),
                    Center(
                      child: TextButton.icon(
                        onPressed: () {
                          palette.resetCustom();
                          Navigator.of(ctx).pop();
                        },
                        icon: Icon(
                          Icons.restart_alt_rounded,
                          color: AppTheme.textMuted,
                          size: 18,
                        ),
                        label: Text(
                          'Сбросить к Neon',
                          style: TextStyle(
                            color: AppTheme.textMuted,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _pickColor(
    BuildContext sheetCtx,
    Color initial,
    ValueChanged<Color> onPick,
  ) {
    showDialog<Color>(
      context: sheetCtx,
      builder: (_) => ColorPickerDialog(initial: initial),
    ).then((c) {
      if (c != null) onPick(c);
    });
  }

  String _sortLabel(SortOrder order) {
    switch (order) {
      case SortOrder.title:
        return 'По названию';
      case SortOrder.artist:
        return 'По исполнителю';
      case SortOrder.dateAddedNew:
        return 'По дате добавления (новые)';
      case SortOrder.dateAddedOld:
        return 'По дате добавления (старые)';
      case SortOrder.duration:
        return 'По длительности';
    }
  }

  Future<void> _confirmMediaReset(
    BuildContext context,
    PlayerProvider player,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.cardBorder),
        ),
        title: Text(
          'Сбросить настройки медиатеки?',
          style: TextStyle(color: AppTheme.textPrimary),
        ),
        content: Text(
          'Будут очищены игнор-лист, папки назначения и карантина, '
          'авто-организация, журнал идемпотентности и отложенные переносы. '
          'Музыка, плейлисты, файлы на диске и журнал карантина не изменятся.',
          style: TextStyle(color: AppTheme.textMuted, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Сбросить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final ok = await player.resetMediaLibrarySettings();
    if (!context.mounted) return;
    showNeonSnack(
      context,
      ok
          ? 'Настройки медиатеки сброшены. Файлы не тронуты.'
          : 'Дождитесь завершения операции и повторите.',
      icon: ok ? Icons.restart_alt_rounded : Icons.hourglass_top_rounded,
      accent: ok ? AppTheme.accentLight : AppTheme.accentAmber,
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;

  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: AppTheme.accentCyan,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.5,
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  final Widget child;

  const _SettingsCard({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: child,
    );
  }
}

class _TileIcon extends StatelessWidget {
  final IconData icon;

  const _TileIcon(this.icon);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        gradient: AppTheme.primaryGradient,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, color: Colors.white, size: 20),
    );
  }
}

class _TileTitle extends StatelessWidget {
  final IconData icon;
  final String title;

  const _TileTitle({required this.icon, required this.title});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _TileIcon(icon),
        const SizedBox(width: 12),
        Text(
          title,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 15,
          ),
        ),
      ],
    );
  }
}

class _AppVersionTile extends StatefulWidget {
  const _AppVersionTile();

  @override
  State<_AppVersionTile> createState() => _AppVersionTileState();
}

class _AppVersionTileState extends State<_AppVersionTile> {
  late final Future<PackageInfo> _info = PackageInfo.fromPlatform();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<PackageInfo>(
      future: _info,
      builder: (context, snapshot) {
        final String version;
        if (snapshot.hasData) {
          final info = snapshot.data!;
          version = 'Версия ${info.version} (${info.buildNumber})';
        } else if (snapshot.hasError) {
          version = 'Версия: локальная сборка';
        } else {
          version = 'Версия…';
        }
        return ListTile(
          leading: const _TileIcon(Icons.apps_rounded),
          title: Text(
            'NeonWave',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.bold,
              fontSize: 16,
            ),
          ),
          subtitle: Text(
            'Локальный музыкальный плеер\n$version',
            style: TextStyle(
              color: AppTheme.textMuted,
              fontSize: 13,
              height: 1.4,
            ),
          ),
        );
      },
    );
  }
}

class _StyleChoice extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  const _StyleChoice({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '$label. $subtitle',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          height: 60,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.accent.withValues(alpha: 0.16)
                : AppTheme.surfaceLight,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? AppTheme.accent.withValues(alpha: 0.65)
                  : AppTheme.cardBorder,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 19,
                color: selected ? AppTheme.accentLight : AppTheme.textMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected
                            ? AppTheme.textPrimary
                            : AppTheme.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected
                            ? AppTheme.accentLight
                            : AppTheme.textMuted,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                Icon(
                  Icons.check_circle_rounded,
                  size: 16,
                  color: AppTheme.accentLight,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PaletteCard extends StatelessWidget {
  final List<Color> gradientColors;
  final String name;
  final bool selected;
  final VoidCallback onTap;

  const _PaletteCard({
    required this.gradientColors,
    required this.name,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: gradientColors,
              ),
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: selected ? AppTheme.accentLight : AppTheme.cardBorder,
                width: selected ? 2.5 : 1,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: gradientColors.first.withValues(alpha: 0.35),
                        blurRadius: 10,
                      ),
                    ]
                  : null,
            ),
            child: selected
                ? const Icon(Icons.check_rounded, color: Colors.white, size: 22)
                : null,
          ),
          const SizedBox(height: 6),
          Text(
            name,
            style: TextStyle(
              color: selected ? AppTheme.textPrimary : AppTheme.textMuted,
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _PaletteSlotData {
  final String label;
  final Color color;
  final ValueChanged<Color> apply;

  const _PaletteSlotData(this.label, this.color, this.apply);
}

class _PaletteCircle extends StatelessWidget {
  final _PaletteSlotData data;
  final VoidCallback onTap;

  const _PaletteCircle({required this.data, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: data.color,
              border: Border.all(
                color: AppTheme.textSecondary.withValues(
                  alpha: AppTheme.textSecondary.a * (0.55),
                ),
                width: 2,
              ),
              boxShadow: [
                BoxShadow(
                  color: data.color.withValues(alpha: data.color.a * (0.45)),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: const Icon(
              Icons.edit_rounded,
              color: Colors.white70,
              size: 16,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            data.label,
            style: TextStyle(
              color: AppTheme.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _PalettePreview extends StatelessWidget {
  final PaletteColors colors;

  const _PalettePreview({required this.colors});

  @override
  Widget build(BuildContext context) {
    final onBg = colors.background.computeLuminance() > 0.5
        ? Colors.black
        : Colors.white;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.background,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.cardBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: colors.accent.withValues(alpha: colors.accent.a * (0.25)),
            blurRadius: 18,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [colors.accent, colors.accentCyan],
                  ),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: colors.accent.withValues(
                        alpha: colors.accent.a * (0.4),
                      ),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.music_note_rounded,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Название трека',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: onBg,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Исполнитель',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.accentLight, fontSize: 11),
                    ),
                  ],
                ),
              ),
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [colors.accentPink, colors.accent],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: colors.accentPink.withValues(
                        alpha: colors.accentPink.a * (0.45),
                      ),
                      blurRadius: 10,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 24,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: 0.42,
              minHeight: 4,
              backgroundColor: colors.accentCyan.withValues(
                alpha: colors.accentCyan.a * (0.15),
              ),
              valueColor: AlwaysStoppedAnimation<Color>(colors.accent),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _chip(colors.accentGreen, 'X-Boost'),
              _chip(colors.accentAmber, 'Таймер'),
              _chip(colors.accentCyan, 'Эквалайзер'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _chip(Color c, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.withValues(alpha: c.a * (0.7))),
        color: c.withValues(alpha: c.a * (0.12)),
      ),
      child: Text(
        label,
        style: TextStyle(color: c, fontSize: 10, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Пикер темы Cinematic: Auto (цвета обложки) + 5 фиксированных.
class _CinematicThemePicker extends StatelessWidget {
  final UiStyleController uiStyle;

  const _CinematicThemePicker({required this.uiStyle});

  @override
  Widget build(BuildContext context) {
    final current = uiStyle.cinematicTheme;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: CinematicThemeMode.values.map((mode) {
        final selected = current == mode;
        final isAuto = mode == CinematicThemeMode.auto;
        final colors = isAuto
            ? const [Color(0xFFA855F7), Color(0xFF06B6D4)]
            : cinematicThemeColors[mode]!;
        return GestureDetector(
          onTap: () => uiStyle.setCinematicTheme(mode),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: colors,
                  ),
                  border: Border.all(
                    color: selected
                        ? AppTheme.textPrimary
                        : AppTheme.cardBorder,
                    width: selected ? 2.5 : 1,
                  ),
                  boxShadow: selected
                      ? [
                          BoxShadow(
                            color: colors[0].withValues(
                              alpha: colors[0].a * 0.45,
                            ),
                            blurRadius: 12,
                          ),
                        ]
                      : null,
                ),
                child: isAuto
                    ? const Icon(
                        Icons.auto_awesome_rounded,
                        color: Colors.white,
                        size: 20,
                      )
                    : null,
              ),
              const SizedBox(height: 4),
              Text(
                cinematicThemeNames[mode]!,
                style: TextStyle(
                  color: selected
                      ? AppTheme.textPrimary
                      : AppTheme.textMuted,
                  fontSize: 11,
                  fontWeight:
                      selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }
}

/// Переключатель временного диагностического kill-switch.
class _DebugSwitch extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _DebugSwitch({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      secondary: _TileIcon(icon),
      title: Text(
        title,
        style: TextStyle(
          color: AppTheme.textPrimary,
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
      ),
      value: value,
      activeThumbColor: AppTheme.accentPink,
      onChanged: onChanged,
    );
  }
}

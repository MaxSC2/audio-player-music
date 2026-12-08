import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format_bytes.dart';
import '../../models/auto_organizer.dart';
import '../../providers/player_provider.dart';
import '../../services/media_organizer_service.dart';
import '../../ui/theme.dart';
import '../../widgets/neon_snack.dart';
import 'ignore_rules_screen.dart';

/// Настройки авто-организации медиатеки.
///
/// По умолчанию режим выключен. Включение требует явного подтверждения:
/// пользователь видит, сколько файлов подходит, и понимает, что «Перенести»
/// на Android означает копирование + системное подтверждение удаления.
class AutoOrganizerScreen extends StatefulWidget {
  const AutoOrganizerScreen({super.key});

  static Future<void> open(BuildContext context) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AutoOrganizerScreen()),
    );
  }

  @override
  State<AutoOrganizerScreen> createState() => _AutoOrganizerScreenState();
}

class _AutoOrganizerScreenState extends State<AutoOrganizerScreen> {
  static final MediaOrganizerService _service = MediaOrganizerService.instance;

  StreamSubscription<OrganizerProgress>? _progressSub;
  OrganizerProgress? _progress;
  bool _runningNow = false;
  bool _pickingFolder = false;

  @override
  void initState() {
    super.initState();
    _service.ensureHandler();
    _progressSub = _service.progress.listen((progress) {
      if (!mounted) return;
      final autoRunning = context.read<PlayerProvider>().autoOrganizerRunning;
      if (!_runningNow && !autoRunning) return;
      setState(() => _progress = progress);
    });
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final settings = player.autoOrganizerSettings;
    final destination = player.organizerDestinationName;

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(title: const Text('Авто-организация')),
      body: ListView(
        padding: EdgeInsets.only(
          top: 12,
          bottom: 28 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: [
          _buildDestination(player, destination),
          const SizedBox(height: 12),
          _buildMode(player, settings),
          if (settings.mode != AutoOrganizerMode.off) ...[
            const SizedBox(height: 12),
            _buildBehaviour(player, settings),
            const SizedBox(height: 12),
            _buildFilters(player, settings),
            const SizedBox(height: 12),
            _buildRunCard(player, settings),
            const SizedBox(height: 12),
            _buildSafety(player, settings),
            const SizedBox(height: 12),
            _buildLedger(player),
          ],
          const SizedBox(height: 16),
          _buildFooter(player),
        ],
      ),
    );
  }

  Widget _buildDestination(PlayerProvider player, String? destination) {
    return _Section(
      title: 'Папка назначения',
      icon: Icons.folder_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: _pickingFolder ? null : () => _pickFolder(player),
            child: Container(
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: AppTheme.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: destination == null
                      ? AppTheme.accentAmber.withValues(alpha: 0.6)
                      : AppTheme.cardBorder,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    destination == null
                        ? Icons.folder_off_rounded
                        : Icons.folder_rounded,
                    color: destination == null
                        ? AppTheme.accentAmber
                        : AppTheme.accent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      destination ?? 'Папка не выбрана',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (_pickingFolder)
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Icon(Icons.chevron_right_rounded,
                        color: AppTheme.textMuted),
                ],
              ),
            ),
          ),
          if (destination == null) ...[
            const SizedBox(height: 8),
            Text(
              'Без папки авто-режим не запускается. Доступ к папке сохраняется '
              'после перезапуска приложения.',
              style: TextStyle(
                color: AppTheme.textMuted,
                fontSize: 11,
                height: 1.35,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMode(PlayerProvider player, AutoOrganizerSettings settings) {
    return _Section(
      title: 'Режим',
      icon: Icons.settings_suggest_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<AutoOrganizerMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: AutoOrganizerMode.off,
                icon: Icon(Icons.block_rounded, size: 16),
                label: Text('Выкл'),
              ),
              ButtonSegment(
                value: AutoOrganizerMode.copy,
                icon: Icon(Icons.copy_rounded, size: 16),
                label: Text('Копировать'),
              ),
              ButtonSegment(
                value: AutoOrganizerMode.move,
                icon: Icon(Icons.drive_file_move_rounded, size: 16),
                label: Text('Перенести'),
              ),
            ],
            selected: {settings.mode},
            onSelectionChanged: player.autoOrganizerRunning || _pickingFolder
                ? null
                : (value) => _selectMode(player, value.first),
          ),
          const SizedBox(height: 10),
          Text(
            switch (settings.mode) {
              AutoOrganizerMode.off =>
                'Файлы не перемещаются и не копируются автоматически.',
              AutoOrganizerMode.copy =>
                'Подходящие файлы копируются в папку назначения. Оригиналы '
                    'остаются на месте.',
              AutoOrganizerMode.move =>
                'Файлы сначала копируются и проверяются по размеру и SHA-256. '
                    'Затем Android одним системным диалогом подтверждает '
                    'удаление источников. Отмена оставит и копии, и оригиналы.',
            },
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 11,
              height: 1.4,
            ),
          ),
          if (!player.systemDeleteConfirmationSupported) ...[
            const SizedBox(height: 8),
            Text(
              'Перенос недоступен: на этой версии Android нет системного '
              'подтверждения удаления. Доступно копирование — оригиналы '
              'останутся на месте.',
              style: TextStyle(
                color: AppTheme.accentAmber,
                fontSize: 11,
                height: 1.4,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBehaviour(
    PlayerProvider player,
    AutoOrganizerSettings settings,
  ) {
    return _Section(
      title: 'Что и когда обрабатывать',
      icon: Icons.tune_rounded,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          SwitchListTile(
            value: settings.onlyNew,
            activeTrackColor: AppTheme.accent,
            title: Text(
              'Только новые файлы',
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
            ),
            subtitle: Text(
              'Журнал обработанных источников не даёт копировать одно и то же '
              'при каждом скане. Отключите, чтобы повторно проверять всю '
              'медиатеку.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
            onChanged: player.autoOrganizerRunning
                ? null
                : (value) => player.updateAutoOrganizerSettings(
                      settings.copyWith(onlyNew: value),
                    ),
          ),
          Divider(height: 1, color: AppTheme.cardBorder),
          SwitchListTile(
            value: settings.runOnRefresh,
            activeTrackColor: AppTheme.accent,
            title: Text(
              'Запускать после обновления медиатеки',
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
            ),
            subtitle: Text(
              'Включая запуск приложения. Новые события MediaStore '
              'объединяются с задержкой, чтобы не запускать операцию дважды.',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
            onChanged: player.autoOrganizerRunning
                ? null
                : (value) => player.updateAutoOrganizerSettings(
                      settings.copyWith(runOnRefresh: value),
                    ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilters(
    PlayerProvider player,
    AutoOrganizerSettings settings,
  ) {
    final disabled = player.autoOrganizerRunning;
    return _Section(
      title: 'Фильтры',
      icon: Icons.filter_alt_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Минимальная длительность',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          DropdownButtonFormField<int>(
            initialValue: settings.minDurationMs,
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(value: 0, child: Text('Без ограничения')),
              DropdownMenuItem(value: 30000, child: Text('30 секунд')),
              DropdownMenuItem(value: 60000, child: Text('1 минута')),
              DropdownMenuItem(value: 180000, child: Text('3 минуты')),
              DropdownMenuItem(value: 300000, child: Text('5 минут')),
            ],
            onChanged: disabled
                ? null
                : (value) => player.updateAutoOrganizerSettings(
                      settings.copyWith(minDurationMs: value ?? 0),
                    ),
          ),
          const SizedBox(height: 14),
          Text(
            'Расширения',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              FilterChip(
                label: const Text('Все'),
                selected: settings.extensions.isEmpty,
                onSelected: disabled
                    ? null
                    : (_) => player.updateAutoOrganizerSettings(
                          settings.copyWith(extensions: const <String>{}),
                        ),
              ),
              for (final extension in AutoOrganizerSettings.knownExtensions)
                FilterChip(
                  label: Text(extension.toUpperCase()),
                  selected: settings.extensions.contains(extension),
                  onSelected: disabled
                      ? null
                      : (selected) {
                          final next = <String>{...settings.extensions};
                          if (selected) {
                            next.add(extension);
                          } else {
                            next.remove(extension);
                          }
                          player.updateAutoOrganizerSettings(
                            settings.copyWith(extensions: next),
                          );
                        },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Игнор-лист применяется всегда: скрытые папки и файлы не попадают '
            'ни в авто-режим, ни в очередь плеера.',
            style: TextStyle(
              color: AppTheme.textMuted,
              fontSize: 11,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRunCard(PlayerProvider player, AutoOrganizerSettings settings) {
    final running = player.autoOrganizerRunning || _runningNow;
    final eligible = player.autoOrganizerCandidateCount();
    final pending = player.autoOrganizerPendingMoves;
    final lastRun = settings.lastRunAt;
    final lastLabel = lastRun == null ? null : _formatTime(lastRun);
    return _Section(
      title: 'Запуск',
      icon: Icons.play_circle_outline_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Подходит файлов: $eligible',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (pending > 0) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.accentAmber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppTheme.accentAmber.withValues(alpha: 0.45),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Ожидают удаления источников: $pending',
                    style: TextStyle(
                      color: AppTheme.accentAmber,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Копии уже созданы и проверены. Оригиналы пока остаются '
                    'в библиотеке: Android ждёт подтверждения. Если приложение '
                    'закрывалось, журнал ожидания сохранён.',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 11,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: running
                            ? null
                            : () => _continuePending(player),
                        icon: const Icon(Icons.delete_sweep_outlined, size: 17),
                        label: const Text('Подтвердить удаление'),
                      ),
                      TextButton(
                        onPressed: running
                            ? null
                            : () => _discardPending(player),
                        child: const Text('Оставить оригиналы'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (lastLabel != null) ...[
            const SizedBox(height: 4),
            Text(
              'Последний запуск: $lastLabel',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
          ],
          if (settings.lastResult != null) ...[
            const SizedBox(height: 4),
            Text(
              settings.lastResult!,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ],
          if (running) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: _progress?.fraction,
                minHeight: 7,
                backgroundColor: AppTheme.surfaceLight,
                color: AppTheme.accent,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _progress == null || _progress!.total == 0
                  ? 'Подготовка…'
                  : 'Обработано ${_progress!.done} из ${_progress!.total}',
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: running || eligible == 0 || pending > 0
                      ? null
                      : () => _runNow(player),
                  icon: running
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.play_arrow_rounded, size: 18),
                  label: Text(running ? 'Выполняется…' : 'Запустить сейчас'),
                ),
              ),
            ],
          ),
          if (pending > 0) ...[
            const SizedBox(height: 6),
            Text(
              'Новые файлы можно обработать после подтверждения удаления '
              'или после отказа от него.',
              style: TextStyle(
                color: AppTheme.textMuted,
                fontSize: 11,
                height: 1.35,
              ),
            ),
          ],
          if (player.autoMovePaused && pending == 0) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.accentAmber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                'Удаление источников отменено. Авто-перенос приостановлен, '
                'чтобы не показывать диалог на каждом скане. Копии сохранены. '
                'Нажмите «Запустить сейчас», чтобы повторить подтверждение.',
                style: TextStyle(
                  color: AppTheme.accentAmber,
                  fontSize: 11,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSafety(PlayerProvider player, AutoOrganizerSettings settings) {
    return _Section(
      title: 'Безопасность',
      icon: Icons.shield_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _bullet(
            'Перед записью проверяется размер, после записи — SHA-256 копии.',
          ),
          _bullet(
            'Файл с тем же именем и размером не копируется повторно.',
          ),
          _bullet(
            'Текущий трек по умолчанию откладывается до следующего запуска.',
          ),
          _bullet(
            settings.mode == AutoOrganizerMode.move
                ? 'Источники удаляются только после системного подтверждения '
                    'Android. Отмена не теряет файлы.'
                : 'Оригиналы не удаляются: режим только копирует.',
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => IgnoreRulesScreen.open(context),
              icon: const Icon(Icons.visibility_off_rounded, size: 16),
              label: Text('Игнор-лист (${player.ignoreRules.length})'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLedger(PlayerProvider player) {
    return _Section(
      title: 'Журнал',
      icon: Icons.fact_check_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Обработано источников: ${player.organizerLedgerSize}',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Журнал привязан к папке назначения и очищается при её смене. '
            'Сброс заставит авто-режим заново проверить файлы; уже '
            'существующие копии не будут созданы повторно.',
            style: TextStyle(
              color: AppTheme.textMuted,
              fontSize: 11,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: player.autoOrganizerRunning
                  ? null
                  : () => _confirmResetLedger(player),
              icon: const Icon(Icons.restart_alt_rounded, size: 16),
              label: const Text('Сбросить журнал'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(PlayerProvider player) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Text(
        'Авто-режим — это удобство, а не обязательная функция. '
        'Ручной сбор в одну папку доступен на экране «Собрать в одну папку»: '
        'там можно выбрать отдельные треки или все сразу.',
        style: TextStyle(
          color: AppTheme.textMuted,
          fontSize: 11,
          height: 1.4,
        ),
      ),
    );
  }

  Widget _bullet(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Icon(Icons.check_circle_outline_rounded,
                size: 14, color: AppTheme.accentGreen),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickFolder(PlayerProvider player) async {
    if (_pickingFolder) return;
    setState(() => _pickingFolder = true);
    try {
      final folder = await _service.pickFolder();
      if (!mounted || folder == null) return;
      await player.setOrganizerDestination(
        folder.uri,
        folder.display.isEmpty ? folder.name : folder.display,
      );
      if (!mounted) return;
      showNeonSnack(
        context,
        'Папка: ${folder.display.isEmpty ? folder.name : folder.display}',
        icon: Icons.folder_rounded,
        accent: AppTheme.accentCyan,
      );
    } finally {
      if (mounted) setState(() => _pickingFolder = false);
    }
  }

  Future<void> _selectMode(
    PlayerProvider player,
    AutoOrganizerMode mode,
  ) async {
    if (mode == player.autoOrganizerSettings.mode) return;
    if (mode == AutoOrganizerMode.off) {
      await player.setAutoOrganizerMode(AutoOrganizerMode.off);
      return;
    }
    if (mode == AutoOrganizerMode.move &&
        !player.systemDeleteConfirmationSupported) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Перенос недоступен'),
          content: const Text(
            'На этой версии Android приложение не может запросить системное '
            'подтверждение удаления. Без него авто-перенос удалял бы '
            'источники молча — это небезопасно.\n\n'
            'Выберите «Копировать»: оригиналы останутся на месте. Перенести '
            'файлы вручную можно через файловый менеджер.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Понятно'),
            ),
          ],
        ),
      );
      return;
    }
    final settings = player.autoOrganizerSettings;
    if (!settings.previewAcknowledged) {
      final eligible = player.autoOrganizerCandidateCount();
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(mode == AutoOrganizerMode.move
              ? 'Включить авто-перенос?'
              : 'Включить авто-копирование?'),
          content: Text(
            'Сейчас под фильтры подходит файлов: $eligible.\n\n'
            '${mode == AutoOrganizerMode.move ? 'Файлы будут скопированы и '
                'проверены. Затем Android попросит подтвердить удаление '
                'источников. Если отменить — останутся и копии, и оригиналы. '
                'Молчаливого удаления на Android нет.\n\n' : 'Оригиналы '
                'останутся на месте.\n\n'}'
            'Первый запуск обработает все подходящие файлы; дальше журнал '
            'не даст копировать уже обработанное. Запуск происходит после '
            'обновления медиатеки и при запуске приложения, либо вручную.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(mode == AutoOrganizerMode.move
                  ? 'Включить перенос'
                  : 'Включить копирование'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await player.setAutoOrganizerPreviewAcknowledged(true);
    }
    await player.setAutoOrganizerMode(mode);
    if (!mounted) return;
    if (player.organizerDestinationUri == null) {
      showNeonSnack(
        context,
        'Выберите папку назначения — без неё авто-режим не запускается',
        icon: Icons.folder_off_rounded,
        accent: AppTheme.accentAmber,
      );
    }
  }

  Future<void> _runNow(PlayerProvider player) async {
    if (_runningNow || player.autoOrganizerRunning) return;
    if (player.organizerDestinationUri == null) {
      showNeonSnack(
        context,
        'Сначала выберите папку назначения',
        icon: Icons.folder_off_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final settings = player.autoOrganizerSettings;
    final candidates = player.autoOrganizerCandidates();
    final count = candidates.length;
    if (player.autoOrganizerPendingMoves > 0) {
      showNeonSnack(
        context,
        'Сначала подтвердите удаление источников или оставьте оригиналы.',
        icon: Icons.hourglass_top_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    if (count == 0) {
      showNeonSnack(
        context,
        settings.onlyNew
            ? 'Новых файлов нет. Отключите «Только новые файлы» или сбросьте журнал.'
            : 'Под текущие фильтры не подходит ни один файл',
        icon: Icons.info_outline_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final move = settings.mode == AutoOrganizerMode.move;
    if (move && !player.systemDeleteConfirmationSupported) {
      showNeonSnack(
        context,
        'Перенос недоступен: на этой версии Android нет системного '
        'подтверждения удаления. Включите копирование.',
        icon: Icons.info_outline_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final bytes = candidates.fold<int>(
      0,
      (sum, track) => sum + (track.size ?? 0),
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(move ? 'Запустить перенос?' : 'Запустить копирование?'),
        content: Text(
          'Файлов: $count · ${formatBytes(bytes)}\n\n'
          '${move ? 'После проверки копий Android попросит подтвердить '
              'удаление источников.' : 'Оригиналы останутся на месте.'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(move ? 'Запустить' : 'Копировать'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _runningNow = true;
      _progress = null;
    });
    try {
      final summary = await player.runAutoOrganizer(manual: true);
      if (!mounted || summary == null) return;
      showNeonSnack(
        context,
        summary.describe(),
        icon: summary.ok
            ? Icons.check_circle_outline_rounded
            : Icons.error_outline_rounded,
        accent: summary.ok ? AppTheme.accentCyan : AppTheme.accentPink,
      );
    } finally {
      if (mounted) {
        setState(() {
          _runningNow = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _continuePending(PlayerProvider player) async {
    if (_runningNow || player.autoOrganizerRunning) return;
    final pending = player.autoOrganizerPendingMoves;
    if (pending == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Подтвердить удаление?'),
        content: Text(
          'Android покажет системный запрос на удаление $pending '
          '${_pluralFiles(pending)}.\n\n'
          'Копии уже созданы и проверены в папке назначения. Если отменить '
          'системный запрос, оригиналы останутся в библиотеке, а копии — '
          'в папке. Ничего не потеряется.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Продолжить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _runningNow = true;
      _progress = null;
    });
    try {
      final summary = await player.resolvePendingMoves();
      if (!mounted) return;
      if (summary == null) {
        showNeonSnack(
          context,
          'Не удалось начать удаление: возможно, другая операция уже идёт.',
          icon: Icons.info_outline_rounded,
          accent: AppTheme.accentAmber,
        );
        return;
      }
      final message = summary.requested == 0
          ? 'Отложенных удалений больше нет'
          : summary.describe();
      showNeonSnack(
        context,
        message,
        icon: summary.ok
            ? Icons.check_circle_outline_rounded
            : Icons.error_outline_rounded,
        accent: summary.ok ? AppTheme.accentCyan : AppTheme.accentPink,
      );
    } finally {
      if (mounted) {
        setState(() {
          _runningNow = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _discardPending(PlayerProvider player) async {
    final pending = player.autoOrganizerPendingMoves;
    if (pending == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Оставить оригиналы?'),
        content: Text(
          'Отложенное удаление $pending ${_pluralFiles(pending)} будет '
          'отменено. Оригиналы останутся в библиотеке, копии — в папке '
          'назначения. Авто-перенос возобновится.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Назад'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Оставить оригиналы'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await player.discardPendingMoves();
    if (!mounted) return;
    showNeonSnack(
      context,
      'Оригиналы оставлены в библиотеке',
      icon: Icons.check_circle_outline_rounded,
      accent: AppTheme.accentCyan,
    );
  }

  static String _pluralFiles(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod10 == 1 && mod100 != 11) return 'файл';
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
      return 'файла';
    }
    return 'файлов';
  }

  Future<void> _confirmResetLedger(PlayerProvider player) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Сбросить журнал?'),
        content: const Text(
          'Авто-режим заново проверит все подходящие файлы. Копии, которые '
          'уже есть в папке с тем же именем и размером, не будут созданы '
          'повторно.',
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
    if (confirmed != true || !mounted) return;
    await player.resetAutoOrganizerLedger();
    if (!mounted) return;
    showNeonSnack(
      context,
      'Журнал очищен',
      icon: Icons.restart_alt_rounded,
      accent: AppTheme.accentCyan,
    );
  }

  static String _formatTime(int millis) {
    final date = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(date.day)}.${two(date.month)}.${date.year} '
        '${two(date.hour)}:${two(date.minute)}';
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.icon,
    required this.child,
    this.padding = const EdgeInsets.all(14),
  });

  final String title;
  final IconData icon;
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Container(
        decoration: BoxDecoration(
          color: AppTheme.surfaceLight,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.cardBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
              child: Row(
                children: [
                  Icon(icon, size: 17, color: AppTheme.accent),
                  const SizedBox(width: 8),
                  Text(
                    title,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
            Padding(padding: padding, child: child),
          ],
        ),
      ),
    );
  }
}

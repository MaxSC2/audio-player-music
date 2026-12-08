import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format_bytes.dart';
import '../../models/media_operation.dart';
import '../../models/quarantine_entry.dart';
import '../../providers/player_provider.dart';
import '../../services/media_organizer_service.dart';
import '../../ui/theme.dart';
import '../../widgets/neon_snack.dart';

/// Журнал карантина дублей: возврат копий и очистка журнала.
///
/// Экран не удаляет файлы из папки карантина. «Вернуть» копирует выбранные
/// записи в SAF-папку, выбранную пользователем, и оставляет карантинные копии
/// на месте. «Забыть журнал» удаляет только записи, а не файлы.
class QuarantineScreen extends StatefulWidget {
  const QuarantineScreen({super.key});

  static Future<void> open(BuildContext context) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const QuarantineScreen()),
    );
  }

  @override
  State<QuarantineScreen> createState() => _QuarantineScreenState();
}

class _QuarantineScreenState extends State<QuarantineScreen> {
  final MediaOrganizerService _service = MediaOrganizerService.instance;
  StreamSubscription<OrganizerProgress>? _progressSub;
  OrganizerProgress? _progress;
  bool _busy = false;
  bool _cancelling = false;

  @override
  void initState() {
    super.initState();
    _progressSub = _service.progress.listen((progress) {
      if (!mounted || !_busy) return;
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
    final entries = player.quarantineEntries;

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('Карантин дублей'),
        actions: [
          IconButton(
            tooltip: 'Импортировать manifest',
            onPressed: _busy ? null : () => _importManifest(player),
            icon: const Icon(Icons.file_open_rounded),
          ),
          if (entries.isNotEmpty && !_busy)
            TextButton(
              onPressed: () => _clearManifest(player),
              child: const Text('Забыть журнал'),
            ),
        ],
      ),
      body: Column(
        children: [
          if (_busy) _buildProgress(),
          Expanded(
            child: entries.isEmpty
                ? _buildEmpty(player)
                : ListView(
                    padding: EdgeInsets.only(
                      top: 8,
                      bottom: 24 + MediaQuery.viewPaddingOf(context).bottom,
                    ),
                    children: [
                      _buildInfoCard(),
                      _buildActions(player, entries),
                      for (final entry in entries)
                        _QuarantineTile(
                          entry: entry,
                          enabled: !_busy,
                          onRestore: () => _restore(player, <QuarantineEntry>[
                            entry,
                          ]),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildProgress() {
    final progress = _progress;
    final total = progress?.total ?? 0;
    final done = progress?.done ?? 0;
    return Column(
      children: [
        LinearProgressIndicator(
          value: progress?.fraction,
          minHeight: 3,
          backgroundColor: AppTheme.card,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  total > 0
                      ? 'Возвращаем $done из $total…'
                      : 'Готовим возврат…',
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
              TextButton(
                onPressed: _cancelling
                    ? null
                    : () async {
                        setState(() => _cancelling = true);
                        await _service.cancel();
                      },
                child: Text(_cancelling ? 'Останавливаем…' : 'Остановить'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEmpty(PlayerProvider player) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.inventory_2_outlined,
              size: 48,
              color: AppTheme.textMuted,
            ),
            const SizedBox(height: 14),
            Text(
              'Журнал карантина пуст',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'После переноса дублей в карантин здесь появятся записи. '
              'Файлы в папке карантина не удаляются. Если журнал потерян, '
              'импортируйте manifest.json из папки карантина.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 12,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () => _importManifest(player),
              icon: const Icon(Icons.file_open_rounded, size: 18),
              label: const Text('Импортировать manifest'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoCard() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.surfaceLight,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, color: AppTheme.accentCyan),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '«Вернуть» копирует файлы из карантина в выбранную папку и '
              'проверяет SHA-256. Копии в карантине остаются на месте. '
              '«Импортировать manifest» восстанавливает журнал из папки, '
              '«Забыть журнал» удаляет только записи.',
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActions(
    PlayerProvider player,
    List<QuarantineEntry> entries,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: _busy ? null : () => _restore(player, entries),
              icon: const Icon(Icons.restore_rounded, size: 18),
              label: Text('Вернуть все (${entries.length})'),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _restore(
    PlayerProvider player,
    List<QuarantineEntry> entries,
  ) async {
    if (_busy || entries.isEmpty) return;
    if (player.organizerBusy) {
      showNeonSnack(
        context,
        'Другая операция с папками уже выполняется. Повторите позже.',
        icon: Icons.hourglass_top_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final folder = await _service.pickFolder();
    if (!mounted || folder == null) return;

    final files = <Map<String, Object?>>[
      for (var i = 0; i < entries.length; i++)
        <String, Object?>{
          'id': i + 1,
          'uri': entries[i].quarantineUri,
          'path': '',
          'name': entries[i].fileName.trim().isEmpty
              ? entries[i].displayName
              : entries[i].fileName,
          'size': entries[i].size,
        },
    ];

    setState(() {
      _busy = true;
      _cancelling = false;
      _progress = null;
    });
    player.setManualOrganizerRunning(true);
    late final OrganizerCopyReport report;
    try {
      report = await _service.copyTracks(
        treeUri: folder.uri,
        files: files,
      );
    } finally {
      player.setManualOrganizerRunning(false);
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;

    unawaited(player.refreshLibrary());
    await player.recordMediaOperation(
      MediaOperation.now(
        kind: MediaOperationKind.restore,
        requested: entries.length,
        copied: report.copied.length,
        skipped: report.skipped.length,
        failed: report.failed.length,
        bytes: entries.fold<int>(0, (sum, entry) => sum + entry.size),
        destination: folder.display.isEmpty ? folder.name : folder.display,
        error: report.ok ? null : (report.error ?? 'copy_failed'),
        cancelled: report.cancelled,
      ),
    );
    if (!mounted) return;
    await _showReport(report, entries.length, folder.display);
  }

  Future<void> _showReport(
    OrganizerCopyReport report,
    int requested,
    String destination,
  ) async {
    final lines = <String>[
      'Назначение: $destination',
      if (report.error == 'permission')
        'Нет доступа к папке назначения. Выберите её заново.'
      else if (report.error != null)
        'Ошибка: ${report.error}'
      else ...[
        'Скопировано обратно: ${report.copied.length} из $requested',
        if (report.skipped.isNotEmpty)
          'Уже было в папке (SHA-256 совпал): ${report.skipped.length}',
        if (report.failed.isNotEmpty) 'Ошибок: ${report.failed.length}',
        if (report.cancelled) 'Операция остановлена.',
        'Копии в карантине не удалены.',
      ],
    ];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(report.ok ? 'Возврат из карантина' : 'Не удалось вернуть'),
        content: Text(lines.join('\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  Future<void> _importManifest(PlayerProvider player) async {
    if (_busy) return;
    if (player.organizerBusy) {
      showNeonSnack(
        context,
        'Другая операция с папками уже выполняется. Повторите позже.',
        icon: Icons.hourglass_top_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final folder = await _service.pickFolder();
    if (!mounted || folder == null) return;
    final raw = await _service.readQuarantineManifest(treeUri: folder.uri);
    if (!mounted) return;
    final folderName = folder.display.isEmpty ? folder.name : folder.display;
    final imported = <QuarantineEntry>[];
    for (final item in raw) {
      final entry = QuarantineEntry.fromManifestJson(
        item,
        folderName: folderName,
      );
      if (entry != null) imported.add(entry);
    }
    if (imported.isEmpty) {
      showNeonSnack(
        context,
        'manifest.json не найден или пуст. Выберите папку карантина.',
        icon: Icons.file_open_outlined,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    await player.addQuarantineEntries(imported);
    await player.recordMediaOperation(
      MediaOperation.now(
        kind: MediaOperationKind.importManifest,
        requested: raw.length,
        copied: imported.length,
        skipped:
            raw.length > imported.length ? raw.length - imported.length : 0,
        destination: folderName,
      ),
    );
    if (!mounted) return;
    showNeonSnack(
      context,
      'Импортировано записей: ${imported.length}. Файлы не тронуты.',
      icon: Icons.file_download_done_rounded,
      accent: AppTheme.accentCyan,
    );
  }

  Future<void> _clearManifest(PlayerProvider player) async {
    if (_busy || player.quarantineEntryCount == 0) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Забыть журнал карантина?'),
        content: Text(
          'Будет удалено записей: ${player.quarantineEntryCount}. Файлы в '
          'папке карантина останутся на месте. Вернуть их через приложение '
          'после этого будет нельзя.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Забыть'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final removed = player.quarantineEntryCount;
    await player.clearQuarantineManifest();
    await player.recordMediaOperation(
      MediaOperation.now(
        kind: MediaOperationKind.forgetManifest,
        requested: removed,
        deleted: removed,
      ),
    );
    if (!mounted) return;
    showNeonSnack(
      context,
      'Журнал карантина очищен. Файлы не тронуты.',
      icon: Icons.delete_sweep_outlined,
      accent: AppTheme.accentAmber,
    );
  }
}

class _QuarantineTile extends StatelessWidget {
  const _QuarantineTile({
    required this.entry,
    required this.enabled,
    required this.onRestore,
  });

  final QuarantineEntry entry;
  final bool enabled;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final source = entry.originalPath.trim().isNotEmpty
        ? entry.originalPath.trim()
        : entry.originalUri.trim();
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: ListTile(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        leading: Icon(
          Icons.audio_file_rounded,
          color: AppTheme.accentCyan,
        ),
        title: Text(
          entry.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          [
            if (source.isNotEmpty) source,
            [
              if (entry.size > 0) formatBytes(entry.size),
              if (entry.movedAt > 0) _formatDate(entry.movedAt),
              if (entry.folderName.trim().isNotEmpty) entry.folderName,
            ].join(' · '),
          ].join('\n'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textMuted,
            fontSize: 11,
            height: 1.35,
          ),
        ),
        trailing: IconButton(
          tooltip: 'Вернуть в папку',
          onPressed: enabled ? onRestore : null,
          icon: const Icon(Icons.restore_rounded),
        ),
      ),
    );
  }

  static String _formatDate(int milliseconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(date.day)}.${two(date.month)}.${date.year} '
        '${two(date.hour)}:${two(date.minute)}';
  }
}

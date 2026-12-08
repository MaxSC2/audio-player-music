import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format_bytes.dart';
import '../../models/media_operation.dart';
import '../../providers/player_provider.dart';
import '../../ui/theme.dart';
import '../../widgets/neon_snack.dart';

/// Единая история операций медиатеки.
///
/// Здесь видны копирования, переносы, удаления, карантин и импорт журнала.
/// История хранится в приложении и не заменяет журнал карантина: очистка
/// записей не трогает файлы, настройки и manifest.
class OperationHistoryScreen extends StatefulWidget {
  const OperationHistoryScreen({super.key});

  static Future<void> open(BuildContext context) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const OperationHistoryScreen()),
    );
  }

  @override
  State<OperationHistoryScreen> createState() => _OperationHistoryScreenState();
}

enum _HistoryFilter { all, organizer, delete, quarantine, manifest }

extension on _HistoryFilter {
  String get label {
    switch (this) {
      case _HistoryFilter.all:
        return 'Все';
      case _HistoryFilter.organizer:
        return 'Организация';
      case _HistoryFilter.delete:
        return 'Удаление';
      case _HistoryFilter.quarantine:
        return 'Карантин';
      case _HistoryFilter.manifest:
        return 'Журнал';
    }
  }

  bool matches(MediaOperationKind kind) {
    switch (this) {
      case _HistoryFilter.all:
        return true;
      case _HistoryFilter.organizer:
        return kind == MediaOperationKind.copy ||
            kind == MediaOperationKind.move ||
            kind == MediaOperationKind.autoCopy ||
            kind == MediaOperationKind.autoMove;
      case _HistoryFilter.delete:
        return kind == MediaOperationKind.delete;
      case _HistoryFilter.quarantine:
        return kind == MediaOperationKind.quarantine ||
            kind == MediaOperationKind.restore;
      case _HistoryFilter.manifest:
        return kind == MediaOperationKind.importManifest ||
            kind == MediaOperationKind.forgetManifest;
    }
  }
}

class _OperationHistoryScreenState extends State<OperationHistoryScreen> {
  _HistoryFilter _filter = _HistoryFilter.all;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final all = player.mediaOperations;
    final entries =
        all.where((operation) => _filter.matches(operation.kind)).toList();

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('История операций'),
        actions: [
          if (all.isNotEmpty)
            IconButton(
              tooltip: 'Очистить историю',
              onPressed: () => _clear(player),
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      body: all.isEmpty
          ? _buildEmpty()
          : Column(
              children: [
                _buildSummary(all),
                _buildFilters(),
                Expanded(
                  child: entries.isEmpty
                      ? _buildFilteredEmpty()
                      : ListView.builder(
                          padding: EdgeInsets.only(
                            top: 4,
                            bottom:
                                24 + MediaQuery.viewPaddingOf(context).bottom,
                          ),
                          itemCount: entries.length,
                          itemBuilder: (context, index) =>
                              _OperationTile(operation: entries[index]),
                        ),
                ),
              ],
            ),
    );
  }

  Widget _buildSummary(List<MediaOperation> operations) {
    final errors = operations
        .where((operation) => operation.error != null || operation.failed > 0)
        .length;
    final last = operations.first;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          colors: [
            AppTheme.accent.withValues(alpha: 0.18),
            AppTheme.accentCyan.withValues(alpha: 0.10),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppTheme.accent.withValues(alpha: 0.18),
            ),
            child: Icon(Icons.history_rounded, color: AppTheme.accentLight),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Записей: ${operations.length}',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Последняя: ${last.title.toLowerCase()} · '
                  '${_formatTime(last.at)}'
                  '${errors > 0 ? ' · с ошибками: $errors' : ''}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilters() {
    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        itemCount: _HistoryFilter.values.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final filter = _HistoryFilter.values[index];
          final selected = filter == _filter;
          return ChoiceChip(
            label: Text(filter.label),
            selected: selected,
            onSelected: (_) => setState(() => _filter = filter),
            showCheckmark: false,
            backgroundColor: AppTheme.surface,
            selectedColor: AppTheme.accent.withValues(alpha: 0.24),
            side: BorderSide(
              color: selected ? AppTheme.accent : AppTheme.cardBorder,
            ),
            labelStyle: TextStyle(
              color: selected ? AppTheme.textPrimary : AppTheme.textSecondary,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          );
        },
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.history_toggle_off_rounded,
              size: 52,
              color: AppTheme.textMuted,
            ),
            const SizedBox(height: 14),
            Text(
              'Операций пока нет',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 17,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Здесь появятся копирования, переносы, удаления и работа '
              'с карантином. История сохраняется между запусками.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppTheme.textSecondary,
                height: 1.4,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilteredEmpty() {
    return Center(
      child: Text(
        'По этому фильтру записей нет',
        style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
      ),
    );
  }

  Future<void> _clear(PlayerProvider player) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.cardBorder),
        ),
        title: Text(
          'Очистить историю операций?',
          style: TextStyle(color: AppTheme.textPrimary),
        ),
        content: Text(
          'Будут удалены только записи истории. Музыка, файлы, настройки и '
          'журнал карантина не изменятся.',
          style: TextStyle(color: AppTheme.textMuted, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Очистить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await player.clearMediaOperationHistory();
    if (!mounted) return;
    showNeonSnack(
      context,
      'История операций очищена',
      icon: Icons.delete_sweep_outlined,
      accent: AppTheme.accentCyan,
    );
  }
}

class _OperationTile extends StatelessWidget {
  const _OperationTile({required this.operation});

  final MediaOperation operation;

  @override
  Widget build(BuildContext context) {
    final style = _styleFor(operation.kind);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      child: Material(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _showDetails(context),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppTheme.cardBorder),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: style.color.withValues(alpha: 0.14),
                  ),
                  child: Icon(style.icon, color: style.color, size: 20),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              operation.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppTheme.textPrimary,
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                              ),
                            ),
                          ),
                          if (operation.automatic) ...[
                            const SizedBox(width: 6),
                            _Badge(
                              label: 'авто',
                              color: AppTheme.accentGreen,
                            ),
                          ],
                          if (operation.cancelled) ...[
                            const SizedBox(width: 6),
                            _Badge(
                              label: 'остановлено',
                              color: AppTheme.accentAmber,
                            ),
                          ],
                          if (operation.error != null) ...[
                            const SizedBox(width: 6),
                            _Badge(
                              label: 'ошибка',
                              color: AppTheme.accentPink,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        operation.describe(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textSecondary,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _buildMeta(operation),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textMuted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: AppTheme.textMuted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _buildMeta(MediaOperation operation) {
    final parts = <String>[_formatTime(operation.at)];
    if (operation.bytes > 0) parts.add(formatBytes(operation.bytes));
    final destination = operation.destination?.trim();
    if (destination != null && destination.isNotEmpty) {
      parts.add('→ $destination');
    }
    return parts.join(' · ');
  }

  Future<void> _showDetails(BuildContext context) async {
    final style = _styleFor(operation.kind);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        final rows = <MapEntry<String, String>>[
          MapEntry('Время', _formatTime(operation.at, withDate: true)),
          MapEntry('Режим', operation.automatic ? 'Автоматически' : 'Вручную'),
          if (operation.requested > 0)
            MapEntry('Выбрано файлов', '${operation.requested}'),
          if (operation.copied > 0)
            MapEntry('Скопировано', '${operation.copied}'),
          if (operation.skipped > 0)
            MapEntry('Уже было в папке', '${operation.skipped}'),
          if (operation.deleted > 0)
            MapEntry('Удалено источников', '${operation.deleted}'),
          if (operation.pending > 0)
            MapEntry('Ждут подтверждения', '${operation.pending}'),
          if (operation.failed > 0) MapEntry('Ошибок', '${operation.failed}'),
          if (operation.bytes > 0)
            MapEntry('Объём', formatBytes(operation.bytes)),
          if (operation.destination != null &&
              operation.destination!.trim().isNotEmpty)
            MapEntry('Назначение', operation.destination!),
        ];
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: style.color.withValues(alpha: 0.14),
                      ),
                      child: Icon(style.icon, color: style.color, size: 21),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        operation.title,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontWeight: FontWeight.w700,
                          fontSize: 17,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  operation.describe(),
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
                if (operation.error != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppTheme.accentPink.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: AppTheme.accentPink.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      _errorLabel(operation.error!),
                      style: TextStyle(
                        color: AppTheme.accentPink,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
                if (operation.cancelled) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Операция была остановлена. Уже обработанные файлы '
                    'остались на месте.',
                    style: TextStyle(
                      color: AppTheme.accentAmber,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                for (final row in rows) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 150,
                          child: Text(
                            row.key,
                            style: TextStyle(
                              color: AppTheme.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            row.value,
                            style: TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    child: const Text('Закрыть'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 9,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _KindStyle {
  const _KindStyle(this.icon, this.color);

  final IconData icon;
  final Color color;
}

_KindStyle _styleFor(MediaOperationKind kind) {
  switch (kind) {
    case MediaOperationKind.delete:
      return _KindStyle(Icons.delete_outline_rounded, AppTheme.accentPink);
    case MediaOperationKind.quarantine:
      return _KindStyle(Icons.inventory_2_outlined, AppTheme.accentAmber);
    case MediaOperationKind.copy:
      return _KindStyle(Icons.drive_file_move_rounded, AppTheme.accentCyan);
    case MediaOperationKind.move:
      return _KindStyle(Icons.drive_file_move_rounded, AppTheme.accentLight);
    case MediaOperationKind.autoCopy:
      return _KindStyle(Icons.autorenew_rounded, AppTheme.accentGreen);
    case MediaOperationKind.autoMove:
      return _KindStyle(Icons.sync_alt_rounded, AppTheme.accentGreen);
    case MediaOperationKind.restore:
      return _KindStyle(Icons.restore_rounded, AppTheme.accentCyan);
    case MediaOperationKind.importManifest:
      return _KindStyle(Icons.file_download_done_rounded, AppTheme.accentLight);
    case MediaOperationKind.forgetManifest:
      return _KindStyle(Icons.delete_sweep_outlined, AppTheme.textMuted);
  }
}

String _formatTime(int milliseconds, {bool withDate = false}) {
  final date = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  final now = DateTime.now();
  final day = DateTime(date.year, date.month, date.day);
  final today = DateTime(now.year, now.month, now.day);
  final time = '${_two(date.hour)}:${_two(date.minute)}';
  final fullDate = '${_two(date.day)}.${_two(date.month)}.${date.year}, $time';
  if (withDate) return fullDate;
  if (day == today) return 'сегодня, $time';
  if (day == today.subtract(const Duration(days: 1))) return 'вчера, $time';
  return fullDate;
}

String _two(int value) => value.toString().padLeft(2, '0');

String _errorLabel(String error) {
  switch (error) {
    case 'permission':
      return 'Нет доступа к выбранной папке. Выберите её заново.';
    case 'busy':
      return 'Другая операция уже выполнялась.';
    case 'folder':
      return 'Папка назначения не выбрана.';
    case 'unsupported':
      return 'Android не поддерживает системное подтверждение удаления.';
    case 'copy_failed':
      return 'Не удалось скопировать файлы.';
    default:
      return error;
  }
}

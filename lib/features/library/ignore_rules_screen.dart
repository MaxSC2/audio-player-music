import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/audio_track.dart';
import '../../models/ignore_rule.dart';
import '../../providers/player_provider.dart';
import '../../ui/theme.dart';
import '../../widgets/neon_snack.dart';

/// Управление игнор-листом: папки и файлы, которые плеер не должен видеть.
///
/// Правило не удаляет файлы. Оно исключает треки из библиотеки, поиска,
/// очередей, дублей и будущих операций с медиатекой.
class IgnoreRulesScreen extends StatelessWidget {
  const IgnoreRulesScreen({super.key});

  static Future<void> open(BuildContext context) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const IgnoreRulesScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final rules = player.ignoreRules;
    final hidden = player.ignoredTracks;

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(title: const Text('Игнор-лист')),
      body: ListView(
        padding: EdgeInsets.only(
          bottom: 24 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.surfaceLight,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppTheme.cardBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.visibility_off_rounded,
                          color: AppTheme.accentAmber),
                      const SizedBox(width: 8),
                      Text(
                        'Скрыто из плеера: ${hidden.length}',
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Файлы остаются на устройстве. Папка WhatsApp, голосовые '
                    'заметки и служебные звуки не попадут в библиотеку, очередь '
                    'и поиск дублей.',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => _pickFolder(context, player),
                  icon: const Icon(Icons.folder_off_rounded, size: 18),
                  label: const Text('Скрыть папку'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _pickTrack(context, player),
                  icon: const Icon(Icons.audio_file_rounded, size: 18),
                  label: const Text('Скрыть файл'),
                ),
                TextButton.icon(
                  onPressed: () => _addManualPath(context, player),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Путь вручную'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _showKnownPaths(context, player),
                  icon: const Icon(Icons.lightbulb_outline_rounded, size: 18),
                  label: const Text('WhatsApp / Telegram'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (rules.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 34, 32, 20),
              child: Column(
                children: [
                  Icon(Icons.visibility_off_outlined,
                      size: 46, color: AppTheme.textMuted),
                  const SizedBox(height: 12),
                  Text(
                    'Игнор-лист пуст',
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Добавьте папку или файл — они исчезнут из библиотеки, '
                    'но останутся на диске.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            )
          else
            for (final rule in rules)
              _IgnoreRuleTile(
                rule: rule,
                hiddenCount:
                    rule.enabled ? hidden.where(rule.matches).length : 0,
                enabled: rule.enabled,
                onEnabled: (value) => _toggleRule(context, player, rule, value),
                onDelete: () => _removeRule(context, player, rule),
              ),
        ],
      ),
    );
  }

  Future<void> _pickFolder(
    BuildContext context,
    PlayerProvider player,
  ) async {
    final folders = player.folders;
    if (folders.isEmpty) {
      showNeonSnack(
        context,
        'Папок в медиатеке не найдено',
        icon: Icons.folder_off_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _FolderPickerSheet(folders: folders),
    );
    if (selected == null || !context.mounted) return;
    await _confirmAdd(
      context,
      player,
      path: selected,
      type: IgnoreRuleType.folder,
    );
  }

  Future<void> _pickTrack(
    BuildContext context,
    PlayerProvider player,
  ) async {
    if (player.allTracks.isEmpty) {
      showNeonSnack(
        context,
        'В медиатеке нет треков',
        icon: Icons.music_off_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final selected = await showModalBottomSheet<AudioTrack>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _TrackPickerSheet(tracks: player.allTracks),
    );
    if (selected == null || !context.mounted) return;
    await _confirmAdd(
      context,
      player,
      path: selected.data?.trim().isNotEmpty == true
          ? selected.data!.trim()
          : selected.uri,
      type: IgnoreRuleType.file,
      label: selected.title,
      note: selected.artist,
      fallbackKey: IgnoreRule.fallbackKeyForTrack(selected),
    );
  }

  Future<void> _showKnownPaths(
    BuildContext context,
    PlayerProvider player,
  ) async {
    const suggestions = <({String label, String path})>[
      (
        label: 'WhatsApp Audio (Android 11+)',
        path: '/storage/emulated/0/Android/media/com.whatsapp/WhatsApp/'
            'Media/WhatsApp Audio',
      ),
      (
        label: 'WhatsApp Audio (старая папка)',
        path: '/storage/emulated/0/WhatsApp/Media/WhatsApp Audio',
      ),
      (
        label: 'Telegram Audio (Android 11+)',
        path: '/storage/emulated/0/Android/media/org.telegram.messenger/'
            'Telegram/Telegram Audio',
      ),
      (
        label: 'Telegram Audio (старая папка)',
        path: '/storage/emulated/0/Telegram/Telegram Audio',
      ),
    ];
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Известные папки'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final suggestion in suggestions)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.folder_special_rounded,
                    color: AppTheme.accentAmber,
                  ),
                  title: Text(
                    suggestion.label,
                    style: TextStyle(color: AppTheme.textPrimary),
                  ),
                  subtitle: Text(
                    '${suggestion.path}\nСейчас скрывается: '
                    '${player.countTracksMatchingRule(path: suggestion.path, type: IgnoreRuleType.folder)}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textMuted,
                      fontSize: 11,
                    ),
                  ),
                  onTap: () => Navigator.pop(dialogContext, suggestion.path),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Это стандартные пути. Если папка расположена иначе, '
                  'добавьте её через «Путь вручную». Правило включится только '
                  'после подтверждения.',
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 11,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    await _confirmAdd(
      context,
      player,
      path: selected,
      type: IgnoreRuleType.folder,
      label: _basename(selected),
    );
  }

  Future<void> _addManualPath(
    BuildContext context,
    PlayerProvider player,
  ) async {
    final controller = TextEditingController();
    var type = IgnoreRuleType.folder;
    final result = await showDialog<({String path, IgnoreRuleType type})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Добавить путь'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<IgnoreRuleType>(
                segments: const [
                  ButtonSegment(
                    value: IgnoreRuleType.folder,
                    label: Text('Папка'),
                    icon: Icon(Icons.folder_rounded, size: 16),
                  ),
                  ButtonSegment(
                    value: IgnoreRuleType.file,
                    label: Text('Файл'),
                    icon: Icon(Icons.audio_file_rounded, size: 16),
                  ),
                ],
                selected: {type},
                onSelectionChanged: (value) =>
                    setState(() => type = value.first),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: controller,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: '/storage/emulated/0/Music/...',
                  labelText: 'Путь',
                ),
                textInputAction: TextInputAction.done,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                dialogContext,
                (path: controller.text.trim(), type: type),
              ),
              child: const Text('Далее'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (result == null || !context.mounted || result.path.isEmpty) return;
    await _confirmAdd(
      context,
      player,
      path: result.path,
      type: result.type,
    );
  }

  Future<void> _confirmAdd(
    BuildContext context,
    PlayerProvider player, {
    required String path,
    required IgnoreRuleType type,
    String? label,
    String? note,
    String? fallbackKey,
  }) async {
    final normalized = IgnoreRule.normalizePath(path);
    if (normalized.isEmpty) return;
    final count = player.countTracksMatchingRule(path: path, type: type);
    final current = player.currentTrack;
    final hidesCurrent = current != null &&
        IgnoreRule(
          id: 'preview',
          type: type,
          path: normalized,
          label: '',
        ).matches(current);
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
            type == IgnoreRuleType.folder ? 'Скрыть папку?' : 'Скрыть файл?'),
        content: Text(
          count == 0
              ? 'Под это правило сейчас не подходит ни один трек. Правило '
                  'сохранится и будет действовать после появления файлов.'
              : 'Будет скрыто из библиотеки: $count. Файлы останутся на диске.'
                  '${hidesCurrent ? '\n\nСейчас играет трек из этого правила. '
                      'Можно остановить его сразу или дать доиграть.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          if (hidesCurrent)
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Остановить и скрыть'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(hidesCurrent ? 'Доиграть и скрыть' : 'Скрыть'),
          ),
        ],
      ),
    );
    if (result == null || !context.mounted) return;
    await player.addIgnoreRule(
      path: path,
      type: type,
      label: label,
      note: note,
      fallbackKey: fallbackKey,
      keepCurrentPlaying: hidesCurrent && result,
    );
    if (!context.mounted) return;
    showNeonSnack(
      context,
      'Правило добавлено. Скрыто: $count',
      icon: Icons.visibility_off_rounded,
      accent: AppTheme.accentCyan,
    );
  }

  Future<void> _toggleRule(
    BuildContext context,
    PlayerProvider player,
    IgnoreRule rule,
    bool value,
  ) async {
    var keepCurrent = false;
    if (value) {
      final current = player.currentTrack;
      final probe = IgnoreRule(
        id: rule.id,
        type: rule.type,
        path: rule.path,
        label: rule.label,
        fallbackKey: rule.fallbackKey,
      );
      final hidesCurrent = current != null && probe.matches(current);
      if (hidesCurrent) {
        final result = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Включить правило?'),
            content: const Text(
              'Сейчас играет трек, который попадёт под это правило. Можно '
              'остановить его сразу или дать доиграть.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Остановить и скрыть'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Доиграть и скрыть'),
              ),
            ],
          ),
        );
        if (result == null || !context.mounted) return;
        keepCurrent = result;
      }
    }
    await player.setIgnoreRuleEnabled(
      rule.id,
      value,
      keepCurrentPlaying: keepCurrent,
    );
    if (!context.mounted) return;
    showNeonSnack(
      context,
      value ? 'Правило включено' : 'Правило отключено',
      icon: value ? Icons.visibility_off_rounded : Icons.visibility_rounded,
      accent: value ? AppTheme.accentAmber : AppTheme.accentCyan,
    );
  }

  Future<void> _removeRule(
    BuildContext context,
    PlayerProvider player,
    IgnoreRule rule,
  ) async {
    await player.removeIgnoreRule(rule.id);
    if (!context.mounted) return;
    showNeonSnack(
      context,
      'Правило удалено. Треки вернутся после обновления.',
      icon: Icons.restore_rounded,
      accent: AppTheme.accentCyan,
    );
  }
}

class _IgnoreRuleTile extends StatelessWidget {
  const _IgnoreRuleTile({
    required this.rule,
    required this.hiddenCount,
    required this.enabled,
    required this.onEnabled,
    required this.onDelete,
  });

  final IgnoreRule rule;
  final int hiddenCount;
  final bool enabled;
  final ValueChanged<bool> onEnabled;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final isFolder = rule.type == IgnoreRuleType.folder;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      color: AppTheme.surfaceLight,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: AppTheme.cardBorder),
      ),
      child: ListTile(
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: (enabled ? AppTheme.accentAmber : AppTheme.textMuted)
                .withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            isFolder ? Icons.folder_off_rounded : Icons.audio_file_rounded,
            color: enabled ? AppTheme.accentAmber : AppTheme.textMuted,
            size: 20,
          ),
        ),
        title: Text(
          rule.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          [rule.path, if (rule.note != null) rule.note!].join('\n'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hiddenCount > 0)
              Text(
                '$hiddenCount',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
              ),
            Switch(value: enabled, onChanged: onEnabled),
            IconButton(
              tooltip: 'Удалить правило',
              onPressed: onDelete,
              icon: Icon(Icons.delete_outline_rounded,
                  color: AppTheme.textMuted, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

class _FolderPickerSheet extends StatefulWidget {
  const _FolderPickerSheet({required this.folders});

  final List<String> folders;

  @override
  State<_FolderPickerSheet> createState() => _FolderPickerSheetState();
}

class _FolderPickerSheetState extends State<_FolderPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final query = _query.toLowerCase();
    final folders = widget.folders
        .where((folder) => folder.toLowerCase().contains(query))
        .toList();
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.72,
          child: Column(
            children: [
              const SizedBox(height: 12),
              Text(
                'Выберите папку',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: TextField(
                  onChanged: (value) => setState(() => _query = value),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded),
                    hintText: 'Поиск по пути',
                  ),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: folders.length,
                  itemBuilder: (context, index) {
                    final folder = folders[index];
                    return ListTile(
                      leading: Icon(Icons.folder_rounded,
                          color: AppTheme.accentAmber),
                      title: Text(
                        _basename(folder),
                        style: TextStyle(color: AppTheme.textPrimary),
                      ),
                      subtitle: Text(
                        folder,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textMuted,
                          fontSize: 11,
                        ),
                      ),
                      onTap: () => Navigator.pop(context, folder),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrackPickerSheet extends StatefulWidget {
  const _TrackPickerSheet({required this.tracks});

  final List<AudioTrack> tracks;

  @override
  State<_TrackPickerSheet> createState() => _TrackPickerSheetState();
}

class _TrackPickerSheetState extends State<_TrackPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final query = _query.toLowerCase();
    final tracks = widget.tracks
        .where((track) =>
            track.title.toLowerCase().contains(query) ||
            track.artist.toLowerCase().contains(query))
        .take(300)
        .toList();
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.78,
          child: Column(
            children: [
              const SizedBox(height: 12),
              Text(
                'Выберите файл',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: TextField(
                  onChanged: (value) => setState(() => _query = value),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search_rounded),
                    hintText: 'Название или исполнитель',
                  ),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: tracks.length,
                  itemBuilder: (context, index) {
                    final track = tracks[index];
                    return ListTile(
                      leading: Icon(Icons.audio_file_rounded,
                          color: AppTheme.accentCyan),
                      title: Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: AppTheme.textPrimary),
                      ),
                      subtitle: Text(
                        track.data ?? track.uri,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textMuted,
                          fontSize: 11,
                        ),
                      ),
                      onTap: () => Navigator.pop(context, track),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _basename(String path) {
  final index = path.lastIndexOf('/');
  return index >= 0 && index + 1 < path.length
      ? path.substring(index + 1)
      : path;
}

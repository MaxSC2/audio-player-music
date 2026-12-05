import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/audio_track.dart';
import '../../providers/player_provider.dart';
import '../../ui/theme.dart';
import '../../widgets/neon_snack.dart';
import '../../services/duplicate_finder.dart';

class DuplicateTracksTab extends StatefulWidget {
  const DuplicateTracksTab({super.key});

  @override
  State<DuplicateTracksTab> createState() => _DuplicateTracksTabState();
}

class _DuplicateTracksTabState extends State<DuplicateTracksTab> {
  final Set<int> _selectedIds = <int>{};
  bool _deleting = false;
  bool _refreshing = false;
  bool _sameSizeOnly = false;
  int? _groupsEpoch;
  List<DuplicateTrackGroup> _cachedGroups = const <DuplicateTrackGroup>[];

  @override
  Widget build(BuildContext context) {
    final dataEpoch = context.select<PlayerProvider, int>((p) => p.dataEpoch);
    final player = context.read<PlayerProvider>();
    if (_groupsEpoch != dataEpoch) {
      _groupsEpoch = dataEpoch;
      _cachedGroups = findDuplicateGroups(player.allTracks);
    }
    final allGroups = _cachedGroups;
    final sameSizeGroups =
        allGroups.where((group) => group.sameKnownSize).toList(growable: false);
    final groups = _sameSizeOnly ? sameSizeGroups : allGroups;
    final availableIds = player.allTracks.map((track) => track.id).toSet();
    final selectedCount = _selectedIds.where(availableIds.contains).length;
    final duplicateCount = groups.fold<int>(
      0,
      (count, group) => count + group.tracks.length,
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.content_copy_rounded, color: AppTheme.accent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      allGroups.isEmpty
                          ? 'Дубликаты не найдены'
                          : '${groups.length} групп · $duplicateCount файлов',
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Обновить медиатеку',
                    onPressed:
                        _refreshing || _deleting ? null : _refreshLibrary,
                    icon: _refreshing
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync_rounded),
                  ),
                  if (groups.isNotEmpty)
                    TextButton.icon(
                      onPressed: selectedCount == 0 || _deleting
                          ? null
                          : () => _confirmDelete(player),
                      icon: _deleting
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.delete_outline_rounded, size: 18),
                      label: Text('Удалить ($selectedCount)'),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                _sameSizeOnly
                    ? 'Показаны группы с одинаковыми названием, исполнителем, '
                        'похожей длительностью и размером файлов. Содержимое '
                        'аудио не сверяется побайтово.'
                    : 'Группы совпадают по названию и исполнителю; допуск '
                        'длительности — 2 с. Файлы с одинаковым размером можно '
                        'отобрать отдельно.',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
              if (allGroups.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: [
                    ChoiceChip(
                      label: Text('Все кандидаты (${allGroups.length})'),
                      selected: !_sameSizeOnly,
                      onSelected:
                          _sameSizeOnly ? (_) => _setSizeFilter(false) : null,
                    ),
                    ChoiceChip(
                      label:
                          Text('Одинаковый размер (${sameSizeGroups.length})'),
                      selected: _sameSizeOnly,
                      onSelected: !_sameSizeOnly && sameSizeGroups.isNotEmpty
                          ? (_) => _setSizeFilter(true)
                          : null,
                    ),
                  ],
                ),
                if (_sameSizeOnly && sameSizeGroups.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _deleting
                          ? null
                          : () => _selectCopies(sameSizeGroups),
                      icon:
                          const Icon(Icons.library_add_check_rounded, size: 17),
                      label: const Text('Выбрать копии, оставить первую'),
                    ),
                  ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        if (groups.isEmpty)
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.library_music_outlined,
                      size: 46,
                      color: AppTheme.textMuted,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _sameSizeOnly
                          ? 'Нет групп с одинаковым размером файлов'
                          : 'Похожих записей в медиатеке нет',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          )
        else
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 16),
              itemCount: groups.length,
              itemBuilder: (context, index) {
                final group = groups[index];
                final selectedInGroup = group.tracks
                    .where((track) => _selectedIds.contains(track.id))
                    .length;
                return Card(
                  margin: const EdgeInsets.fromLTRB(12, 6, 12, 2),
                  color: AppTheme.surfaceLight,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: AppTheme.cardBorder),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    tilePadding: const EdgeInsets.symmetric(horizontal: 14),
                    childrenPadding: const EdgeInsets.only(bottom: 8),
                    leading: CircleAvatar(
                      backgroundColor: AppTheme.accent.withValues(alpha: 0.14),
                      child: Icon(
                        Icons.library_music_rounded,
                        color: AppTheme.accent,
                      ),
                    ),
                    title: Text(
                      group.tracks.first.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: Text(
                      '${group.tracks.first.artist} · ${group.tracks.length} версии'
                      '${group.sameKnownSize ? ' · одинаковый размер' : ''}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: AppTheme.textSecondary),
                    ),
                    children: [
                      for (final track in group.tracks)
                        _DuplicateTrackRow(
                          track: track,
                          selected: _selectedIds.contains(track.id),
                          disabled: _deleting,
                          onChanged: (selected) => _toggleTrack(
                            group,
                            track,
                            selected,
                            selectedInGroup,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  void _setSizeFilter(bool sameSizeOnly) {
    setState(() {
      _sameSizeOnly = sameSizeOnly;
      _selectedIds.clear();
    });
  }

  void _selectCopies(List<DuplicateTrackGroup> groups) {
    setState(() {
      _selectedIds
        ..clear()
        ..addAll(
          groups
              .expand((group) => group.tracks.skip(1).map((track) => track.id)),
        );
    });
  }

  Future<void> _refreshLibrary() async {
    setState(() => _refreshing = true);
    try {
      final result = await context.read<PlayerProvider>().refreshLibrary(
            requestPermissionIfNeeded: true,
          );
      if (!mounted) return;
      if (result == null) {
        showNeonSnack(
          context,
          'Нет доступа к аудиофайлам',
          icon: Icons.lock_outline_rounded,
          accent: AppTheme.accentAmber,
        );
      }
    } catch (_) {
      if (!mounted) return;
      showNeonSnack(
        context,
        'Не удалось обновить медиатеку',
        icon: Icons.error_outline_rounded,
        accent: AppTheme.accentPink,
      );
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _toggleTrack(
    DuplicateTrackGroup group,
    AudioTrack track,
    bool selected,
    int selectedInGroup,
  ) {
    if (selected &&
        !_selectedIds.contains(track.id) &&
        selectedInGroup >= group.tracks.length - 1) {
      showNeonSnack(
        context,
        'Оставьте хотя бы одну версию в группе',
        icon: Icons.info_outline_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    setState(() {
      if (selected) {
        _selectedIds.add(track.id);
      } else {
        _selectedIds.remove(track.id);
      }
    });
  }

  Future<void> _confirmDelete(PlayerProvider player) async {
    final tracks = player.allTracks
        .where((track) => _selectedIds.contains(track.id))
        .toList(growable: false);
    if (tracks.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить выбранные файлы?'),
        content: Text(
          'Выбрано ${tracks.length}. Android покажет системный запрос на '
          'удаление. В каждой группе останется хотя бы один файл.',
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

    setState(() => _deleting = true);
    try {
      final deleted = await player.deleteTracks(tracks);
      if (!mounted) return;
      setState(() {
        _selectedIds.clear();
        _deleting = false;
      });
      showNeonSnack(
        context,
        deleted == 0 ? 'Файлы не удалены' : 'Удалено файлов: $deleted',
        icon: deleted == 0
            ? Icons.info_outline_rounded
            : Icons.delete_outline_rounded,
        accent: deleted == 0 ? AppTheme.accentAmber : AppTheme.accentCyan,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _deleting = false);
      showNeonSnack(
        context,
        'Не удалось удалить выбранные файлы',
        icon: Icons.error_outline_rounded,
        accent: AppTheme.accentPink,
      );
    }
  }
}

class _DuplicateTrackRow extends StatelessWidget {
  const _DuplicateTrackRow({
    required this.track,
    required this.selected,
    required this.disabled,
    required this.onChanged,
  });

  final AudioTrack track;
  final bool selected;
  final bool disabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final path = track.data?.trim();
    final details = <String>[
      track.formattedDuration,
      if (track.formattedSize.isNotEmpty) track.formattedSize,
    ].join(' · ');
    return CheckboxListTile(
      value: selected,
      onChanged: disabled ? null : (value) => onChanged(value ?? false),
      activeColor: AppTheme.accentPink,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(
        track.album?.trim().isNotEmpty == true
            ? track.album!.trim()
            : 'Альбом не указан',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: AppTheme.textPrimary, fontSize: 14),
      ),
      subtitle: Text(
        [details, if (path != null && path.isNotEmpty) path].join('\n'),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
      ),
    );
  }
}

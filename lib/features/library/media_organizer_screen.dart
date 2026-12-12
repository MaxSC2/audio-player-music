import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format_bytes.dart';
import '../../core/track_folders.dart';
import '../../models/audio_track.dart';
import '../../models/media_operation.dart';
import '../../providers/player_provider.dart';
import '../../services/media_organizer_service.dart';
import '../../ui/theme.dart';
import '../../widgets/neon_snack.dart';
import 'ignore_rules_screen.dart';

/// Сбор всей видимой медиатеки в одну папку.
///
/// Копирование всегда проверяет размер и SHA-256. «Перенести» сначала
/// копирует файлы, а затем просит Android подтвердить удаление источников:
/// отмена системного диалога не теряет ни копии, ни оригиналы.
class MediaOrganizerScreen extends StatefulWidget {
  const MediaOrganizerScreen({super.key});

  static Future<void> open(BuildContext context) {
    return Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const MediaOrganizerScreen()),
    );
  }

  @override
  State<MediaOrganizerScreen> createState() => _MediaOrganizerScreenState();
}

class _MediaOrganizerScreenState extends State<MediaOrganizerScreen> {
  final MediaOrganizerService _service = MediaOrganizerService.instance;
  final Set<int> _selectedIds = <int>{};
  final TextEditingController _search = TextEditingController();

  StreamSubscription<OrganizerProgress>? _progressSub;
  OrganizerProgress? _progress;
  String _query = '';
  bool _running = false;
  bool _cancelling = false;
  bool _skipCurrent = true;
  bool _folderView = false;

  @override
  void initState() {
    super.initState();
    _service.ensureHandler();
    _progressSub = _service.progress.listen((progress) {
      if (mounted && _running) setState(() => _progress = progress);
    });
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    _search.dispose();
    super.dispose();
  }

  bool _moveMode(PlayerProvider player) =>
      player.organizerMoveMode && player.systemDeleteConfirmationSupported;

  Future<void> _showMoveUnsupported() {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Перенос недоступен'),
        content: const Text(
          'На этой версии Android приложение не может запросить системное '
          'подтверждение удаления. Без него файлы удалялись бы молча.\n\n'
          'Доступно копирование: оригиналы останутся на месте.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final allTracks = player.allTracks;
    final selectedTracks = allTracks
        .where((track) => _selectedIds.contains(track.id))
        .toList(growable: false);
    final query = _query.trim().toLowerCase();
    final visible = query.isEmpty
        ? allTracks
        : allTracks.where((track) {
            return track.title.toLowerCase().contains(query) ||
                track.artist.toLowerCase().contains(query) ||
                (track.data ?? '').toLowerCase().contains(query);
          }).toList(growable: false);
    final selectedBytes = selectedTracks.fold<int>(
      0,
      (sum, track) => sum + (track.size ?? 0),
    );
    final folders =
        _folderView ? groupTracksByFolder(visible) : const <TrackFolder>[];

    if (_running) {
      return PopScope(
        canPop: false,
        child: Scaffold(
          backgroundColor: AppTheme.background,
          appBar: AppBar(
            title: Text(_moveMode(player) ? 'Перенос' : 'Копирование'),
            automaticallyImplyLeading: false,
          ),
          body: _buildProgress(player),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('Собрать в одну папку'),
        actions: [
          IconButton(
            tooltip: 'Игнор-лист',
            onPressed: () => IgnoreRulesScreen.open(context),
            icon: const Icon(Icons.visibility_off_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child:
                      _buildControls(player, allTracks.length, visible.length),
                ),
                SliverToBoxAdapter(
                  child: _buildSelectionRow(player, visible),
                ),
                if (visible.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        'Треки не найдены',
                        style: TextStyle(color: AppTheme.textSecondary),
                      ),
                    ),
                  )
                else if (_folderView)
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        return _buildFolderRow(player, folders[index]);
                      },
                      childCount: folders.length,
                    ),
                  )
                else
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final track = visible[index];
                        return _buildTrackRow(player, track);
                      },
                      childCount: visible.length,
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 16)),
              ],
            ),
          ),
          if (selectedTracks.isNotEmpty)
            _buildBottomBar(player, selectedTracks, selectedBytes),
        ],
      ),
    );
  }

  Widget _buildControls(
    PlayerProvider player,
    int totalTracks,
    int filteredTracks,
  ) {
    final destination = player.organizerDestinationName;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: _chooseFolder,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppTheme.surfaceLight,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: destination == null
                      ? AppTheme.accentAmber.withValues(alpha: 0.6)
                      : AppTheme.cardBorder,
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: AppTheme.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(Icons.folder_rounded, color: AppTheme.accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          destination ?? 'Выберите папку назначения',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          destination == null
                              ? 'Системный выбор папки, доступ сохраняется'
                              : 'Нажмите, чтобы изменить папку',
                          style: TextStyle(
                            color: AppTheme.textMuted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: AppTheme.textMuted),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment<bool>(
                value: false,
                icon: Icon(Icons.copy_rounded, size: 17),
                label: Text('Копировать'),
              ),
              ButtonSegment<bool>(
                value: true,
                icon: Icon(Icons.drive_file_move_rounded, size: 17),
                label: Text('Перенести'),
              ),
            ],
            selected: {_moveMode(player)},
            onSelectionChanged: (value) {
              if (value.first && !player.systemDeleteConfirmationSupported) {
                _showMoveUnsupported();
                return;
              }
              player.setOrganizerMoveMode(value.first);
            },
          ),
          const SizedBox(height: 6),
          Text(
            _moveMode(player)
                ? 'Файлы сначала копируются и проверяются. Затем Android '
                    'попросит подтвердить удаление источников. Отмена оставит '
                    'и копии, и оригиналы.'
                : 'Файлы копируются в выбранную папку. Оригиналы остаются '
                    'на месте.',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 11,
              height: 1.35,
            ),
          ),
          if (!player.systemDeleteConfirmationSupported) ...[
            const SizedBox(height: 6),
            Text(
              'Перенос недоступен: на этой версии Android нет системного '
              'подтверждения удаления. Доступно копирование.',
              style: TextStyle(
                color: AppTheme.accentAmber,
                fontSize: 11,
                height: 1.35,
              ),
            ),
          ],
          if (player.currentTrack != null) ...[
            const SizedBox(height: 4),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _skipCurrent,
              activeTrackColor: AppTheme.accent,
              title: Text(
                'Пропустить текущий трек',
                style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
              ),
              subtitle: Text(
                player.currentTrack!.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
              ),
              onChanged: (value) => setState(() => _skipCurrent = value),
            ),
          ],
          const SizedBox(height: 6),
          TextField(
            controller: _search,
            onChanged: (value) => setState(() => _query = value),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              hintText: 'Поиск по названию, исполнителю или пути',
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Очистить',
                      onPressed: () {
                        _search.clear();
                        setState(() => _query = '');
                      },
                      icon: const Icon(Icons.close_rounded),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment<bool>(
                  value: false,
                  icon: Icon(Icons.view_list_rounded, size: 17),
                  label: Text('Треки'),
                ),
                ButtonSegment<bool>(
                  value: true,
                  icon: Icon(Icons.folder_copy_rounded, size: 17),
                  label: Text('Папки'),
                ),
              ],
              selected: {_folderView},
              onSelectionChanged: (value) {
                setState(() => _folderView = value.first);
              },
            ),
          ),
          if (_folderView && _query.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'В режиме поиска чекбокс папки выбирает только найденные треки.',
              style: TextStyle(
                color: AppTheme.accentAmber,
                fontSize: 11,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            queryCountLabel(totalTracks, filteredTracks),
            style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
          ),
          if (player.ignoredTrackCount > 0)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => IgnoreRulesScreen.open(context),
                icon: const Icon(Icons.visibility_off_rounded, size: 16),
                label: Text(
                  'Скрыто игнор-листом: ${player.ignoredTrackCount}',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSelectionRow(PlayerProvider player, List<AudioTrack> visible) {
    final selectable = visible.where((track) {
      return !(_skipCurrent && player.currentTrack?.id == track.id);
    }).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 2),
      child: Row(
        children: [
          TextButton.icon(
            onPressed: selectable == 0 || _running
                ? null
                : () => _selectAll(player, visible),
            icon: const Icon(Icons.library_add_check_rounded, size: 17),
            label: Text('Выбрать все ($selectable)'),
          ),
          TextButton(
            onPressed: _selectedIds.isEmpty
                ? null
                : () => setState(_selectedIds.clear),
            child: const Text('Снять'),
          ),
          const Spacer(),
          Text(
            'Выбрано: ${_selectedIds.length}',
            style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackRow(
    PlayerProvider player,
    AudioTrack track, {
    bool showPath = true,
  }) {
    final selected = _selectedIds.contains(track.id);
    final isCurrent = player.currentTrack?.id == track.id;
    final path = track.data?.trim();
    return CheckboxListTile(
      dense: true,
      value: selected,
      onChanged: (value) => _toggleTrack(track, value ?? false),
      activeColor: AppTheme.accent,
      controlAffinity: ListTileControlAffinity.leading,
      title: Row(
        children: [
          Expanded(
            child: Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
            ),
          ),
          if (isCurrent)
            Container(
              margin: const EdgeInsets.only(left: 6),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'сейчас',
                style: TextStyle(color: AppTheme.accent, fontSize: 9),
              ),
            ),
        ],
      ),
      subtitle: Text(
        [
          '${track.artist} · ${track.formattedDuration}'
              '${track.formattedSize.isNotEmpty ? ' · ${track.formattedSize}' : ''}',
          if (showPath && path != null && path.isNotEmpty) path,
        ].join('\n'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
      ),
    );
  }

  Widget _buildFolderRow(PlayerProvider player, TrackFolder folder) {
    final currentId = player.currentTrack?.id;
    final selectable = folder.tracks.where((track) {
      return !(_skipCurrent && currentId == track.id);
    }).toList(growable: false);
    final selectedCount =
        selectable.where((track) => _selectedIds.contains(track.id)).length;
    final allSelected =
        selectable.isNotEmpty && selectedCount == selectable.length;
    final someSelected = selectedCount > 0;
    final bytes =
        folder.tracks.fold<int>(0, (sum, track) => sum + (track.size ?? 0));
    final countLabel = _query.trim().isEmpty
        ? _tracksLabel(folder.tracks.length)
        : 'найдено ${folder.tracks.length}';
    final details = <String>[
      countLabel,
      formatBytes(bytes),
      if (selectedCount > 0) 'выбрано $selectedCount',
    ];
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      color: AppTheme.surfaceLight,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: AppTheme.cardBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: PageStorageKey<String>('organizer-folder-${folder.path}'),
        tilePadding: const EdgeInsets.symmetric(horizontal: 8),
        childrenPadding: const EdgeInsets.only(bottom: 6),
        leading: Checkbox(
          value: selectable.isEmpty
              ? false
              : allSelected
                  ? true
                  : someSelected
                      ? null
                      : false,
          tristate: true,
          activeColor: AppTheme.accent,
          onChanged: selectable.isEmpty
              ? null
              : (_) => _toggleFolder(player, folder, !allSelected),
        ),
        title: Text(
          folder.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w700,
            fontSize: 14,
          ),
        ),
        subtitle: Text(
          [
            details.join(' · '),
            if (!folder.isUnknown) folder.path,
          ].join('\n'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textMuted,
            fontSize: 11,
            height: 1.3,
          ),
        ),
        children: [
          for (final track in folder.tracks)
            _buildTrackRow(player, track, showPath: false),
        ],
      ),
    );
  }

  Widget _buildBottomBar(
    PlayerProvider player,
    List<AudioTrack> selected,
    int bytes,
  ) {
    final move = _moveMode(player);
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          border: Border(top: BorderSide(color: AppTheme.cardBorder)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${selected.length} · ${formatBytes(bytes)}',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            FilledButton.icon(
              onPressed: () => _start(player, selected),
              icon: Icon(
                move ? Icons.drive_file_move_rounded : Icons.copy_rounded,
                size: 18,
              ),
              label: Text(move ? 'Перенести' : 'Копировать'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgress(PlayerProvider player) {
    final progress = _progress;
    final total = progress?.total ?? 0;
    final done = progress?.done ?? 0;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _moveMode(player)
                  ? Icons.drive_file_move_rounded
                  : Icons.copy_rounded,
              size: 48,
              color: AppTheme.accent,
            ),
            const SizedBox(height: 16),
            Text(
              total == 0 ? 'Подготовка…' : 'Обработано $done из $total',
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 17,
              ),
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: progress?.fraction,
                minHeight: 8,
                backgroundColor: AppTheme.surfaceLight,
                color: AppTheme.accent,
              ),
            ),
            if (progress != null && progress.bytesTotal > 0) ...[
              const SizedBox(height: 8),
              Text(
                '${formatBytes(progress.bytesDone)} из '
                '${formatBytes(progress.bytesTotal)}',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
            ],
            if (progress?.current.isNotEmpty == true) ...[
              const SizedBox(height: 10),
              Text(
                progress!.current,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
              ),
            ],
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _cancelling
                  ? null
                  : () async {
                      setState(() => _cancelling = true);
                      await _service.cancel();
                    },
              icon: _cancelling
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.stop_circle_outlined, size: 18),
              label: Text(_cancelling ? 'Останавливаем…' : 'Остановить'),
            ),
          ],
        ),
      ),
    );
  }

  void _toggleTrack(AudioTrack track, bool selected) {
    setState(() {
      if (selected) {
        _selectedIds.add(track.id);
      } else {
        _selectedIds.remove(track.id);
      }
    });
  }

  void _toggleFolder(
    PlayerProvider player,
    TrackFolder folder,
    bool selected,
  ) {
    final currentId = player.currentTrack?.id;
    final ids = <int>[
      for (final track in folder.tracks)
        if (!(_skipCurrent && currentId == track.id)) track.id,
    ];
    setState(() {
      if (selected) {
        _selectedIds.addAll(ids);
      } else {
        _selectedIds.removeAll(ids);
      }
    });
  }

  void _selectAll(PlayerProvider player, List<AudioTrack> visible) {
    setState(() {
      for (final track in visible) {
        if (_skipCurrent && player.currentTrack?.id == track.id) continue;
        _selectedIds.add(track.id);
      }
    });
  }

  Future<void> _chooseFolder() async {
    final player = context.read<PlayerProvider>();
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
  }

  Future<void> _start(
    PlayerProvider player,
    List<AudioTrack> selected,
  ) async {
    if (selected.isEmpty || _running) return;
    if (player.autoOrganizerRunning) {
      showNeonSnack(
        context,
        'Авто-организация уже выполняется. Дождитесь её завершения.',
        icon: Icons.hourglass_top_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final destinationUri = player.organizerDestinationUri;
    if (destinationUri == null || destinationUri.isEmpty) {
      showNeonSnack(
        context,
        'Сначала выберите папку назначения',
        icon: Icons.folder_off_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }

    final move = _moveMode(player);
    final destination = player.organizerDestinationName ?? 'выбранную папку';
    final bytes = selected.fold<int>(
      0,
      (sum, track) => sum + (track.size ?? 0),
    );
    final current = player.currentTrack;
    final includesCurrent =
        current != null && selected.any((track) => track.id == current.id);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(move ? 'Перенести треки?' : 'Скопировать треки?'),
        content: Text(
          '${selected.length} файлов · ${formatBytes(bytes)}\n'
          'Назначение: $destination\n\n'
          '${move ? 'Сначала будут созданы и проверены копии, затем Android '
              'попросит подтвердить удаление источников. При отмене останутся '
              'и копии, и оригиналы.' : 'Оригиналы останутся на месте.'}'
          '${includesCurrent ? '\n\nТекущий трек входит в выбор. '
              'Включите «Пропустить текущий трек», если не хотите его трогать.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(move ? 'Перенести' : 'Копировать'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final files = <Map<String, Object?>>[
      for (final track in selected)
        <String, Object?>{
          'id': track.id,
          'uri': track.uri,
          'path': track.data ?? '',
          'name': _nameFor(track),
          'size': track.size ?? 0,
        },
    ];

    player.setManualOrganizerRunning(true);
    setState(() {
      _running = true;
      _cancelling = false;
      _progress = null;
    });
    late final OrganizerCopyReport report;
    try {
      report = await _service.copyTracks(
        treeUri: destinationUri,
        files: files,
      );
    } finally {
      player.setManualOrganizerRunning(false);
    }
    if (!mounted) return;

    var deleted = 0;
    final handledItems = <OrganizerCopyItem>[
      ...report.copied,
      ...report.skipped,
    ];
    // Удаляем источники только проверенных файлов (непустой URI + полный SHA-256).
    if (move && report.ok && !report.cancelled && handledItems.isNotEmpty) {
      final byId = {for (final track in selected) track.id: track};
      final handledTracks = handledItems
          .where((item) => item.uri.isNotEmpty && item.sha256.length == 64)
          .map((item) => byId[item.id])
          .whereType<AudioTrack>()
          .toList(growable: false);
      if (handledTracks.isNotEmpty) {
        deleted = await player.deleteTracks(handledTracks, record: false);
      }
      if (!mounted) return;
    }

    final handledIds = handledItems.map((item) => item.id).toSet();
    setState(() {
      _running = false;
      _cancelling = false;
      _progress = null;
      _selectedIds.removeAll(handledIds);
    });
    unawaited(player.refreshLibrary());
    // MediaScanner индексирует копии асинхронно: повторный запрос через
    // мгновение подхватывает файлы, которые не успели появиться в MediaStore.
    Future<void>.delayed(const Duration(milliseconds: 1800), () {
      if (!mounted) return;
      unawaited(player.refreshLibrary());
    });

    await player.recordMediaOperation(
      MediaOperation.now(
        kind: move ? MediaOperationKind.move : MediaOperationKind.copy,
        requested: selected.length,
        copied: report.copied.length,
        skipped: report.skipped.length,
        failed: report.failed.length,
        deleted: deleted,
        bytes: bytes,
        destination: player.organizerDestinationName,
        error: report.ok ? null : (report.error ?? 'copy_failed'),
        cancelled: report.cancelled,
      ),
    );
    if (!mounted) return;

    await _showReport(
      report,
      requested: selected.length,
      moved: move,
      deleted: deleted,
    );
  }

  Future<void> _showReport(
    OrganizerCopyReport report, {
    required int requested,
    required bool moved,
    required int deleted,
  }) async {
    if (!mounted) return;
    final title = !report.ok
        ? 'Операция не началась'
        : report.cancelled
            ? 'Операция остановлена'
            : 'Готово';
    final lines = <String>[];
    if (report.permissionDenied) {
      lines.add('Нет доступа к выбранной папке. Выберите её заново через '
          'системный диалог.');
    } else if (report.busy) {
      lines.add('Другая операция уже выполняется. Дождитесь её завершения.');
    } else if (report.error != null) {
      lines.add('Ошибка: ${report.error}');
    } else {
      lines.add('Скопировано: ${report.copied.length} из $requested');
      if (report.skipped.isNotEmpty) {
        lines.add('Уже были в папке (имя и содержимое совпали): '
            '${report.skipped.length}');
      }
      if (moved) {
        lines.add('Источники удалены: $deleted');
        final handled = report.copied.length + report.skipped.length;
        final remaining = handled - deleted;
        if (remaining > 0) {
          lines.add('Источники не удалены: $remaining — подтверждение '
              'отменено или файл недоступен. Копии сохранены.');
        }
      }
      if (report.cancelled) {
        lines.add('Операция остановлена. Уже скопированные файлы остались.');
      }
      if (report.failed.isNotEmpty) {
        lines.add('Ошибок: ${report.failed.length}');
        for (final failure in report.failed.take(3)) {
          lines.add('• ${failure.name}: ${failure.error}');
        }
      }
    }

    final canRetryFolder = report.permissionDenied;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(lines.join('\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Закрыть'),
          ),
          if (canRetryFolder)
            FilledButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _chooseFolder();
              },
              child: const Text('Выбрать папку'),
            ),
        ],
      ),
    );
  }

  static String _nameFor(AudioTrack track) {
    final path = track.data?.trim();
    if (path != null && path.isNotEmpty) {
      final name = fileNameOf(path);
      if (name.isNotEmpty) return name;
    }
    final uri = track.uri;
    final name = fileNameOf(uri);
    if (name.isNotEmpty && name.contains('.')) return name;
    return track.title;
  }

  static String queryCountLabel(int total, int filtered) => filtered == total
      ? 'Всего треков: $total'
      : 'Найдено: $filtered из $total';

  static String _tracksLabel(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod10 == 1 && mod100 != 11) return '$count трек';
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
      return '$count трека';
    }
    return '$count треков';
  }
}

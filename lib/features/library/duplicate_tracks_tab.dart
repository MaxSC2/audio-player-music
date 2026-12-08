import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format_bytes.dart';
import '../../models/audio_track.dart';
import '../../models/auto_organizer.dart';
import '../../models/duplicate_report.dart';
import '../../providers/player_provider.dart';
import '../../services/duplicate_scanner.dart';
import '../../services/media_hash_cache.dart';
import '../../services/media_hash_service.dart';
import '../../services/media_organizer_service.dart';
import '../../ui/theme.dart';
import '../../widgets/neon_snack.dart';
import 'media_organizer_screen.dart';

/// Менеджер дублей медиатеки.
///
/// Категория «100%» строится только по SHA-256 содержимого. Похожие
/// метаданные без совпадения байтов попадают в «Требуют проверки» и никогда
/// не удаляются автоматически.
class DuplicateTracksTab extends StatefulWidget {
  const DuplicateTracksTab({super.key});

  @override
  State<DuplicateTracksTab> createState() => _DuplicateTracksTabState();
}

enum _DuplicateMode { exact, review }

class _DuplicateTracksTabState extends State<DuplicateTracksTab>
    with AutomaticKeepAliveClientMixin {
  static const MediaHashService _hashService = MediaHashService();

  final Set<int> _selectedIds = <int>{};

  MediaHashCache? _cache;
  DuplicateReport? _report;
  DuplicateScanProgress? _progress;
  int? _reportEpoch;
  int? _scheduledEpoch;
  int _scanGeneration = 0;
  bool _scanning = false;
  bool _autoScanPaused = false;
  bool _deleting = false;
  bool _moving = false;
  bool _refreshing = false;
  _DuplicateMode _mode = _DuplicateMode.exact;

  @override
  bool get wantKeepAlive => true;

  bool get _busy => _deleting || _moving;

  @override
  void dispose() {
    _scanGeneration++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final dataEpoch = context.select<PlayerProvider, int>((p) => p.dataEpoch);
    final player = context.read<PlayerProvider>();
    final tracks = player.allTracks;

    if (dataEpoch != _reportEpoch) {
      _selectedIds.clear();
      _report = null;
      _progress = null;
      _reportEpoch = null;
      _scheduleScan(dataEpoch, tracks.length);
    }

    final report = _report;
    final exact = report?.exactGroups ?? const <ExactDuplicateGroup>[];
    final review = report?.reviewGroups ?? const <ReviewDuplicateGroup>[];
    if (report != null && !_scanning) {
      if (_mode == _DuplicateMode.exact && exact.isEmpty && review.isNotEmpty) {
        // После завершения скана переключаем пустую категорию на непустую.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _report == report && _mode == _DuplicateMode.exact) {
            setState(() => _mode = _DuplicateMode.review);
          }
        });
      }
    }

    return Column(
      children: [
        _buildHeader(context, player, tracks, report),
        const Divider(height: 1),
        if (_scanning)
          _buildScanProgress()
        else if (tracks.isEmpty)
          Expanded(
            child: _emptyState(
              'В медиатеке нет треков',
              Icons.library_music_outlined,
            ),
          )
        else if (report == null)
          Expanded(
            child: _emptyState(
              'Проверка ещё не запускалась',
              Icons.fingerprint_rounded,
              subtitle:
                  'Нажмите «Проверить содержимое», чтобы найти точные копии.',
            ),
          )
        else
          Expanded(child: _buildGroups(report)),
        if (report != null && _selectedIds.isNotEmpty && !_scanning)
          _buildSelectionBar(player, report),
      ],
    );
  }

  String _toleranceLabel(int milliseconds) {
    if (milliseconds <= 0) return 'строго';
    if (milliseconds % 1000 == 0) return '${milliseconds ~/ 1000} с';
    return '${(milliseconds / 1000).toStringAsFixed(1).replaceAll('.', ',')} с';
  }

  void _scheduleScan(int epoch, int trackCount) {
    if (_autoScanPaused ||
        _scanning ||
        _scheduledEpoch == epoch ||
        trackCount == 0) {
      return;
    }
    _scheduledEpoch = epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_scheduledEpoch != epoch || _scanning || _reportEpoch == epoch) return;
      unawaited(_startScan(epoch));
    });
  }

  Future<void> _startScan(int epoch) async {
    final generation = ++_scanGeneration;
    setState(() {
      _autoScanPaused = false;
      _scanning = true;
      _progress = const DuplicateScanProgress(checked: 0, total: 0);
      _scheduledEpoch = epoch;
    });
    try {
      final cache = _cache ??= await MediaHashCache.open();
      if (!mounted || generation != _scanGeneration) return;
      final player = context.read<PlayerProvider>();
      final tracks = player.allTracks;
      final result = await scanDuplicateReport(
        tracks: tracks,
        hasher: _hashService.hashTrack,
        cache: cache,
        durationToleranceMs: player.duplicateToleranceMs,
        onProgress: (progress) {
          if (!mounted || generation != _scanGeneration) return;
          setState(() => _progress = progress);
        },
        isCancelled: () => !mounted || generation != _scanGeneration,
      );
      if (!mounted || generation != _scanGeneration) return;
      if (result == null) {
        setState(() => _scanning = false);
        return;
      }
      setState(() {
        _report = result;
        _reportEpoch = epoch;
        _scanning = false;
        _progress = null;
        if (result.exactGroups.isNotEmpty) {
          _mode = _DuplicateMode.exact;
        } else if (result.reviewGroups.isNotEmpty) {
          _mode = _DuplicateMode.review;
        }
      });
    } catch (e) {
      if (!mounted || generation != _scanGeneration) return;
      setState(() => _scanning = false);
      showNeonSnack(
        context,
        'Не удалось проверить содержимое файлов',
        icon: Icons.error_outline_rounded,
        accent: AppTheme.accentPink,
      );
    }
  }

  void _cancelScan() {
    _scanGeneration++;
    setState(() {
      _autoScanPaused = true;
      _scanning = false;
      _progress = null;
      _scheduledEpoch = null;
    });
  }

  Widget _buildHeader(
    BuildContext context,
    PlayerProvider player,
    List<AudioTrack> tracks,
    DuplicateReport? report,
  ) {
    final exact = report?.exactGroups ?? const <ExactDuplicateGroup>[];
    final review = report?.reviewGroups ?? const <ReviewDuplicateGroup>[];
    final checked = report?.checkedFiles ?? 0;
    return Padding(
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
                  report == null
                      ? 'Дубликаты'
                      : '${exact.length + review.length} групп · '
                          '${report.exactFileCount + report.reviewFileCount} файлов',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
              PopupMenuButton<int>(
                tooltip: 'Допуск длительности',
                initialValue: player.duplicateToleranceMs,
                onSelected: (value) async {
                  await player.setDuplicateToleranceMs(value);
                  if (!mounted) return;
                  setState(() {
                    _report = null;
                    _reportEpoch = null;
                    _scheduledEpoch = null;
                  });
                  unawaited(_startScan(player.dataEpoch));
                },
                icon: const Icon(Icons.tune_rounded),
                itemBuilder: (context) => const <PopupMenuEntry<int>>[
                  PopupMenuItem<int>(value: 0, child: Text('Строго (0 мс)')),
                  PopupMenuItem<int>(value: 500, child: Text('0,5 секунды')),
                  PopupMenuItem<int>(value: 1000, child: Text('1 секунда')),
                  PopupMenuItem<int>(value: 2000, child: Text('2 секунды')),
                  PopupMenuItem<int>(value: 5000, child: Text('5 секунд')),
                ],
              ),
              IconButton(
                tooltip: 'Собрать медиатеку в одну папку',
                onPressed: _busy
                    ? null
                    : () => MediaOrganizerScreen.open(context),
                icon: const Icon(Icons.drive_file_move_rounded),
              ),
              IconButton(
                tooltip: _scanning ? 'Идёт проверка' : 'Проверить содержимое',
                onPressed: _scanning
                    ? null
                    : () {
                        setState(() {
                          _report = null;
                          _reportEpoch = null;
                          _scheduledEpoch = null;
                        });
                        unawaited(_startScan(player.dataEpoch));
                      },
                icon: const Icon(Icons.fingerprint_rounded),
              ),
              IconButton(
                tooltip: 'Обновить медиатеку',
                onPressed: _refreshing || _busy || _scanning
                    ? null
                    : () => _refreshLibrary(player),
                icon: _refreshing
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync_rounded),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '100% — только совпадение размера и SHA-256 содержимого. '
            'Похожие теги без совпадения байтов требуют ручной проверки. '
            'Допуск длительности: ${_toleranceLabel(player.duplicateToleranceMs)}.',
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              height: 1.35,
            ),
          ),
          if (report != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _CategoryCard(
                    title: '100% совпадения',
                    subtitle: exact.isEmpty
                        ? 'не найдены'
                        : '${exact.length} групп · ${report.exactFileCount} файлов',
                    trailing: formatBytes(report.exactWastedBytes),
                    icon: Icons.verified_rounded,
                    accent: AppTheme.accentCyan,
                    selected: _mode == _DuplicateMode.exact,
                    onTap: () => setState(() => _mode = _DuplicateMode.exact),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _CategoryCard(
                    title: 'Требуют проверки',
                    subtitle: review.isEmpty
                        ? 'не найдены'
                        : '${review.length} групп · ${report.reviewFileCount} файлов',
                    trailing: 'метаданные',
                    icon: Icons.help_outline_rounded,
                    accent: AppTheme.accentAmber,
                    selected: _mode == _DuplicateMode.review,
                    onTap: () => setState(() => _mode = _DuplicateMode.review),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              report.totalCandidates == 0
                  ? 'Файлов одинакового размера нет — побайтовых копий быть не может.'
                  : 'Проверено $checked из ${report.totalCandidates} файлов '
                      '· прочитано ${report.hashedFiles}'
                      '${report.cacheHits > 0 ? ' · из кэша ${report.cacheHits}' : ''}'
                      '${report.failedHashes > 0 ? ' · ошибок ${report.failedHashes}' : ''}',
              style: TextStyle(
                color: report.failedHashes > 0
                    ? AppTheme.accentAmber
                    : AppTheme.textMuted,
                fontSize: 11,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildScanProgress() {
    final progress = _progress;
    final fraction = progress?.fraction;
    final total = progress?.total ?? 0;
    return Expanded(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.fingerprint_rounded,
                  size: 46, color: AppTheme.accentCyan),
              const SizedBox(height: 16),
              Text(
                total == 0
                    ? 'Ищем файлы одинакового размера…'
                    : 'Проверяем SHA-256: ${progress?.checked ?? 0} из $total',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: fraction,
                  minHeight: 8,
                  backgroundColor: AppTheme.surfaceLight,
                  color: AppTheme.accentCyan,
                ),
              ),
              if (progress?.currentTitle != null && total > 0) ...[
                const SizedBox(height: 12),
                Text(
                  progress!.currentTitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                ),
              ],
              const SizedBox(height: 8),
              TextButton(
                onPressed: _cancelScan,
                child: const Text('Отмена'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGroups(DuplicateReport report) {
    final exact = report.exactGroups;
    final review = report.reviewGroups;
    final exactIds = <int>{
      for (final group in exact)
        for (final track in group.tracks) track.id,
    };

    if (_mode == _DuplicateMode.exact && exact.isEmpty) {
      return _emptyState(
        'Точных копий не найдено',
        Icons.verified_rounded,
        subtitle: report.reviewGroups.isEmpty
            ? 'Все файлы уникальны по содержимому.'
            : 'Похожие записи есть в категории «Требуют проверки».',
      );
    }
    if (_mode == _DuplicateMode.review && review.isEmpty) {
      return _emptyState(
        'Похожих записей нет',
        Icons.help_outline_rounded,
        subtitle: 'Все найденные копии совпали побайтово.',
      );
    }

    final count = _mode == _DuplicateMode.exact ? exact.length : review.length;
    return ListView.builder(
      padding: const EdgeInsets.only(top: 6, bottom: 18),
      itemCount: count,
      itemBuilder: (context, index) {
        if (_mode == _DuplicateMode.exact) {
          return _buildExactCard(exact[index]);
        }
        return _buildReviewCard(review[index], exactIds);
      },
    );
  }

  Widget _buildExactCard(ExactDuplicateGroup group) {
    final selectedCount = group.tracks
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
          backgroundColor: AppTheme.accentCyan.withValues(alpha: 0.14),
          child: Icon(Icons.verified_rounded, color: AppTheme.accentCyan),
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
          '${group.tracks.first.artist} · ${group.tracks.length} файла · '
          '${formatBytes(group.size)} · SHA-256 совпал',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppTheme.textSecondary),
        ),
        trailing: _Badge(
          text: '100%',
          color: AppTheme.accentCyan,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Можно освободить ${formatBytes(group.wastedBytes)}. '
                    'Оставьте хотя бы один файл.',
                    style: TextStyle(
                      color: AppTheme.textMuted,
                      fontSize: 11,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _busy || group.tracks.length < 2
                      ? null
                      : () => _selectAllExceptFirst(group.tracks),
                  child: Text(selectedCount == 0
                      ? 'Выбрать копии'
                      : 'Снять выбор группы'),
                ),
              ],
            ),
          ),
          for (var index = 0; index < group.tracks.length; index++)
            _DuplicateTrackRow(
              track: group.tracks[index],
              selected: _selectedIds.contains(group.tracks[index].id),
              disabled: _busy,
              recommended: index == 0,
              badge: index == 0 ? 'оставить' : null,
              onChanged: (selected) =>
                  _toggleTrack(group.tracks, group.tracks[index], selected),
            ),
        ],
      ),
    );
  }

  Widget _buildReviewCard(
    ReviewDuplicateGroup group,
    Set<int> exactIds,
  ) {
    final color = group.confidence == DuplicateConfidence.high
        ? AppTheme.accentAmber
        : group.confidence == DuplicateConfidence.medium
            ? AppTheme.accent
            : AppTheme.textMuted;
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
          backgroundColor: color.withValues(alpha: 0.14),
          child: Icon(Icons.help_outline_rounded, color: color),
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
          '${group.tracks.first.artist} · ${group.tracks.length} версии\n'
          '${group.reason}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppTheme.textSecondary),
        ),
        trailing: _Badge(
          text: group.confidence.label,
          color: color,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Байты файлов различаются. Это не 100% дубликат — '
                    'решение принимает пользователь.',
                    style: TextStyle(
                      color: AppTheme.textMuted,
                      fontSize: 11,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _busy || group.tracks.length < 2
                      ? null
                      : () => _selectAllExceptFirst(group.tracks),
                  child: const Text('Выбрать копии'),
                ),
              ],
            ),
          ),
          for (var index = 0; index < group.tracks.length; index++)
            _DuplicateTrackRow(
              track: group.tracks[index],
              selected: _selectedIds.contains(group.tracks[index].id),
              disabled: _busy,
              recommended: index == 0,
              badge: exactIds.contains(group.tracks[index].id)
                  ? 'есть 100% копия'
                  : null,
              onChanged: (selected) =>
                  _toggleTrack(group.tracks, group.tracks[index], selected),
            ),
        ],
      ),
    );
  }

  Widget _buildSelectionBar(PlayerProvider player, DuplicateReport report) {
    final selected = player.allTracks
        .where((track) => _selectedIds.contains(track.id))
        .toList(growable: false);
    if (selected.isEmpty) return const SizedBox.shrink();
    final bytes = selected.fold<int>(0, (sum, track) => sum + (track.size ?? 0));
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
                'Выбрано: ${selected.length} · ${formatBytes(bytes)}',
                style: TextStyle(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            IconButton.filledTonal(
              tooltip: 'Переместить в карантин',
              onPressed: _busy ? null : () => _moveToQuarantine(player, selected),
              icon: _moving
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.inventory_2_outlined, size: 20),
            ),
            const SizedBox(width: 6),
            FilledButton.icon(
              onPressed: _busy ? null : () => _confirmDelete(player, selected),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444),
                foregroundColor: Colors.white,
              ),
              icon: _deleting
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.delete_outline_rounded, size: 18),
              label: Text('Удалить (${selected.length})'),
            ),
          ],
        ),
      ),
    );
  }

  void _toggleTrack(
    List<AudioTrack> group,
    AudioTrack track,
    bool selected,
  ) {
    if (selected && _wouldRemoveAllInAnyGroup(track.id)) {
      showNeonSnack(
        context,
        'Оставьте хотя бы один файл в каждой группе',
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

  bool _selectionKeepsOnePerGroup(List<AudioTrack> selected) {
    final report = _report;
    if (report == null) return true;
    final selectedIds = selected.map((track) => track.id).toSet();
    final groups = <List<AudioTrack>>[
      for (final group in report.exactGroups) group.tracks,
      for (final group in report.reviewGroups) group.tracks,
    ];
    for (final group in groups) {
      final groupIds = group.map((track) => track.id).toSet();
      if (groupIds.every(selectedIds.contains)) return false;
    }
    return true;
  }

  bool _wouldRemoveAllInAnyGroup(int trackId) {
    final report = _report;
    if (report == null) return false;
    final groups = <List<AudioTrack>>[
      for (final group in report.exactGroups) group.tracks,
      for (final group in report.reviewGroups) group.tracks,
    ];
    for (final group in groups) {
      if (!group.any((track) => track.id == trackId)) continue;
      final selected = group
          .where((track) => _selectedIds.contains(track.id))
          .length;
      if (selected >= group.length - 1) return true;
    }
    return false;
  }

  void _selectAllExceptFirst(List<AudioTrack> group) {
    if (group.length < 2) return;
    final allSelected =
        group.every((track) => _selectedIds.contains(track.id));
    setState(() {
      if (allSelected) {
        _selectedIds.removeAll(group.map((track) => track.id));
      } else {
        _selectedIds.removeAll(group.map((track) => track.id));
        _selectedIds.addAll(group.skip(1).map((track) => track.id));
      }
    });
  }

  Future<void> _refreshLibrary(PlayerProvider player) async {
    setState(() => _refreshing = true);
    try {
      final result = await player.refreshLibrary(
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
      } else {
        setState(() {
          _report = null;
          _reportEpoch = null;
          _scheduledEpoch = null;
        });
        unawaited(_startScan(player.dataEpoch));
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

  Future<void> _confirmDelete(
    PlayerProvider player,
    List<AudioTrack> selected,
  ) async {
    if (selected.isEmpty) return;
    if (!_selectionKeepsOnePerGroup(selected)) {
      showNeonSnack(
        context,
        'Нельзя удалить все файлы группы. Оставьте хотя бы один.',
        icon: Icons.info_outline_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    final reviewSelected = _mode == _DuplicateMode.review;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(reviewSelected ? 'Удалить без проверки?' : 'Удалить копии?'),
        content: Text(
          'Выбрано ${selected.length} файлов. Android покажет системный '
          'запрос на удаление. В каждой группе останется хотя бы один файл.'
          '${reviewSelected ? '\n\nСодержимое выбранных файлов отличается от '
              'остальных — это не точные копии.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
            ),
            child: const Text('Продолжить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deleting = true);
    try {
      final deleted = await player.deleteTracks(selected);
      if (!mounted) return;
      setState(() {
        _selectedIds.clear();
        _deleting = false;
        _report = null;
        _reportEpoch = null;
        _scheduledEpoch = null;
      });
      showNeonSnack(
        context,
        deleted == 0 ? 'Файлы не удалены' : 'Удалено файлов: $deleted',
        icon: deleted == 0
            ? Icons.info_outline_rounded
            : Icons.delete_outline_rounded,
        accent: deleted == 0 ? AppTheme.accentAmber : AppTheme.accentCyan,
      );
      unawaited(_startScan(player.dataEpoch));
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

  Future<void> _moveToQuarantine(
    PlayerProvider player,
    List<AudioTrack> selected,
  ) async {
    if (selected.isEmpty || _busy) return;
    if (!player.systemDeleteConfirmationSupported) {
      showNeonSnack(
        context,
        'На этой версии Android нет системного подтверждения удаления. '
        'Перемещение в карантин недоступно; можно удалить копии или оставить '
        'их.',
        icon: Icons.info_outline_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }
    if (!_selectionKeepsOnePerGroup(selected)) {
      showNeonSnack(
        context,
        'Нельзя переместить все файлы группы. Оставьте хотя бы один.',
        icon: Icons.info_outline_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }

    var destination = player.quarantineDestinationUri;
    var destinationName = player.quarantineDestinationName;
    if (destination == null || destination.isEmpty) {
      final folder = await MediaOrganizerService.instance.pickFolder();
      if (!mounted) return;
      if (folder == null) {
        showNeonSnack(
          context,
          'Карантин не выбран — файлы остались на месте',
          icon: Icons.folder_off_rounded,
          accent: AppTheme.accentAmber,
        );
        return;
      }
      destinationName = folder.display.isEmpty ? folder.name : folder.display;
      await player.setQuarantineDestination(folder.uri, destinationName);
      destination = folder.uri;
      if (!mounted) return;
    }

    final reviewSelected = _mode == _DuplicateMode.review;
    final bytes = selected.fold<int>(
      0,
      (sum, track) => sum + (track.size ?? 0),
    );
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Переместить в карантин?'),
        content: Text(
          'Файлов: ${selected.length} · ${formatBytes(bytes)}\n'
          'Папка карантина: ${destinationName ?? destination}\n\n'
          'Сначала будут созданы и проверены копии (размер и SHA-256), затем '
          'Android попросит подтвердить удаление оригиналов. Если отменить '
          'подтверждение, оригиналы останутся в библиотеке, а копии — в '
          'карантине.'
          '${reviewSelected ? '\n\nВыбраны файлы из «Требуют проверки»: их '
              'содержимое не совпадает побайтово.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, 'folder'),
            child: const Text('Сменить папку'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, 'move'),
            child: const Text('Переместить'),
          ),
        ],
      ),
    );
    if (!mounted) return;

    if (action == 'folder') {
      final folder = await MediaOrganizerService.instance.pickFolder();
      if (!mounted || folder == null) return;
      await player.setQuarantineDestination(
        folder.uri,
        folder.display.isEmpty ? folder.name : folder.display,
      );
      if (!mounted) return;
      await _moveToQuarantine(player, selected);
      return;
    }
    if (action != 'move') return;

    setState(() => _moving = true);
    try {
      final summary = await player.moveToQuarantine(selected);
      if (!mounted) return;
      if (summary == null) {
        setState(() => _moving = false);
        showNeonSnack(
          context,
          'Не удалось начать перемещение в карантин',
          icon: Icons.info_outline_rounded,
          accent: AppTheme.accentAmber,
        );
        return;
      }
      setState(() {
        _selectedIds.clear();
        _moving = false;
        _report = null;
        _reportEpoch = null;
        _scheduledEpoch = null;
      });
      await _showQuarantineReport(summary);
      if (!mounted) return;
      unawaited(_startScan(player.dataEpoch));
    } catch (_) {
      if (!mounted) return;
      setState(() => _moving = false);
      showNeonSnack(
        context,
        'Не удалось переместить файлы в карантин',
        icon: Icons.error_outline_rounded,
        accent: AppTheme.accentPink,
      );
    }
  }

  Future<void> _showQuarantineReport(AutoOrganizerRun summary) async {
    if (!mounted) return;
    final lines = <String>[];
    if (summary.error == 'permission') {
      lines.add('Нет доступа к папке карантина. Выберите её заново.');
    } else if (summary.error == 'folder') {
      lines.add('Папка карантина не выбрана.');
    } else if (summary.error == 'unsupported') {
      lines.add('На этой версии Android нет системного подтверждения удаления. '
          'Перемещение в карантин недоступно.');
    } else if (summary.error == 'busy') {
      lines.add('Дождитесь завершения другой операции и повторите.');
    } else if (summary.error != null) {
      lines.add('Ошибка: ${summary.error}');
    } else {
      lines.add('Скопировано в карантин: ${summary.copied}');
      if (summary.skipped > 0) {
        lines.add('Уже было в папке (имя и содержимое совпали): '
            '${summary.skipped}');
      }
      lines.add('Оригиналы удалены: ${summary.deleted}');
      if (summary.pending > 0) {
        lines.add('Оригиналы не удалены: ${summary.pending} — подтверждение '
            'отменено или файл недоступен. Копии в карантине сохранены, '
            'файлы остались в библиотеке.');
      }
      if (summary.cancelled) {
        lines.add('Операция остановлена. Уже скопированные файлы остались '
            'в карантине.');
      }
      if (summary.failed > 0) {
        lines.add('Ошибок копирования: ${summary.failed}');
      }
      lines.add('Вернуть файлы можно в Настройках → «Карантин дублей»: '
          'копии останутся и в карантине.');
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(summary.ok ? 'Карантин' : 'Не удалось переместить'),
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

  Widget _emptyState(String title, IconData icon, {String? subtitle}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 46, color: AppTheme.textMuted),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CategoryCard extends StatelessWidget {
  const _CategoryCard({
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.icon,
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final String trailing;
  final IconData icon;
  final Color accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.12) : AppTheme.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? accent.withValues(alpha: 0.7) : AppTheme.cardBorder,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: accent, size: 17),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 11,
                height: 1.25,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              trailing,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: accent,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _DuplicateTrackRow extends StatelessWidget {
  const _DuplicateTrackRow({
    required this.track,
    required this.selected,
    required this.disabled,
    required this.onChanged,
    this.recommended = false,
    this.badge,
  });

  final AudioTrack track;
  final bool selected;
  final bool disabled;
  final ValueChanged<bool> onChanged;
  final bool recommended;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final path = track.data?.trim();
    final details = <String>[
      if (recommended) 'рекомендуется оставить',
      track.formattedDuration,
      if (track.formattedSize.isNotEmpty) track.formattedSize,
    ].join(' · ');
    return CheckboxListTile(
      value: selected,
      onChanged: disabled ? null : (value) => onChanged(value ?? false),
      activeColor: AppTheme.accentPink,
      controlAffinity: ListTileControlAffinity.leading,
      title: Row(
        children: [
          Expanded(
            child: Text(
              path != null && path.isNotEmpty ? _fileName(path) : track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textPrimary, fontSize: 13),
            ),
          ),
          if (badge != null) ...[
            const SizedBox(width: 6),
            _Badge(
              text: badge!,
              color: badge == 'оставить'
                  ? AppTheme.accentGreen
                  : AppTheme.accentCyan,
            ),
          ],
        ],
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

String _fileName(String path) {
  final index = path.lastIndexOf('/');
  return index >= 0 && index + 1 < path.length ? path.substring(index + 1) : path;
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format_bytes.dart';
import '../../models/acoustic_fingerprint.dart';
import '../../models/audio_track.dart';
import '../../models/auto_organizer.dart';
import '../../models/duplicate_report.dart';
import '../../providers/player_provider.dart';
import '../../services/acoustic_fingerprint_cache.dart';
import '../../services/acoustic_fingerprint_service.dart';
import '../../services/acoustic_scanner.dart';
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
  const DuplicateTracksTab({super.key, this.bottomInset = 0});

  /// Высота плавающего мини-плеера и нижней навигации, чтобы последние
  /// элементы и панель действий не прятались под ними.
  final double bottomInset;

  @override
  State<DuplicateTracksTab> createState() => _DuplicateTracksTabState();
}

enum _DuplicateMode { exact, review, acoustic }

class _DuplicateTracksTabState extends State<DuplicateTracksTab>
    with AutomaticKeepAliveClientMixin {
  static const MediaHashService _hashService = MediaHashService();
  static const AcousticFingerprintService _acousticService =
      AcousticFingerprintService();

  final Set<int> _selectedIds = <int>{};

  MediaHashCache? _cache;
  DuplicateReport? _report;
  DuplicateScanProgress? _progress;
  int? _reportEpoch;
  int? _scheduledEpoch;
  int? _signatureValue;
  int? _signatureLength;
  List<AudioTrack>? _signatureTracks;

  /// ID, удалённые на этом экране. MediaStore иногда ещё несколько секунд
  /// возвращает такие строки в выдаче. Не считаем их изменением библиотеки,
  /// иначе build запускает полный скан и блокирует кнопки.
  final Set<int> _removedIds = <int>{};
  int _scanGeneration = 0;
  bool _scanning = false;
  bool _autoScanPaused = false;
  bool _deleting = false;
  bool _moving = false;
  bool _refreshing = false;
  _DuplicateMode _mode = _DuplicateMode.exact;
  _DuplicateMode _returnMode = _DuplicateMode.exact;

  AcousticFingerprintCache? _acousticCache;
  AcousticScanReport? _acousticReport;
  AcousticScanProgress? _acousticProgress;
  int _acousticGeneration = 0;
  bool _acousticScanning = false;
  bool _acousticCancelling = false;
  bool _acousticCancelRequested = false;
  int? _acousticEpoch;
  bool? _acousticAvailable;
  AcousticEngineDiagnostics? _acousticDiagnostics;
  DateTime? _acousticStartedAt;
  bool _acousticBackground = false;
  DateTime _lastAcousticNotificationAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _acousticRateAt;
  int _acousticRateChecked = 0;
  Duration? _acousticEta;
  DateTime? _scanRateAt;
  int _scanRateChecked = 0;
  DuplicateScanPhase? _scanRatePhase;
  Duration? _scanEta;
  bool _scanBackground = false;
  DateTime _lastScanNotificationAt = DateTime.fromMillisecondsSinceEpoch(0);
  late final void Function() _nativeCancelCallback = _handleNativeCancel;

  @override
  bool get wantKeepAlive => true;

  bool get _busy => _deleting || _moving || _acousticScanning;

  double get _listBottomPadding => 18 + widget.bottomInset;

  @override
  void initState() {
    super.initState();
    AcousticFingerprintService.onCancelRequested = _nativeCancelCallback;
    unawaited(_checkAcousticAvailability());
  }

  void _handleNativeCancel() {
    if (!mounted) return;
    if (_acousticScanning) {
      setState(() => _acousticCancelling = true);
      _acousticCancelRequested = true;
    } else if (_scanning) {
      _cancelScan();
    }
  }

  Future<void> _checkAcousticAvailability({bool retry = false}) async {
    final diagnostics = await _acousticService.diagnostics(retry: retry);
    if (!mounted) return;
    setState(() {
      _acousticDiagnostics = diagnostics;
      _acousticAvailable = diagnostics.available;
    });
  }

  @override
  void dispose() {
    _scanGeneration++;
    _acousticGeneration++;
    _acousticCancelRequested = true;
    if (identical(
      AcousticFingerprintService.onCancelRequested,
      _nativeCancelCallback,
    )) {
      AcousticFingerprintService.onCancelRequested = null;
    }
    unawaited(_acousticService.cancel());
    unawaited(_acousticService.stopForegroundScan());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // dataEpoch меняется и от избранного, и от истории прослушиваний.
    // Для дублей важны только сами файлы, поэтому сравниваем подпись
    // библиотеки, а не общий счётчик данных.
    context.select<PlayerProvider, int>((p) => p.dataEpoch);
    final player = context.read<PlayerProvider>();
    final tracks = player.allTracks;
    final scanTracks = _scanTracks(tracks);
    final librarySignature = identical(scanTracks, tracks)
        ? _librarySignature(scanTracks)
        : _signatureOf(scanTracks);

    // Пока идёт удаление или ручное обновление, библиотека меняется
    // постепенно. Не сбрасываем отчёт в этот момент: после удаления его
    // отфильтрует _applyRemovedTracks, после обновления — _refreshLibrary.
    final skipSignatureReset = _deleting || _moving || _refreshing;

    if (!skipSignatureReset &&
        _acousticEpoch != null &&
        librarySignature != _acousticEpoch) {
      _acousticReport = null;
      _acousticProgress = null;
      _acousticScanning = false;
      _acousticCancelling = false;
      _acousticCancelRequested = true;
      _acousticStartedAt = null;
      _acousticEpoch = null;
      _acousticBackground = false;
      _acousticGeneration++;
      unawaited(_acousticService.cancel());
      unawaited(_acousticService.stopForegroundScan());
    }

    if (!skipSignatureReset && librarySignature != _reportEpoch) {
      _selectedIds.clear();
      _report = null;
      _progress = null;
      _reportEpoch = null;
      _scheduleScan(librarySignature, scanTracks.length);
    }

    final report = _report;
    final exact = report?.exactGroups ?? const <ExactDuplicateGroup>[];
    final review = report?.reviewGroups ?? const <ReviewDuplicateGroup>[];
    if (report != null && !_scanning && _mode != _DuplicateMode.acoustic) {
      if (_mode == _DuplicateMode.exact && exact.isEmpty && review.isNotEmpty) {
        // После завершения скана переключаем пустую категорию на непустую.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _report == report && _mode == _DuplicateMode.exact) {
            setState(() => _mode = _DuplicateMode.review);
          }
        });
      }
    }

    final acousticMode = _mode == _DuplicateMode.acoustic;
    return Column(
      children: [
        _buildHeader(context, player, tracks, report),
        const Divider(height: 1),
        if (acousticMode) ...<Widget>[
          if (_acousticScanning)
            _buildAcousticProgress()
          else if (tracks.isEmpty)
            Expanded(
              child: _emptyState(
                'В медиатеке нет треков',
                Icons.library_music_outlined,
              ),
            )
          else if (_acousticReport == null)
            _buildAcousticIntro(player, tracks)
          else
            Expanded(child: _buildAcousticGroups(player, _acousticReport!)),
        ] else if (_scanning)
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
        if (_selectedIds.isNotEmpty && !_scanning && !_acousticScanning)
          Padding(
            padding: EdgeInsets.only(bottom: widget.bottomInset),
            child: _buildSelectionBar(player),
          ),
      ],
    );
  }

  String get _acousticCardSubtitle {
    if (_acousticCancelling) return 'останавливаем…';
    if (_acousticScanning) return 'идёт проверка…';
    final report = _acousticReport;
    if (report == null) return 'сравнение самого звука, а не тегов';
    return '${report.groups.length} групп · ${report.fileCount} файлов';
  }

  void _selectMode(_DuplicateMode mode) {
    if (_mode == mode) return;
    setState(() {
      if (_mode != _DuplicateMode.acoustic && mode == _DuplicateMode.acoustic) {
        _returnMode = _mode;
      }
      _mode = mode;
      _selectedIds.clear();
    });
  }

  void _leaveAcousticMode() {
    _selectMode(_returnMode);
  }

  void _rescanLibrary(PlayerProvider player) {
    unawaited(_startScan(_signatureFor(player)));
  }

  /// Список для сканов без файлов, которые уже удалены на этом экране.
  List<AudioTrack> _scanTracks(List<AudioTrack> tracks) {
    if (_removedIds.isEmpty) return tracks;
    return tracks
        .where((track) => !_removedIds.contains(track.id))
        .toList(growable: false);
  }

  int _signatureFor(PlayerProvider player) {
    final tracks = player.allTracks;
    if (_removedIds.isEmpty) return _librarySignature(tracks);
    return _signatureOf(
      tracks.where((track) => !_removedIds.contains(track.id)),
    );
  }

  int _signatureOf(Iterable<AudioTrack> tracks) => Object.hashAllUnordered(
        tracks.map(
          (track) => Object.hash(
            track.id,
            track.title,
            track.artist,
            track.album,
            track.duration,
            track.size,
            track.dateAdded,
            track.dateModified,
            track.uri,
            track.data,
          ),
        ),
      );

  /// Подпись именно файлов библиотеки: избранное, история и порядок
  /// сортировки её не меняют, поэтому не сбрасывают готовый отчёт и не
  /// перезапускают сканы.
  int _librarySignature(List<AudioTrack> tracks) {
    // Список библиотеки может меняться на месте (removeWhere при удалении),
    // поэтому одной идентичности мало: длина тоже входит в ключ кэша.
    if (identical(tracks, _signatureTracks) &&
        tracks.length == _signatureLength &&
        _signatureValue != null) {
      return _signatureValue!;
    }
    final value = _signatureOf(tracks);
    _signatureTracks = tracks;
    _signatureLength = tracks.length;
    _signatureValue = value;
    return value;
  }

  /// Отменяет текущий SHA-скан, не включая паузу автопроверки.
  void _abortShaScan() {
    if (_scanning) {
      _scanGeneration++;
      _scanning = false;
      _progress = null;
      _scanEta = null;
      _scanBackground = false;
      unawaited(_acousticService.stopForegroundScan());
    }
    _scheduledEpoch = null;
  }

  /// Останавливает акустический скан, чтобы ручное действие не ждало его.
  void _abortAcousticScan() {
    if (!_acousticScanning) return;
    _acousticGeneration++;
    _acousticCancelRequested = true;
    _acousticScanning = false;
    _acousticCancelling = false;
    _acousticProgress = null;
    _acousticStartedAt = null;
    _acousticEpoch = null;
    _acousticBackground = false;
    unawaited(_acousticService.cancel());
    unawaited(_acousticService.stopForegroundScan());
  }

  /// Ручной перезапуск SHA-скана: работает даже если автоскан уже идёт.
  void _startManualScan(PlayerProvider player) {
    if (_deleting || _moving || _refreshing) return;
    setState(() {
      _abortAcousticScan();
      _abortShaScan();
      _autoScanPaused = false;
      _selectedIds.clear();
      _report = null;
      _reportEpoch = null;
    });
    _rescanLibrary(player);
    showNeonSnack(
      context,
      'Проверка содержимого запущена',
      icon: Icons.fingerprint_rounded,
      accent: AppTheme.accentCyan,
    );
  }

  /// Убирает удалённые файлы из готовых отчётов и сдвигает эпохи на новую
  /// подпись библиотеки. Так build не запускает полный SHA/акустический скан.
  void _applyRemovedTracks(PlayerProvider player, Set<int> removedIds) {
    if (removedIds.isEmpty) return;
    _removedIds.addAll(removedIds);
    final signature = _signatureFor(player);
    _report = _report?.withoutTrackIds(removedIds);
    _acousticReport = _acousticReport?.withoutTrackIds(removedIds);
    _abortShaScan();
    _abortAcousticScan();
    _reportEpoch = signature;
    if (_acousticReport != null) _acousticEpoch = signature;
    if (_mode == _DuplicateMode.exact &&
        (_report?.exactGroups.isEmpty ?? false) &&
        (_report?.reviewGroups.isNotEmpty ?? false)) {
      _mode = _DuplicateMode.review;
    } else if (_mode == _DuplicateMode.review &&
        (_report?.reviewGroups.isEmpty ?? false) &&
        (_report?.exactGroups.isNotEmpty ?? false)) {
      _mode = _DuplicateMode.exact;
    }
  }

  String _toleranceLabel(int milliseconds) {
    if (milliseconds <= 0) return 'строго';
    if (milliseconds % 1000 == 0) return '${milliseconds ~/ 1000} с';
    return '${(milliseconds / 1000).toStringAsFixed(1).replaceAll('.', ',')} с';
  }

  void _scheduleScan(int epoch, int trackCount) {
    if (_autoScanPaused ||
        _scanning ||
        _acousticScanning ||
        _scheduledEpoch == epoch ||
        trackCount == 0) {
      return;
    }
    _scheduledEpoch = epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_scheduledEpoch != epoch || _scanning || _reportEpoch == epoch) {
        return;
      }
      if (_acousticScanning) {
        // Освободим эпоху: после акустического скана build снова запланирует
        // проверку SHA-256.
        _scheduledEpoch = null;
        return;
      }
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
      _scanRateAt = null;
      _scanRateChecked = 0;
      _scanRatePhase = null;
      _scanEta = null;
      _scanBackground = false;
      _lastScanNotificationAt = DateTime.fromMillisecondsSinceEpoch(0);
    });
    try {
      final player = context.read<PlayerProvider>();
      final tracks = _scanTracks(player.allTracks);
      final background = await _acousticService.startForegroundScan(
        tracks.length,
        title: 'Проверка дублей',
      );
      if (!mounted || generation != _scanGeneration) {
        if (!_scanning) {
          unawaited(_acousticService.stopForegroundScan());
        }
        return;
      }
      setState(() => _scanBackground = background);

      final cache = _cache ??= await MediaHashCache.open();
      if (!mounted || generation != _scanGeneration) return;
      final result = await scanDuplicateReport(
        tracks: tracks,
        hasher: _hashService.hashTrack,
        quickHasher: _hashService.quickSignature,
        cache: cache,
        durationToleranceMs: player.duplicateToleranceMs,
        onProgress: (progress) {
          if (!mounted || generation != _scanGeneration) return;
          setState(() {
            _progress = progress;
            _updateScanEta(progress);
          });
          _pushScanNotification(progress);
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
        if (_mode != _DuplicateMode.acoustic) {
          if (result.exactGroups.isNotEmpty) {
            _mode = _DuplicateMode.exact;
          } else if (result.reviewGroups.isNotEmpty) {
            _mode = _DuplicateMode.review;
          }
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
    } finally {
      if (generation == _scanGeneration) {
        await _acousticService.stopForegroundScan();
        if (mounted) {
          setState(() => _scanBackground = false);
        } else {
          _scanBackground = false;
        }
      }
    }
  }

  void _cancelScan() {
    _scanGeneration++;
    unawaited(_acousticService.stopForegroundScan());
    setState(() {
      _autoScanPaused = true;
      _scanning = false;
      _progress = null;
      _scheduledEpoch = null;
      _scanEta = null;
      _scanRateAt = null;
      _scanBackground = false;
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
    final acousticMode = _mode == _DuplicateMode.acoustic;
    final title = acousticMode
        ? (_acousticReport == null
            ? 'Похоже по звуку'
            : '${_acousticReport!.groups.length} групп · '
                '${_acousticReport!.fileCount} файлов')
        : report == null
            ? 'Дубликаты'
            : '${exact.length + review.length} групп · '
                '${report.exactFileCount + report.reviewFileCount} файлов';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (acousticMode)
                _headerIconButton(
                  tooltip: 'Назад к дублям',
                  onPressed: _leaveAcousticMode,
                  icon: Icon(Icons.arrow_back_rounded, color: AppTheme.accent),
                )
              else
                Icon(Icons.content_copy_rounded, color: AppTheme.accent),
              SizedBox(width: acousticMode ? 2 : 10),
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: AppTheme.textPrimary,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          height: 1.2,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: acousticMode
                          ? 'О акустическом движке'
                          : 'Как работает проверка дублей',
                      onPressed: () => acousticMode
                          ? _showAcousticEngineHelp(context)
                          : _showDuplicateHelp(context, player, report),
                      icon: const Icon(Icons.help_outline_rounded),
                      iconSize: 19,
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                    ),
                  ],
                ),
              ),
              _headerIconButton(
                tooltip: 'Собрать медиатеку в одну папку',
                onPressed:
                    _busy ? null : () => MediaOrganizerScreen.open(context),
                icon: const Icon(Icons.drive_file_move_rounded),
              ),
              _headerIconButton(
                tooltip: _scanning
                    ? 'Проверить содержимое заново'
                    : 'Проверить содержимое',
                onPressed: _deleting || _moving || _refreshing
                    ? null
                    : () => _startManualScan(player),
                icon: const Icon(Icons.fingerprint_rounded),
              ),
              _headerIconButton(
                tooltip: 'Обновить медиатеку',
                onPressed: _refreshing || _deleting || _moving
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
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _CategoryCard(
                  title: '100% совпадения',
                  subtitle: report == null
                      ? (_scanning ? 'идёт проверка…' : 'не проверялись')
                      : exact.isEmpty
                          ? 'не найдены'
                          : '${exact.length} групп · '
                              '${report.exactFileCount} файлов',
                  trailing: report == null
                      ? 'SHA-256'
                      : formatBytes(report.exactWastedBytes),
                  icon: Icons.verified_rounded,
                  accent: AppTheme.accentCyan,
                  selected: _mode == _DuplicateMode.exact,
                  onTap: () => _selectMode(_DuplicateMode.exact),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _CategoryCard(
                  title: 'Требуют проверки',
                  subtitle: report == null
                      ? (_scanning ? 'идёт проверка…' : 'не проверялись')
                      : review.isEmpty
                          ? 'не найдены'
                          : '${review.length} групп · '
                              '${report.reviewFileCount} файлов',
                  trailing: 'метаданные',
                  icon: Icons.help_outline_rounded,
                  accent: AppTheme.accentAmber,
                  selected: _mode == _DuplicateMode.review,
                  onTap: () => _selectMode(_DuplicateMode.review),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _CategoryCard(
            title: 'Похоже по звуку',
            subtitle: _acousticCardSubtitle,
            trailing: _acousticReport == null
                ? 'ручной скан'
                : 'совпадение от ${_acousticReport!.thresholdLabel}',
            icon: Icons.graphic_eq_rounded,
            accent: AppTheme.accent,
            selected: _mode == _DuplicateMode.acoustic,
            onTap: () => _selectMode(_DuplicateMode.acoustic),
            dense: true,
          ),
        ],
      ),
    );
  }

  Widget _headerIconButton({
    required String tooltip,
    required VoidCallback? onPressed,
    required Widget icon,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: icon,
      iconSize: 20,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
    );
  }

  Future<void> _showDuplicateHelp(
    BuildContext context,
    PlayerProvider player,
    DuplicateReport? report,
  ) {
    var tolerance = player.duplicateToleranceMs;
    final stats = report != null
        ? (report.totalCandidates == 0
            ? 'Файлов одинакового размера нет — побайтовых копий быть не может.'
            : 'Проверено ${report.checkedFiles} из ${report.totalCandidates} '
                'файлов · полностью прочитано ${report.hashedFiles}'
                '${report.prefilteredFiles > 0 ? ' · отсеяно быстрой проверкой ${report.prefilteredFiles}' : ''}'
                '${report.cacheHits > 0 ? ' · из кэша ${report.cacheHits}' : ''}'
                '${report.failedHashes > 0 ? ' · ошибок ${report.failedHashes}' : ''}')
        : _scanning
            ? 'Проверка уже идёт: ${_progress?.checked ?? 0} из '
                '${_progress?.total ?? 0} файлов.'
            : 'Проверка ещё не запускалась.';
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: AppTheme.cardBorder),
          ),
          title: Text(
            'Проверка дублей',
            style: TextStyle(color: AppTheme.textPrimary),
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _helpSection(
                    Icons.verified_rounded,
                    '100% совпадения',
                    'Сравниваются размер и SHA-256 всего файла. Совпадение '
                        'означает побайтовую копию.',
                  ),
                  _helpSection(
                    Icons.help_outline_rounded,
                    'Требуют проверки',
                    'Похожие метаданные и длительность, но содержимое '
                        'различается. Это не копии: решение принимает '
                        'пользователь.',
                  ),
                  _helpSection(
                    Icons.graphic_eq_rounded,
                    'Похоже по звуку',
                    'Отдельный ручной скан: до 90 секунд с трека, ищет одну '
                        'запись в разных форматах. 1000 треков — обычно '
                        '10–30 минут. Файлы не удаляются автоматически.',
                  ),
                  _helpSection(
                    Icons.bolt_rounded,
                    'Быстрая проверка',
                    'Сначала читаются начало, середина и конец файла. Полный '
                        'SHA-256 считается только для одинаковых по размеру '
                        'кандидатов, поэтому вся библиотека не читается.',
                  ),
                  _helpSection(
                    Icons.info_outline_rounded,
                    'Последняя проверка',
                    stats,
                  ),
                  Text(
                    'Допуск длительности',
                    style: TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Разница длительности, при которой треки ещё считаются '
                    'кандидатами. Строгий допуск уменьшает число групп.',
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final value in const <int>[0, 500, 1000, 2000, 5000])
                        ChoiceChip(
                          label: Text(_toleranceLabel(value)),
                          selected: tolerance == value,
                          onSelected: (_) async {
                            if (tolerance == value) return;
                            setDialogState(() => tolerance = value);
                            await player.setDuplicateToleranceMs(value);
                            if (!mounted) return;
                            setState(() {
                              _report = null;
                              _reportEpoch = null;
                              _scheduledEpoch = null;
                            });
                            _rescanLibrary(player);
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(
                'Понятно',
                style: TextStyle(color: AppTheme.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAcousticEngineHelp(BuildContext hostContext) async {
    final diagnostics = _acousticDiagnostics;
    final retry = await showDialog<bool>(
      context: hostContext,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: AppTheme.cardBorder),
        ),
        title: Text(
          'Акустический движок',
          style: TextStyle(color: AppTheme.textPrimary),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _helpSection(
                  Icons.graphic_eq_rounded,
                  'Как это работает',
                  'Скан сравнивает отпечатки самого звука, а не теги и не '
                      'SHA-256. На каждом треке читается до 90 секунд, файлы '
                      'не удаляются и не перемещаются.',
                ),
                _helpSection(
                  Icons.memory_rounded,
                  'Native-библиотека',
                  'Движок поставляется как libneonwave_fp.so для arm64-v8a, '
                      'armeabi-v7a и x86_64. Если файла нет в установленном '
                      'APK или он не загружается, акустический скан '
                      'недоступен.',
                ),
                Divider(color: AppTheme.cardBorder),
                _diagnosticRow(
                  'Доступен',
                  diagnostics == null
                      ? 'проверяется…'
                      : diagnostics.available
                          ? 'да'
                          : 'нет',
                ),
                _diagnosticRow('Версия', diagnostics?.version ?? '—'),
                _diagnosticRow('Ошибка', diagnostics?.error ?? '—'),
                _diagnosticRow('ABI', diagnostics?.abis ?? '—'),
                _diagnosticRow(
                  'Папка',
                  diagnostics?.nativeLibraryDir ?? '—',
                ),
                _diagnosticRow(
                  'Файл .so',
                  diagnostics == null
                      ? '—'
                      : diagnostics.libraryPresent == true
                          ? 'найден'
                          : 'не найден',
                ),
                if (diagnostics?.extractNativeLibs != null)
                  _diagnosticRow(
                    'extractNativeLibs',
                    diagnostics!.extractNativeLibs! ? 'да' : 'нет',
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Проверить снова'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              'Закрыть',
              style: TextStyle(color: AppTheme.textSecondary),
            ),
          ),
        ],
      ),
    );
    if (retry != true || !mounted) return;
    await _checkAcousticAvailability(retry: true);
    if (!mounted) return;
    final available = _acousticAvailable == true;
    showNeonSnack(
      context,
      available
          ? 'Акустический движок загружен'
          : 'Акустический движок всё ещё недоступен',
      icon: available ? Icons.check_circle_rounded : Icons.memory_rounded,
      accent: available ? AppTheme.accent : AppTheme.accentAmber,
    );
  }

  Widget _diagnosticRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11.5),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 11.5,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _helpSection(IconData icon, String title, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: AppTheme.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: TextStyle(
                    color: AppTheme.textSecondary,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Экран прогресса скана должен прокручиваться: на небольших экранах
  /// кнопка «Отмена» иначе уходит под мини-плеер и системную навигацию.
  Widget _buildScrollableProgress(Widget child) {
    return Expanded(
      child: LayoutBuilder(
        builder: (context, constraints) {
          const topPadding = 28.0;
          final bottomPadding = 28.0 + widget.bottomInset;
          final available = constraints.maxHeight - topPadding - bottomPadding;
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              28,
              topPadding,
              28,
              bottomPadding,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: available < 0 ? 0 : available,
              ),
              child: Center(child: child),
            ),
          );
        },
      ),
    );
  }

  Widget _buildScanProgress() {
    final progress = _progress;
    final fraction = progress?.fraction;
    final total = progress?.total ?? 0;
    final quick = progress?.isQuickPhase ?? false;
    final eta = _scanEta;
    final etaText = eta == null || eta.inSeconds < 5
        ? null
        : eta.inMinutes < 1
            ? 'меньше минуты'
            : '~${eta.inMinutes} мин';
    final details = <String>[
      if ((progress?.fromCache ?? 0) > 0) 'из кэша ${progress!.fromCache}',
      if (etaText != null) 'осталось $etaText',
    ];
    return _buildScrollableProgress(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.fingerprint_rounded, size: 46, color: AppTheme.accentCyan),
          const SizedBox(height: 16),
          Text(
            total == 0
                ? 'Ищем файлы одинакового размера…'
                : quick
                    ? 'Быстрая проверка: ${progress?.checked ?? 0} из $total'
                    : 'Проверяем SHA-256: ${progress?.checked ?? 0} из $total',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            quick
                ? 'Читаем начало, середину и конец файлов. Полный SHA-256 '
                    'понадобится только для совпавших кандидатов.'
                : 'Быстрая проверка уже отсеяла заведомо разные файлы. '
                    'Полностью читаем только оставшихся кандидатов.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              height: 1.35,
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
          if (details.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              details.join(' · '),
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
          ],
          const SizedBox(height: 8),
          TextButton(
            onPressed: _cancelScan,
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
  }

  Future<void> _startAcousticScan(PlayerProvider player) async {
    if (_acousticScanning || _scanning) return;
    final tracks = _scanTracks(player.allTracks);
    if (tracks.isEmpty) return;

    var available = _acousticAvailable;
    if (available == null) {
      final diagnostics = await _acousticService.diagnostics();
      if (!mounted) return;
      setState(() {
        _acousticDiagnostics = diagnostics;
        _acousticAvailable = diagnostics.available;
      });
      available = diagnostics.available;
    }
    if (!mounted) return;
    if (available != true) {
      showNeonSnack(
        context,
        'Акустический движок недоступен на этом устройстве',
        icon: Icons.memory_rounded,
        accent: AppTheme.accentAmber,
      );
      return;
    }

    final generation = ++_acousticGeneration;
    final previousReport = _acousticReport;
    final epoch = _librarySignature(tracks);
    setState(() {
      _acousticScanning = true;
      _acousticCancelling = false;
      _acousticCancelRequested = false;
      _acousticEpoch = epoch;
      _acousticProgress = AcousticScanProgress(
        checked: 0,
        total: tracks.length,
      );
      _acousticStartedAt = DateTime.now();
      _acousticBackground = false;
      _lastAcousticNotificationAt = DateTime.fromMillisecondsSinceEpoch(0);
      _acousticRateAt = null;
      _acousticRateChecked = 0;
      _acousticEta = null;
    });

    final background = await _acousticService.startForegroundScan(
      tracks.length,
      title: 'Акустический скан',
    );
    if (!mounted || generation != _acousticGeneration) {
      unawaited(_acousticService.stopForegroundScan());
      return;
    }
    setState(() => _acousticBackground = background);

    try {
      final cache = _acousticCache ??= await AcousticFingerprintCache.open();
      if (!mounted || generation != _acousticGeneration) return;
      final report = await scanAcousticDuplicates(
        tracks: tracks,
        fingerprinter: (
          track, {
          maxSeconds = AcousticFingerprintService.defaultMaxSeconds,
        }) =>
            _acousticService.fingerprint(track, maxSeconds: maxSeconds),
        grouper: (fingerprints, durationsMs) => _acousticService.group(
          fingerprints: fingerprints,
          durationsMs: durationsMs,
        ),
        similarity: _acousticService.similarity,
        cache: cache,
        onProgress: (progress) {
          if (!mounted || generation != _acousticGeneration) return;
          setState(() {
            _acousticProgress = progress;
            _updateAcousticEta(progress);
          });
          _pushAcousticNotification(progress);
        },
        isCancelled: () =>
            !mounted ||
            generation != _acousticGeneration ||
            _acousticCancelRequested,
      );
      if (!mounted || generation != _acousticGeneration) return;
      setState(() {
        _acousticScanning = false;
        _acousticCancelling = false;
        _acousticProgress = null;
        _acousticStartedAt = null;
        _acousticReport = report ?? previousReport;
      });
    } catch (_) {
      if (!mounted || generation != _acousticGeneration) return;
      setState(() {
        _acousticScanning = false;
        _acousticCancelling = false;
        _acousticProgress = null;
        _acousticStartedAt = null;
      });
      showNeonSnack(
        context,
        'Не удалось выполнить акустический скан',
        icon: Icons.error_outline_rounded,
        accent: AppTheme.accentPink,
      );
    } finally {
      // Если скан уже заменён новым (или отменён вручную), уведомление
      // принадлежит новому скану — не останавливаем его.
      if (generation == _acousticGeneration) {
        await _acousticService.stopForegroundScan();
        if (mounted) {
          setState(() => _acousticBackground = false);
        } else {
          _acousticBackground = false;
        }
      }
    }
  }

  void _updateAcousticEta(AcousticScanProgress progress) {
    final now = DateTime.now();
    if (_acousticRateAt == null || progress.checked < _acousticRateChecked) {
      _acousticRateAt = now;
      _acousticRateChecked = progress.checked;
      _acousticEta = null;
      return;
    }
    if (progress.checked == _acousticRateChecked) return;
    final elapsed = now.difference(_acousticRateAt!);
    if (elapsed < const Duration(seconds: 3)) return;
    final processed = progress.checked - _acousticRateChecked;
    if (processed <= 0) return;
    final remaining = progress.total - progress.checked;
    if (remaining <= 0) {
      _acousticEta = Duration.zero;
      return;
    }
    final perItem = elapsed.inMilliseconds / processed;
    _acousticEta = Duration(milliseconds: (perItem * remaining).round());
    _acousticRateAt = now;
    _acousticRateChecked = progress.checked;
  }

  void _updateScanEta(DuplicateScanProgress progress) {
    final now = DateTime.now();
    if (_scanRatePhase != progress.phase ||
        _scanRateAt == null ||
        progress.checked < _scanRateChecked) {
      _scanRatePhase = progress.phase;
      _scanRateAt = now;
      _scanRateChecked = progress.checked;
      _scanEta = null;
      return;
    }
    if (progress.checked == _scanRateChecked) return;
    final elapsed = now.difference(_scanRateAt!);
    if (elapsed < const Duration(seconds: 2)) return;
    final processed = progress.checked - _scanRateChecked;
    if (processed <= 0) return;
    final remaining = progress.total - progress.checked;
    if (remaining <= 0) {
      _scanEta = Duration.zero;
      return;
    }
    final perItem = elapsed.inMilliseconds / processed;
    _scanEta = Duration(milliseconds: (perItem * remaining).round());
    _scanRateAt = now;
    _scanRateChecked = progress.checked;
  }

  void _pushScanNotification(DuplicateScanProgress progress) {
    if (!_scanBackground) return;
    final now = DateTime.now();
    final done = progress.total > 0 && progress.checked >= progress.total;
    if (!done &&
        now.difference(_lastScanNotificationAt) < const Duration(seconds: 1)) {
      return;
    }
    _lastScanNotificationAt = now;
    unawaited(
      _acousticService.updateForegroundScan(
        checked: progress.checked,
        total: progress.total,
        title: progress.currentTitle,
      ),
    );
  }

  void _pushAcousticNotification(AcousticScanProgress progress) {
    if (!_acousticBackground) return;
    final now = DateTime.now();
    final done = progress.total > 0 && progress.checked >= progress.total;
    if (!done &&
        now.difference(_lastAcousticNotificationAt) <
            const Duration(seconds: 1)) {
      return;
    }
    _lastAcousticNotificationAt = now;
    unawaited(
      _acousticService.updateForegroundScan(
        checked: progress.checked,
        total: progress.total,
        title: progress.currentTitle,
      ),
    );
  }

  void _cancelAcousticScan() {
    if (!_acousticScanning || _acousticCancelling) return;
    setState(() => _acousticCancelling = true);
    _acousticCancelRequested = true;
    unawaited(_acousticService.cancel());
  }

  String _formatElapsed(Duration elapsed) {
    final seconds = elapsed.inSeconds;
    if (seconds < 60) return '$seconds с';
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    return '$minutes мин ${rest.toString().padLeft(2, '0')} с';
  }

  Widget _acousticPoint(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: AppTheme.accent),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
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

  Widget _buildAcousticIntro(PlayerProvider player, List<AudioTrack> tracks) {
    final cacheCount = _acousticCache?.length ?? 0;
    final available = _acousticAvailable;
    final blockedBySha = _scanning;
    return Expanded(
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          18,
          16,
          28 + widget.bottomInset,
        ),
        children: [
          Icon(Icons.graphic_eq_rounded, size: 46, color: AppTheme.accent),
          const SizedBox(height: 12),
          Text(
            'Похоже по звуку',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 18,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Сравнивает само аудио, а не теги и не SHA-256. '
            'Находит одну и ту же запись в MP3, FLAC и других форматах, '
            'даже если теги или битрейт различаются.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppTheme.textSecondary,
              fontSize: 12,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 20),
          _acousticPoint(
            Icons.timer_outlined,
            'На каждом треке считается отпечаток до 90 секунд. '
            '1000 треков — обычно 10–30 минут, 6000 — примерно 1–3 часа; '
            'лучше запускать на зарядке.',
          ),
          _acousticPoint(
            Icons.notifications_active_outlined,
            'Скан идёт в foreground-режиме: можно свернуть приложение '
            'или погасить экран, в уведомлении будет прогресс. '
            'Не закрывайте приложение свайпом из недавних.',
          ),
          _acousticPoint(
            Icons.bolt_rounded,
            'Повторный скан проверяет только новые и изменённые файлы: '
            'готовые отпечатки берутся из кэша.',
          ),
          _acousticPoint(
            Icons.shield_outlined,
            'Файлы не удаляются и не перемещаются. Результат — только '
            'группы-кандидаты для ручной проверки.',
          ),
          _acousticPoint(
            Icons.hearing_disabled_rounded,
            'Каверы, ремиксы и live-версии могут не совпасть или совпасть '
            'с низкой уверенностью. Это нормально.',
          ),
          const SizedBox(height: 8),
          if (available == false)
            Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
              decoration: BoxDecoration(
                color: AppTheme.accentAmber.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: AppTheme.accentAmber.withValues(alpha: 0.45),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: AppTheme.accentAmber,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Акустический движок не загрузился. SHA-проверка и '
                          'плеер работают как обычно.',
                          style: TextStyle(
                            color: AppTheme.accentAmber,
                            fontSize: 12,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => _showAcousticEngineHelp(context),
                      child: const Text('Подробнее'),
                    ),
                  ),
                ],
              ),
            )
          else if (available == null)
            Row(
              children: [
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Text(
                  'Проверяем акустический движок…',
                  style: TextStyle(color: AppTheme.textMuted, fontSize: 12),
                ),
              ],
            )
          else
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed:
                    blockedBySha ? null : () => _startAcousticScan(player),
                icon: const Icon(Icons.play_arrow_rounded),
                label: Text(
                  cacheCount > 0
                      ? 'Проверить новые и изменённые'
                      : 'Проверить звук',
                ),
              ),
            ),
          if (blockedBySha) ...[
            const SizedBox(height: 8),
            Text(
              'Сначала завершится проверка SHA-256. После неё кнопка станет '
              'доступна.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
          ],
          if (cacheCount > 0) ...[
            const SizedBox(height: 10),
            Text(
              'В кэше уже $cacheCount отпечатков. '
              'Неизменённые файлы повторно не читаются.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            'Найдено файлов: ${tracks.length}. '
            'Скан запускается только вручную.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildAcousticProgress() {
    final progress = _acousticProgress;
    final total = progress?.total ?? 0;
    final checked = progress?.checked ?? 0;
    final elapsed = _acousticStartedAt == null
        ? null
        : DateTime.now().difference(_acousticStartedAt!);
    final eta = _acousticEta;
    final etaText = eta == null || eta.inSeconds < 5
        ? null
        : eta.inMinutes < 1
            ? 'меньше минуты'
            : '~${eta.inMinutes} мин';
    final details = <String>[
      if ((progress?.fromCache ?? 0) > 0) 'из кэша ${progress!.fromCache}',
      if ((progress?.failed ?? 0) > 0) 'ошибок ${progress!.failed}',
      if (elapsed != null) 'прошло ${_formatElapsed(elapsed)}',
      if (etaText != null) 'осталось $etaText',
    ];
    return _buildScrollableProgress(
      Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.graphic_eq_rounded, size: 46, color: AppTheme.accent),
          const SizedBox(height: 16),
          Text(
            _acousticCancelling
                ? 'Останавливаем скан…'
                : total == 0
                    ? 'Готовим акустический скан…'
                    : 'Слушаем треки: $checked из $total',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _acousticBackground
                ? 'Скан идёт в фоне: можно свернуть приложение или '
                    'погасить экран. Не закрывайте его свайпом. Если '
                    'система агрессивно экономит батарею, разрешите '
                    'NeonWave работу без ограничений.'
                : 'Фоновый режим не включился: держите приложение '
                    'открытым, иначе Android может заморозить скан.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _acousticBackground
                  ? AppTheme.textSecondary
                  : AppTheme.accentAmber,
              fontSize: 12,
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
          if (progress?.currentTitle != null && total > 0) ...[
            const SizedBox(height: 12),
            Text(
              progress!.currentTitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
            ),
          ],
          if (details.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              details.join(' · '),
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTheme.textMuted, fontSize: 11),
            ),
          ],
          const SizedBox(height: 8),
          TextButton(
            onPressed: _acousticCancelling ? null : _cancelAcousticScan,
            child: Text(
              _acousticCancelling ? 'Останавливаем…' : 'Отмена',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAcousticGroups(
    PlayerProvider player,
    AcousticScanReport report,
  ) {
    if (!report.hasGroups) {
      return _emptyState(
        'Похожих по звуку не найдено',
        Icons.graphic_eq_rounded,
        subtitle: 'Проверено ${report.checkedFiles} треков. '
            'Это не гарантирует отсутствие каверов, ремиксов и live-версий.',
      );
    }
    return ListView.builder(
      padding: EdgeInsets.only(top: 6, bottom: _listBottomPadding),
      itemCount: report.groups.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return _buildAcousticSummary(player, report);
        return _buildAcousticCard(player, report.groups[index - 1]);
      },
    );
  }

  Widget _buildAcousticSummary(
    PlayerProvider player,
    AcousticScanReport report,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Проверено ${report.checkedFiles} · из кэша ${report.cacheHits}'
              '${report.failedFiles > 0 ? ' · ошибок ${report.failedFiles}' : ''}\n'
              'Порог совпадения: ${report.thresholdLabel} · '
              '${report.maxSeconds} с на трек',
              style: TextStyle(
                color: AppTheme.textMuted,
                fontSize: 11,
                height: 1.4,
              ),
            ),
          ),
          TextButton(
            onPressed: _scanning ? null : () => _startAcousticScan(player),
            child: const Text('Ещё раз'),
          ),
        ],
      ),
    );
  }

  Widget _buildAcousticCard(
    PlayerProvider player,
    AcousticDuplicateGroup group,
  ) {
    final confidence = (group.confidence * 100).round();
    final color = confidence >= 90
        ? AppTheme.accentCyan
        : confidence >= 82
            ? AppTheme.accentAmber
            : AppTheme.accent;
    final tracks = group.tracks;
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
          child: Icon(Icons.graphic_eq_rounded, color: color),
        ),
        title: Text(
          group.representative.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontWeight: FontWeight.w700,
          ),
        ),
        subtitle: Text(
          '${group.representative.artist} · ${group.fileCount} файла\n'
          'Совпадение по звуку, а не по тегам',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: AppTheme.textSecondary),
        ),
        trailing: _Badge(text: '$confidence%', color: color),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Отпечатки совпали. Это не 100% копия: биты файлов могут '
                    'различаться. Решение принимает пользователь; автоматических '
                    'удалений нет.',
                    style: TextStyle(
                      color: AppTheme.textMuted,
                      fontSize: 11,
                      height: 1.4,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _busy || group.members.length < 2
                      ? null
                      : () => _selectAllExceptFirst(group.tracks),
                  child: const Text('Выбрать копии'),
                ),
              ],
            ),
          ),
          for (var index = 0; index < group.members.length; index++)
            _AcousticTrackRow(
              track: group.members[index].track,
              similarity: group.members[index].similarity,
              recommended: index == 0,
              selected: _selectedIds.contains(group.members[index].track.id),
              disabled: _busy,
              onSelected: (selected) => _toggleTrack(
                group.tracks,
                group.members[index].track,
                selected,
              ),
              onPlay: () => player.playFromPlaylist(tracks, index),
            ),
        ],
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
      padding: EdgeInsets.only(top: 6, bottom: _listBottomPadding),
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
    final selectedCount =
        group.tracks.where((track) => _selectedIds.contains(track.id)).length;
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

  Widget _buildSelectionBar(PlayerProvider player) {
    final selected = player.allTracks
        .where((track) => _selectedIds.contains(track.id))
        .toList(growable: false);
    if (selected.isEmpty) return const SizedBox.shrink();
    final bytes =
        selected.fold<int>(0, (sum, track) => sum + (track.size ?? 0));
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
              onPressed:
                  _busy ? null : () => _moveToQuarantine(player, selected),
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
    final selectedIds = selected.map((track) => track.id).toSet();
    final groups = <List<AudioTrack>>[
      if (report != null) ...<List<AudioTrack>>[
        for (final group in report.exactGroups) group.tracks,
        for (final group in report.reviewGroups) group.tracks,
      ],
      for (final group
          in _acousticReport?.groups ?? const <AcousticDuplicateGroup>[])
        group.tracks,
    ];
    for (final group in groups) {
      final groupIds = group.map((track) => track.id).toSet();
      if (groupIds.every(selectedIds.contains)) return false;
    }
    return true;
  }

  bool _wouldRemoveAllInAnyGroup(int trackId) {
    final report = _report;
    final groups = <List<AudioTrack>>[
      if (report != null) ...<List<AudioTrack>>[
        for (final group in report.exactGroups) group.tracks,
        for (final group in report.reviewGroups) group.tracks,
      ],
      for (final group
          in _acousticReport?.groups ?? const <AcousticDuplicateGroup>[])
        group.tracks,
    ];
    for (final group in groups) {
      if (!group.any((track) => track.id == trackId)) continue;
      final selected =
          group.where((track) => _selectedIds.contains(track.id)).length;
      if (selected >= group.length - 1) return true;
    }
    return false;
  }

  void _selectAllExceptFirst(List<AudioTrack> group) {
    if (group.length < 2) return;
    final allSelected = group.every((track) => _selectedIds.contains(track.id));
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
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _selectedIds.clear();
      // Ручное обновление важнее текущего скана: старый скан всё равно
      // относится к прежней библиотеке, а новый запустится после запроса.
      _abortAcousticScan();
      _abortShaScan();
    });
    try {
      final result = await player
          .refreshLibrary(requestPermissionIfNeeded: true)
          .timeout(const Duration(seconds: 90));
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
          _autoScanPaused = false;
          _report = null;
          _reportEpoch = null;
          _scheduledEpoch = null;
          _acousticReport = null;
          _acousticEpoch = null;
          _acousticProgress = null;
        });
        _rescanLibrary(player);
        showNeonSnack(
          context,
          'Медиатека обновлена, проверка запущена',
          icon: Icons.sync_rounded,
          accent: AppTheme.accentCyan,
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
    final acousticSelected = _mode == _DuplicateMode.acoustic;
    final warning = acousticSelected
        ? '\n\nВыбраны файлы из «Похоже по звуку»: они могут быть разными '
            'записями с похожим звучанием, а не копиями.'
        : reviewSelected
            ? '\n\nСодержимое выбранных файлов отличается от остальных — это '
                'не точные копии.'
            : '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          acousticSelected
              ? 'Удалить похожие по звуку?'
              : reviewSelected
                  ? 'Удалить без проверки?'
                  : 'Удалить копии?',
        ),
        content: Text(
          'Выбрано ${selected.length} файлов. Android покажет системный '
          'запрос на удаление. В каждой группе останется хотя бы один файл.'
          '$warning',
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
      if (!reviewSelected && !acousticSelected) {
        final groups = _report?.exactGroups ?? const <ExactDuplicateGroup>[];
        final ids = selected.map((track) => track.id).toSet();
        final verified = await verifyExactDuplicateSelection(
          groups: groups,
          selectedIds: ids,
          hasher: _hashService.hashTrack,
        );
        if (!mounted) return;
        if (!verified) {
          final cache = _cache;
          for (final group in groups) {
            if (group.tracks.any((track) => ids.contains(track.id))) {
              for (final track in group.tracks) {
                cache?.remove(track);
              }
            }
          }
          setState(() {
            _deleting = false;
            _report = null;
            _reportEpoch = null;
            _scheduledEpoch = null;
            _selectedIds.clear();
          });
          showNeonSnack(
            context,
            'Копии изменились или недоступны. Медиатека проверяется заново.',
            icon: Icons.info_outline_rounded,
            accent: AppTheme.accentAmber,
          );
          return;
        }
      }
      final deletedIds = await player.deleteTracksDetailed(selected);
      if (!mounted) return;
      setState(() {
        _selectedIds.clear();
        _deleting = false;
        // Содержимое оставшихся файлов не менялось: фильтруем готовый отчёт
        // вместо повторного чтения всей библиотеки.
        _applyRemovedTracks(player, deletedIds);
      });
      final deleted = deletedIds.length;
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
    final acousticSelected = _mode == _DuplicateMode.acoustic;
    final warning = acousticSelected
        ? '\n\nВыбраны файлы из «Похоже по звуку»: они могут быть разными '
            'записями, а не копиями. Проверьте их перед удалением оригинала.'
        : reviewSelected
            ? '\n\nВыбраны файлы из «Требуют проверки»: их содержимое не '
                'совпадает побайтово.'
            : '';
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
          '$warning',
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
      // summary не содержит ID, поэтому вычисляем удалённые файлы по
      // оставшейся библиотеке: отменённое подтверждение не стирает отчёт.
      final remainingIds = <int>{
        for (final track in player.allTracks) track.id,
      };
      final removedIds = selected
          .where((track) => !remainingIds.contains(track.id))
          .map((track) => track.id)
          .toSet();
      setState(() {
        _selectedIds.clear();
        _moving = false;
        _applyRemovedTracks(player, removedIds);
      });
      await _showQuarantineReport(summary);
      if (!mounted) return;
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
    this.dense = false,
  });

  final String title;
  final String subtitle;
  final String trailing;
  final IconData icon;
  final Color accent;
  final bool selected;
  final VoidCallback onTap;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: 10,
          vertical: dense ? 8 : 9,
        ),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.12) : AppTheme.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color:
                selected ? accent.withValues(alpha: 0.7) : AppTheme.cardBorder,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: dense
            ? Row(
                children: [
                  Icon(icon, color: accent, size: 16),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 10.5,
                            height: 1.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    trailing,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: accent,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, color: accent, size: 15),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppTheme.textPrimary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppTheme.textSecondary,
                      fontSize: 10.5,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    trailing,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: accent,
                      fontSize: 10.5,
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

class _AcousticTrackRow extends StatelessWidget {
  const _AcousticTrackRow({
    required this.track,
    required this.similarity,
    required this.recommended,
    required this.selected,
    required this.disabled,
    required this.onSelected,
    required this.onPlay,
  });

  final AudioTrack track;
  final double similarity;
  final bool recommended;
  final bool selected;
  final bool disabled;
  final ValueChanged<bool> onSelected;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    final path = track.data?.trim();
    final percent = (similarity * 100).round();
    final details = <String>[
      if (recommended) 'образец',
      track.formattedDuration,
      if (track.formattedSize.isNotEmpty) track.formattedSize,
    ].join(' · ');
    return CheckboxListTile(
      value: selected,
      onChanged: disabled ? null : (value) => onSelected(value ?? false),
      activeColor: AppTheme.accent,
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
          if (recommended) ...[
            const SizedBox(width: 6),
            _Badge(text: 'образец', color: AppTheme.accentGreen),
          ],
        ],
      ),
      subtitle: Text(
        [details, if (path != null && path.isNotEmpty) path].join('\n'),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: AppTheme.textSecondary, fontSize: 11),
      ),
      secondary: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Играть',
            onPressed: onPlay,
            icon: Icon(Icons.play_arrow_rounded, color: AppTheme.accent),
          ),
          _Badge(
            text: '$percent%',
            color: percent >= 90 ? AppTheme.accentCyan : AppTheme.accent,
          ),
        ],
      ),
    );
  }
}

String _fileName(String path) {
  final index = path.lastIndexOf('/');
  return index >= 0 && index + 1 < path.length
      ? path.substring(index + 1)
      : path;
}

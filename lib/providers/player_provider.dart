import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:on_audio_query_pluse/on_audio_query.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/debug_log.dart';
import '../core/prefs_store.dart';
import '../core/rescue_store.dart';
import '../models/audio_track.dart';
import '../models/auto_organizer.dart';
import '../models/favorite_identity.dart';
import '../models/custom_playlist.dart';
import '../models/genre_taxonomy.dart';
import '../models/ignore_rule.dart';
import '../models/media_operation.dart';
import '../models/quarantine_entry.dart';
import '../models/queue_snapshot.dart';
import '../models/recommendation_types.dart';
import '../services/audio_handler.dart';
import '../services/media_organizer_service.dart';
import '../services/organizer_ledger.dart';
import '../services/recommendation_engine.dart';
import '../services/m3u_matcher.dart';
import '../services/widget_service.dart';
import 'package:http/http.dart' as http;

export '../models/recommendation_types.dart';

/// Итог импорта JSON-бэкапа профиля.
class ProfileImportResult {
  const ProfileImportResult({
    this.favorites = 0,
    this.playlists = 0,
    this.history = 0,
    this.bookmarks = 0,
    this.ui,
  });

  final int favorites;
  final int playlists;
  final int history;
  final int bookmarks;

  /// Настройки интерфейса (стиль, палитра) — применяет UI-слой.
  final Map<String, dynamic>? ui;

  String describe() {
    final parts = <String>[
      if (favorites > 0) 'избранное +$favorites',
      if (playlists > 0) 'плейлисты +$playlists',
      if (history > 0) 'история +$history',
      if (bookmarks > 0) 'закладки +$bookmarks',
    ];
    return parts.isEmpty
        ? 'Настройки восстановлены, новых записей нет'
        : parts.join(' · ');
  }
}

/// Applies the learned per-track correction to the user's base volume.
/// X-Boost is intentionally excluded here because it is applied separately by
/// AndroidLoudnessEnhancer; combining both paths would double-apply gain.
double calculateEffectiveVolume(double userVolume, double trackFix) {
  final fix = trackFix.clamp(0.5, 1.6).toDouble();
  return (userVolume.clamp(0.0, 1.0) * fix).clamp(0.0, 1.0).toDouble();
}

List<AudioTrack> sortTracksPure(List<AudioTrack> tracks, SortOrder order) {
  final list = List<AudioTrack>.from(tracks);
  switch (order) {
    case SortOrder.title:
      list.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
      break;
    case SortOrder.artist:
      list.sort(
        (a, b) => a.artist.toLowerCase().compareTo(b.artist.toLowerCase()),
      );
      break;
    case SortOrder.dateAddedNew:
      list.sort((a, b) => (b.dateAdded ?? 0).compareTo(a.dateAdded ?? 0));
      break;
    case SortOrder.dateAddedOld:
      list.sort((a, b) => (a.dateAdded ?? 0).compareTo(b.dateAdded ?? 0));
      break;
    case SortOrder.duration:
      list.sort((a, b) => b.duration.compareTo(a.duration));
      break;
  }
  return list;
}

Set<String> _stringValues(Object? value) =>
    value is List ? value.whereType<String>().toSet() : <String>{};

/// Порядок воспроизведения для shuffle: перестановка `0..n-1` (Fisher–Yates),
/// причём текущий индекс ставится первым — включение shuffle во время игры не
/// должно принудительно переключать трек.
///
/// Вынесено в чистую функцию уровня файла: тестируется без платформы
/// (`test/shuffle_order_test.dart`), в отличие от логики внутри провайдера.
List<int> buildShuffleOrder(int n, int current, {math.Random? random}) {
  if (n <= 1) return const [];
  final order = List<int>.generate(n, (i) => i)
    ..shuffle(random ?? math.Random());
  if (current >= 0 && current < n) {
    final at = order.indexOf(current);
    if (at > 0) {
      final tmp = order[0];
      order[0] = order[at];
      order[at] = tmp;
    }
  }
  return order;
}

/// Calculates how many native-window items can be removed from the
/// beginning/end while preserving the current local item.
({int removeStart, int removeEnd}) calculateNativeWindowTrim({
  required int currentLocalIndex,
  required int nativeLength,
  required int maxLength,
}) {
  if (maxLength < 1 ||
      nativeLength <= maxLength ||
      currentLocalIndex < 0 ||
      currentLocalIndex >= nativeLength) {
    return (removeStart: 0, removeEnd: 0);
  }

  var remaining = nativeLength - maxLength;
  final before = currentLocalIndex;
  final after = nativeLength - currentLocalIndex - 1;
  var removeStart = 0;
  var removeEnd = 0;

  // Remove from the side farther from the current item first. If that side
  // does not contain enough entries, consume the remainder from the other.
  if (before >= after) {
    removeStart = math.min(remaining, before);
    remaining -= removeStart;
    removeEnd = math.min(remaining, after);
  } else {
    removeEnd = math.min(remaining, after);
    remaining -= removeEnd;
    removeStart = math.min(remaining, before);
  }

  return (removeStart: removeStart, removeEnd: removeEnd);
}

enum PlayerRepeatMode { off, all, one }

enum SortOrder { title, artist, dateAddedNew, dateAddedOld, duration }

class PlayerProvider extends ChangeNotifier {
  late final AudioPlayer _audioPlayer;
  late final AndroidEqualizer _equalizer;
  late final AndroidLoudnessEnhancer _loudness;
  final OnAudioQuery _audioQuery;
  SharedPreferences? _prefs;

  List<AudioTrack> _allTracks = [];

  /// Последний скан MediaStore без учёта игнор-листа. Нужен, чтобы правила
  /// можно было включать/выключать без повторного запроса к платформе.
  List<AudioTrack> _libraryRawTracks = const <AudioTrack>[];

  /// Треки, скрытые активными правилами (только для предпросмотра/настроек).
  List<AudioTrack> _ignoredTracks = const <AudioTrack>[];

  List<IgnoreRule> _ignoreRules = const <IgnoreRule>[];
  bool _ignoreRulesTouched = false;

  /// Set, а не List: isFavorite() вызывается для каждого трека в каждом
  /// списке (_refreshTrackFavoriteFlags/visibleTracks), линейный поиск давал
  /// O(треки × избранное) на каждый тап «сердечка».
  final Set<int> _favoriteIds = <int>{};
  final Set<String> _favoriteKeys = <String>{};
  bool _favoriteKeysAuthoritative = false;
  bool _favoriteLibraryReconciled = false;
  bool _favoritesLoaded = false;
  bool _favoritesDirty = false;
  final List<({int id, String? key, bool favorite})> _pendingFavoriteOps = [];
  List<CustomPlaylist> _playlists = [];
  bool _playlistsDirty = false;
  bool _playlistsLoaded = false;
  List<Map<String, int>> _historyRaw = [];
  bool _historyDirty = false;
  bool _historyCleared = false;
  bool _historyLoaded = false;
  bool _stateLoaded = false;
  List<Map<String, int>> _notNowRaw = [];
  Set<ListeningContext> _activeContexts = {ListeningContext.balanced};
  final Map<ListeningContext, double> _categoryWeights = {
    ListeningContext.balanced: 1.0,
    ListeningContext.energy: 1.6,
    ListeningContext.calm: 1.25,
    ListeningContext.focus: 1.25,
    ListeningContext.party: 1.6,
  };
  Map<int, Set<ListeningContext>> _manualCategories = {};
  final Map<int, String> _genreCache = {};
  final Set<int> _genreFetching = {};
  bool _genreBatchRunning = false;
  DateTime? _genreBatchLastRun;
  final Map<int, String> _manualGenre = {};
  final Map<int, Set<ListeningContext>> _categoryCache = {};
  final Map<ListeningContext, List<AudioTrack>> _categoryTracksCache = {};
  final Map<int, String> _primaryGenreCache = {};
  int _genreCachedCount = -1;
  List<String>? _foldersCache;
  Map<String, List<AudioTrack>>? _folderTracksCache;
  Map<int, int> _skipCount = {};
  bool _deepCuts = false;
  DiscoveryLevel _discoveryLevel = DiscoveryLevel.balanced;
  List<QueueSnapshot> _queueSnapshots = [];
  Map<int, List<int>> _bookmarks = {};

  double _defaultSpeed = 1.0;
  bool _hideUnknownArtist = false;
  String? _organizerDestinationUri;
  String? _organizerDestinationName;
  bool _organizerMoveMode = false;
  String? _quarantineDestinationUri;
  String? _quarantineDestinationName;
  AutoOrganizerSettings _autoOrganizer = const AutoOrganizerSettings();
  OrganizerLedger _organizerLedger = OrganizerLedger();
  List<PendingMoveEntry> _pendingMoves = <PendingMoveEntry>[];
  List<QuarantineEntry> _quarantineEntries = <QuarantineEntry>[];
  List<MediaOperation> _mediaOperations = <MediaOperation>[];
  int _duplicateToleranceMs = 2000;
  String? _autoOrganizerNotice;
  int _autoOrganizerNoticeId = 0;
  bool _autoOrganizerRunning = false;
  bool _manualOrganizerRunning = false;
  bool _autoMovePaused = false;
  int? _androidApiLevel;
  Timer? _autoOrganizerTimer;

  List<AudioTrack> _playlist = [];
  List<AudioTrack> _originalPlaylist = const [];

  /// Трек, который пользователь попросил доиграть после добавления в
  /// игнор-лист. Его убираем из очереди только после завершения.
  int? _finishIgnoredTrackId;
  int _currentIndex = -1;
  int _lastEventIndex = -2;
  int _lastHistoryTrackId = -1;
  bool _notifCustomActions = true;
  bool _switchingSource = false;
  // P2 drag&drop: пока идёт нативный перенос источника, числовой индекс
  // just_audio ещё не пересчитан под новый порядок, поэтому геттеры
  // currentIndex/currentTrack должны доверять своему _currentIndex —
  // иначе UI на этот промежуток показывал бы соседний трек.
  bool _queueMoving = false;
  int _queueMoveSeq = 0;

  // ── Treadmill ──
  // В нативном плеере держим окно ±40 вокруг текущего трека, а не все
  // тысячи: маршалинг полного списка и ExoPlayer вешают UI-поток
  // (см. just_audio #294). Полный список живёт в _playlist для UI/логики.
  static const int _windowRadius = 40;
  static const int _nativeWindowMax = _windowRadius * 2 + 1;
  int _nativeOffset = 0; // provider-индекс трека, лежащего в native[0]
  int _nativeLength = 0;

  // R1 (гонка): генерационный счётчик пересборки окна. Быстрый next-next
  // запускает два параллельных setAudioSources; без счётчика устаревшее
  // завершение могло перезаписать _nativeOffset ПОСЛЕ более свежего, и
  // seek(index - offset) уводил на другой трек.
  int _sliceBuildSeq = 0;
  // Last-request-wins для playAt: устаревший вызов прерывается, если
  // за время его awaits появился более новый запрос.
  int _playReqSeq = 0;

  // B2 (нативный repeat-one): держим LoopMode.one у just_audio вместо ручного
  // seek-возврата. Раньше возврат в начало срабатывал уже ПОСЛЕ старта
  // следующего трека — был слышен его хвост (~200–800 мс). Флаг нужен, чтобы
  // оставить ручной путь фолбэком, если платформа режим не поддержала.
  bool _nativeLoopOne = false;

  // B1 (настоящий shuffle): порядок воспроизведения (перестановка Фишера–Йетса)
  // вместо выбора случайного индекса по модулю времени. Раунд проигрывается
  // целиком, затем новый — «не сыгранные» приоритезированы, повторов нет.
  List<int> _shuffleOrder = const [];
  int _shufflePos = -1;

  int toProviderIndex(int nativeIndex) => nativeIndex + _nativeOffset;

  /// Synchronizes the system media-session queue with the same bounded
  /// native window used by just_audio. The provider playlist remains the
  /// source of truth for the full queue; audio_service only receives the
  /// currently materialized native window to avoid marshaling thousands of
  /// MediaItem objects for large libraries.
  void _syncAudioHandlerQueue({int? currentProviderIndex}) {
    final handler = _audioHandler;
    if (handler == null) return;
    final current = currentProviderIndex ?? _currentIndex;
    if (_playlist.isEmpty || _nativeLength <= 0) {
      handler.setQueueWindow(const [], _nativeOffset);
      return;
    }
    final start = _nativeOffset.clamp(0, _playlist.length);
    final end = (start + _nativeLength).clamp(start, _playlist.length);
    if (start >= end) {
      handler.setQueueWindow(const [], start);
      return;
    }
    handler.setQueueWindow(
      _playlist.sublist(start, end),
      start,
      currentProviderIndex: current,
    );
  }

  /// Строит нативное окно вокруг provider-индекса. Без гарда —
  /// вызывать только под гардом _switchingSource.
  Future<bool> _buildNativeSlice(
    int centerProvider, {
    bool force = false,
  }) async {
    final len = _playlist.length;
    if (len == 0) {
      _nativeOffset = 0;
      _nativeLength = 0;
      return false;
    }
    final center = centerProvider.clamp(0, len - 1);
    const span = _windowRadius * 2 + 1;
    var start = center - _windowRadius;
    if (start < 0) start = 0;
    var end = start + span;
    if (end > len) {
      end = len;
      start = math.max(0, end - span);
    }
    if (!force && start == _nativeOffset && (end - start) == _nativeLength) {
      return false; // покрытие то же — пересборка не нужна, без гэпа
    }
    final seq = ++_sliceBuildSeq;
    final slice = _playlist.sublist(start, end);
    // Окно маленькое — грузим целиком и упорядоченно (никаких гонок seek/play).
    await _audioPlayer.setAudioSources(
      slice.map((t) => AudioSource.uri(Uri.parse(t.uri))).toList(),
      preload: true,
    );
    if (seq != _sliceBuildSeq) return false; // устаревшее завершение
    _nativeOffset = start;
    _nativeLength = end - start;
    return true;
  }

  /// Keeps the native queue bounded after point mutations such as
  /// addManyToQueueNext(). This never changes the provider queue.
  Future<void> _trimNativeWindowToBound() async {
    final plan = calculateNativeWindowTrim(
      currentLocalIndex: _currentIndex - _nativeOffset,
      nativeLength: _nativeLength,
      maxLength: _nativeWindowMax,
    );
    if (plan.removeStart == 0 && plan.removeEnd == 0) return;

    if (plan.removeStart > 0) {
      await _audioPlayer.removeAudioSourceRange(
        0,
        plan.removeStart,
      );
      _nativeOffset += plan.removeStart;
      _nativeLength -= plan.removeStart;
    }

    if (plan.removeEnd > 0) {
      await _audioPlayer.removeAudioSourceRange(
        _nativeLength - plan.removeEnd,
        _nativeLength,
      );
      _nativeLength -= plan.removeEnd;
    }
  }

  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  PlayerRepeatMode _repeatMode = PlayerRepeatMode.off;
  bool _shuffleMode = false;
  double _speed = 1.0;
  bool _xBoost = false;
  Duration? _repeatA;
  Duration? _repeatB;

  Timer? _sleepTimer;
  int _sleepTimerMinutes = 0;

  /// F4-часть 2: остановка «через N треков» (считаются дослушанные до конца).
  int _sleepTracksRemaining = 0;
  // F4: «плавное затухание» и «дослушать текущий трек» — выбираются в диалоге
  // таймера сна. Громкость держим здесь, чтобы fade-out восстанавливал её
  // после остановки (и это же поле использует регулятор громкости — F3).
  bool _sleepFadeOut = true;
  bool _sleepUntilTrackEnd = false;
  bool _sleepWaitingTrackEnd = false;
  int _sleepFadeSeq = 0;
  double? _lastSleepTrackFadeVolume;
  double _volume = 1.0;

  // E3-часть 2: адаптивный автобаланс громкости. Идея: настоящего ReplayGain
  // в метаданных локальных файлов нет (MediaStore/SongModel громкости
  // не отдают, DSP-замер пиков недоступен из just_audio 0.10), поэтому
  // учимся на поведении: если пользователь прибавляет громкость на треке —
  // трек тише среднего (поднимаем его поправку), убавляет — громче среднего
  // (опускаем). Поправка хранится на трек (cap 400, как букмарки), выводится
  // в диапазон [0.5 … 1.6], скорость обучения 0.5× от отклонения.
  bool _autoBalance = false;
  final Map<int, double> _trackFix = {};
  double _baseVolumeMark = -1; // эталон: громкость в начале текущего трека

  String _equalizerPreset = 'Flat (Стандарт)';
  bool _equalizerEnabled = true;
  List<double> _customEqGains = List<double>.filled(10, 0.0);
  bool _offlineMetadataOnly = false;
  final Set<int> _genreNegativeCache = <int>{};
  DateTime? _lastMusicBrainzCallAt;

  static const String customEqPresetName = 'Свой (Custom)';
  static const List<String> eqBandLabels = <String>[
    '31',
    '62',
    '125',
    '250',
    '500',
    '1k',
    '2k',
    '4k',
    '8k',
    '16k',
  ];

  bool _resumePlayback = false;
  DateTime _lastPersist = DateTime.fromMillisecondsSinceEpoch(0);

  int _notifyCount = 0;
  DateTime _notifyWindowStart = DateTime.now();
  int notifyPerSecond = 0;

  /// Версия «данных» (история, плейлисты, избранное, библиотека, жанры).
  /// Тяжёлые вкладки (DNA/Категории) подписываются на неё через
  /// context.select, чтобы перестраиваться только при реальном изменении
  /// данных, а не от каждого глобального notify (позиция/проигрывание).
  int _dataEpoch = 0;
  int get dataEpoch => _dataEpoch;

  /// Атрибуция источников нотификаций (диагностика шторма).
  final Map<String, int> _notifySources = {};

  /// Временные диагностические kill-switch (не продуктовое поведение).
  bool debugNoNotify = false;
  bool debugNoVisualizers = false;
  bool debugNoImageFilters = false;
  bool debugNoAudioEffects = false;

  void setDebugNoNotify(bool v) {
    debugNoNotify = v;
    _notify('setDebugNoNotify');
  }

  void setDebugNoVisualizers(bool v) {
    debugNoVisualizers = v;
    _notify('setDebugNoVisualizers');
  }

  void setDebugNoImageFilters(bool v) {
    debugNoImageFilters = v;
    _notify('setDebugNoImageFilters');
  }

  void setDebugNoAudioEffects(bool v) {
    debugNoAudioEffects = v;
    _notify('setDebugNoAudioEffects');
  }

  /// Визуализаторы должны крутиться только при игре и без kill-switch.
  bool get playingVisuals => _isPlaying && !debugNoVisualizers;

  /// Топ источников нотификаций для экрана диагностики.
  String get notifySourcesReport {
    if (_notifySources.isEmpty) return '—';
    final sorted = _notifySources.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return sorted.take(10).map((e) => '${e.key}: ${e.value}').join('\n');
  }

  /// Единая точка нотификаций с атрибуцией источника.
  /// Коалесценция: несколько _notify в одном кадре (например, связка
  /// playAt + indexEvent + togglePlay) схлопываются в ОДНО notifyListeners.
  /// Это убирает «шторм» пересборок всего дерева при бурст-событиях.
  bool _notifyScheduled = false;
  bool _disposed = false;
  void _notify([String source = 'other']) {
    _notifySources[source] = (_notifySources[source] ?? 0) + 1;
    if (debugNoNotify || _disposed) return;
    if (_notifyScheduled) return; // в этом кадре уже запланировано
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      if (_disposed) return;
      // ВАЖНО: именно notifyListeners() (оверрайд со счётчиком),
      // а не _notify — иначе бесконечная рекурсия.
      notifyListeners();
    });
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _notifyCount++;
    final now = DateTime.now();
    final elapsed = now.difference(_notifyWindowStart).inMilliseconds;
    if (elapsed >= 1000) {
      notifyPerSecond = (_notifyCount * 1000 / elapsed).round();
      _notifyCount = 0;
      _notifyWindowStart = now;
      // Для автозаписи сессии в мега-логер.
      DebugLog.externalNotifyRate = notifyPerSecond;
      DebugLog.externalNotifySources = Map.of(_notifySources);
    }
  }

  /// Тики позиции для прогресс-виджетов (ValueListenableBuilder).
  /// Обновляется на каждый тик плеера без notifyListeners.
  final ValueNotifier<Duration> positionTick = ValueNotifier(Duration.zero);
  PlayerAudioHandler? _audioHandler;
  String? _mediaServiceError;
  String? _lastPlaybackError;
  DateTime? _lastPlaybackErrorAt;
  int _playbackErrorCount = 0;
  Timer? _liveRetryTimer;
  int _liveRetryAttempts = 0;
  bool _liveRetryInProgress = false;
  bool _livePlaybackWanted = false;

  AudioPlayer get player => _audioPlayer;

  List<AudioTrack> get allTracks => _allTracks;
  List<AudioTrack> get playlist => _playlist;

  /// Правила игнор-листа в стабильном порядке.
  List<IgnoreRule> get ignoreRules => List<IgnoreRule>.unmodifiable(_ignoreRules);

  /// Треки, скрытые игнор-листом. В обычных списках и очередях они не видны;
  /// список нужен только экрану управления правилами и предпросмотру.
  List<AudioTrack> get ignoredTracks =>
      List<AudioTrack>.unmodifiable(_ignoredTracks);

  int get ignoredTrackCount => _ignoredTracks.length;

  bool isTrackIgnored(AudioTrack track) =>
      _ignoreRules.any((rule) => rule.matches(track));

  /// Сбрасывает настройки медиатеки, не трогая файлы, музыку и журнал
  /// карантина. Возвращает false, если идёт операция организации.
  Future<bool> resetMediaLibrarySettings() async {
    if (_autoOrganizerRunning || _manualOrganizerRunning) return false;
    _autoOrganizerTimer?.cancel();
    _autoMovePaused = false;

    _ignoreRulesTouched = true;
    _ignoreRules = const <IgnoreRule>[];
    _applyIgnoreFilters();
    await _saveIgnoreRules();

    _organizerDestinationUri = null;
    _organizerDestinationName = null;
    _organizerMoveMode = false;
    _quarantineDestinationUri = null;
    _quarantineDestinationName = null;
    _duplicateToleranceMs = 2000;
    _autoOrganizer = const AutoOrganizerSettings();
    _pendingMoves = <PendingMoveEntry>[];
    _organizerLedger = OrganizerLedger();

    await _savePendingMoves();
    await _organizerLedger.persist(_prefsStore);
    await Future.wait(<Future<bool>>[
      _prefsStore.remove('organizer_destination_uri'),
      _prefsStore.remove('organizer_destination_name'),
      _prefsStore.remove('organizer_move_mode'),
      _prefsStore.remove('quarantine_destination_uri'),
      _prefsStore.remove('quarantine_destination_name'),
      _prefsStore.remove('auto_organizer_v1'),
      _prefsStore.remove('duplicate_scan_tolerance_ms'),
    ]);
    _notify('mediaLibraryReset');
    return true;
  }

  /// Сколько треков скроет правило до его добавления.
  int countTracksMatchingRule({
    required String path,
    required IgnoreRuleType type,
  }) {
    final normalized = IgnoreRule.normalizePath(path);
    if (normalized.isEmpty) return 0;
    final probe = IgnoreRule(
      id: IgnoreRule.makeId(type, normalized),
      type: type,
      path: normalized,
      label: '',
    );
    final source = _libraryRawTracks.isNotEmpty
        ? _libraryRawTracks
        : <AudioTrack>[..._allTracks, ..._ignoredTracks];
    return source.where(probe.matches).length;
  }

  Future<IgnoreRule?> addIgnoreRule({
    required String path,
    required IgnoreRuleType type,
    String? label,
    String? note,
    String? fallbackKey,
    bool keepCurrentPlaying = false,
  }) async {
    final normalized = IgnoreRule.normalizePath(path);
    if (normalized.isEmpty) return null;
    final id = IgnoreRule.makeId(type, normalized);
    for (final rule in _ignoreRules) {
      if (rule.id != id) continue;
      if (!rule.enabled) {
        await setIgnoreRuleEnabled(
          id,
          true,
          keepCurrentPlaying: keepCurrentPlaying,
        );
      }
      return rule;
    }

    final rule = IgnoreRule(
      id: id,
      type: type,
      path: normalized,
      label: (label?.trim().isNotEmpty ?? false)
          ? label!.trim()
          : _ignoreBasename(normalized),
      createdAt: DateTime.now().millisecondsSinceEpoch,
      note: note,
      fallbackKey: fallbackKey,
    );
    _ignoreRulesTouched = true;
    _ignoreRules = List<IgnoreRule>.unmodifiable(
      <IgnoreRule>[..._ignoreRules, rule],
    );
    _applyIgnoreFilters();
    await _saveIgnoreRules();
    await _dropIgnoredFromQueue(keepCurrent: keepCurrentPlaying);
    return rule;
  }

  Future<IgnoreRule?> addIgnoreRuleForTrack(
    AudioTrack track, {
    bool keepCurrentPlaying = false,
  }) {
    final rawPath = track.data?.trim();
    final path = rawPath != null && rawPath.isNotEmpty ? rawPath : track.uri;
    return addIgnoreRule(
      path: path,
      type: IgnoreRuleType.file,
      label: track.title,
      note: track.artist,
      fallbackKey: IgnoreRule.fallbackKeyForTrack(track),
      keepCurrentPlaying: keepCurrentPlaying,
    );
  }

  Future<void> setIgnoreRuleEnabled(
    String id,
    bool enabled, {
    bool keepCurrentPlaying = false,
  }) async {
    var changed = false;
    _ignoreRules = List<IgnoreRule>.unmodifiable(
      _ignoreRules.map((rule) {
        if (rule.id != id || rule.enabled == enabled) return rule;
        changed = true;
        return IgnoreRule(
          id: rule.id,
          type: rule.type,
          path: rule.path,
          label: rule.label,
          enabled: enabled,
          createdAt: rule.createdAt,
          note: rule.note,
          fallbackKey: rule.fallbackKey,
        );
      }),
    );
    if (!changed) return;
    _ignoreRulesTouched = true;
    _applyIgnoreFilters();
    await _saveIgnoreRules();
    if (enabled) {
      await _dropIgnoredFromQueue(keepCurrent: keepCurrentPlaying);
    }
  }

  Future<void> removeIgnoreRule(String id) async {
    final next = _ignoreRules.where((rule) => rule.id != id).toList();
    if (next.length == _ignoreRules.length) return;
    _ignoreRulesTouched = true;
    _ignoreRules = List<IgnoreRule>.unmodifiable(next);
    _applyIgnoreFilters();
    await _saveIgnoreRules();
  }

  Future<void> _saveIgnoreRules() async {
    final encoded = jsonEncode(
      _ignoreRules.map((rule) => rule.toJson()).toList(growable: false),
    );
    try {
      await _prefsStore.setString('ignore_rules_v1', encoded);
    } catch (e, st) {
      DebugLog.log('ignore rules: запись prefs не удалась', e, st);
    }
    _rescue?.set('ignore_rules', encoded);
  }

  /// Пересобирает видимую библиотеку из последнего сырого скана.
  void _applyIgnoreFilters({bool notify = true}) {
    final source = _libraryRawTracks;
    if (source.isEmpty) {
      _ignoredTracks = const <AudioTrack>[];
      if (notify) _notify('ignoreRules');
      return;
    }
    final active = _ignoreRules.where((rule) => rule.enabled).toList();
    if (active.isEmpty) {
      _ignoredTracks = const <AudioTrack>[];
      _allTracks = sortTracks(source, _sortOrder);
    } else {
      final visible = <AudioTrack>[];
      final ignored = <AudioTrack>[];
      for (final track in source) {
        if (active.any((rule) => rule.matches(track))) {
          ignored.add(track);
        } else {
          visible.add(track);
        }
      }
      _ignoredTracks = ignored;
      _allTracks = sortTracks(visible, _sortOrder);
    }
    if (notify) {
      _dataEpoch++; // игнор меняет состав библиотеки и вкладки дублей
      _invalidateFolderCache();
      _invalidateCategoryCache();
      _invalidateDerivedCaches();
      _notifyMediaBrowseChanged();
      _notify('ignoreRules');
    }
  }

  /// Убирает скрытые треки из текущей и будущей очереди.
  ///
  /// [keepCurrent] оставляет играющий трек в очереди до конца, чтобы правило
  /// не обрывало музыку на середине. Остальные скрытые треки убираются сразу,
  /// а текущий — после автоперехода или завершения.
  Future<void> _dropIgnoredFromQueue({bool keepCurrent = false}) async {
    if (_playlist.isEmpty) return;
    final active = _ignoreRules.where((rule) => rule.enabled).toList();
    if (active.isEmpty) return;
    final hidden = <int>{
      for (final track in _playlist)
        if (active.any((rule) => rule.matches(track))) track.id,
    };
    if (hidden.isEmpty) return;
    final currentId = currentTrack?.id;
    final currentHidden = currentId != null && hidden.contains(currentId);
    final filtered =
        _playlist.where((track) => !hidden.contains(track.id)).toList();
    if (filtered.length == _playlist.length) return;

    // Если треку уже разрешили доиграть, новое правило не должно обрывать его
    // без явного выбора пользователя.
    final shouldKeepCurrent =
        keepCurrent || (currentId != null && _finishIgnoredTrackId == currentId);
    if (currentHidden && shouldKeepCurrent) {
      final kept = <AudioTrack>[];
      for (final track in _playlist) {
        if (!hidden.contains(track.id) || track.id == currentId) {
          kept.add(track);
        }
      }
      final index = kept.indexWhere((track) => track.id == currentId);
      if (index < 0) return;
      _finishIgnoredTrackId = currentId;
      if (kept.length == _playlist.length) return;
      _playlist = kept;
      if (_originalPlaylist.isNotEmpty) {
        _originalPlaylist = _originalPlaylist
            .where((track) => !hidden.contains(track.id) || track.id == currentId)
            .toList(growable: false);
      }
      _currentIndex = index;
      await _rebuildPlaylist();
      _notify('ignoreRulesQueue');
      return;
    }

    _finishIgnoredTrackId = null;
    if (currentHidden) {
      await _audioPlayer.stop();
      _isPlaying = false;
      _position = Duration.zero;
      _repeatA = null;
      _repeatB = null;
    }
    _playlist = filtered;
    if (_originalPlaylist.isNotEmpty) {
      _originalPlaylist = _originalPlaylist
          .where((track) => !hidden.contains(track.id))
          .toList(growable: false);
    }
    if (filtered.isEmpty) {
      _currentIndex = -1;
      _duration = Duration.zero;
    } else if (currentHidden) {
      _currentIndex = 0;
      _duration = Duration(milliseconds: filtered.first.duration);
    } else {
      final index = filtered.indexWhere((track) => track.id == currentId);
      _currentIndex = index >= 0 ? index : 0;
    }
    await _rebuildPlaylist();
    _notify('ignoreRulesQueue');
  }

  bool _trackStillIgnored(int id) {
    for (final track in _playlist) {
      if (track.id != id) continue;
      return _ignoreRules.any((rule) => rule.enabled && rule.matches(track));
    }
    return false;
  }

  /// Убирает из очереди трек, которому дали доиграть после игнорирования.
  /// Вызывается после автоперехода: текущим уже стал следующий трек.
  Future<void> _removeFinishedIgnoredTrack() async {
    final id = _finishIgnoredTrackId;
    if (id == null || currentTrack?.id == id) return;
    if (!_trackStillIgnored(id)) {
      _finishIgnoredTrackId = null;
      return;
    }
    _finishIgnoredTrackId = null;
    final currentId = currentTrack?.id;
    final next = _playlist
        .where((track) => track.id != id)
        .toList(growable: false);
    if (next.length == _playlist.length) return;
    final index = currentId == null
        ? -1
        : next.indexWhere((track) => track.id == currentId);
    _playlist = next;
    if (_originalPlaylist.isNotEmpty) {
      _originalPlaylist = _originalPlaylist
          .where((track) => track.id != id)
          .toList(growable: false);
    }
    _currentIndex = index >= 0 ? index : (next.isEmpty ? -1 : 0);
    if (_currentIndex >= 0 && _currentIndex < next.length) {
      _duration = Duration(milliseconds: next[_currentIndex].duration);
    } else {
      _duration = Duration.zero;
    }
    await _rebuildPlaylist();
    _notify('ignoreRulesQueue');
  }

  static String _ignoreBasename(String path) {
    final index = path.lastIndexOf('/');
    return index >= 0 && index + 1 < path.length
        ? path.substring(index + 1)
        : path;
  }

  /// ФИКС (Critical): just_audio отдаёт индекс ВНУТРИ загруженного окна
  /// (treadmill, ±_windowRadius), а не в полном _playlist. Раньше offset
  /// применялся только в _handleIndexEvent, поэтому при очереди длиннее окна
  /// (81 трек) UI/мини-плеер/уведомление/виджет показывали трек со смещением
  /// _nativeOffset. Теперь оба геттера переводят индекс так же.
  int get currentIndex {
    if (!_queueMoving) {
      final native = _audioPlayer.currentIndex;
      if (native != null) {
        final idx = native + _nativeOffset;
        if (idx >= 0 && idx < _playlist.length) return idx;
      }
    }
    return _currentIndex;
  }

  AudioTrack? get currentTrack {
    if (!_queueMoving) {
      final native = _audioPlayer.currentIndex;
      if (native != null) {
        final idx = native + _nativeOffset;
        if (idx >= 0 && idx < _playlist.length) return _playlist[idx];
      }
    }
    return (_currentIndex >= 0 && _currentIndex < _playlist.length)
        ? _playlist[_currentIndex]
        : null;
  }

  bool get isPlaying => _isPlaying;
  Duration get position => _position;
  Duration get duration => _duration;
  PlayerRepeatMode get repeatMode => _repeatMode;
  bool get shuffleMode => _shuffleMode;
  double get speed => _speed;
  int get sleepTimerMinutes => _sleepTimerMinutes;
  int get sleepTracksRemaining => _sleepTracksRemaining;
  bool get sleepWaitingTrackEnd => _sleepWaitingTrackEnd;
  bool get sleepTimerActive =>
      _sleepTimerMinutes > 0 ||
      _sleepTracksRemaining > 0 ||
      _sleepWaitingTrackEnd;
  bool get xBoost => _xBoost;
  Duration? get repeatA => _repeatA;
  Duration? get repeatB => _repeatB;
  bool get repeatABActive => _repeatA != null && _repeatB != null;
  String get equalizerPreset => _equalizerPreset;
  bool get equalizerEnabled => _equalizerEnabled;
  List<double> get customEqualizerGains =>
      List<double>.unmodifiable(_customEqGains);
  List<double> get activeEqualizerGains =>
      _equalizerPreset == customEqPresetName
          ? List<double>.from(_customEqGains)
          : eqGainsFor(_equalizerPreset);
  List<CustomPlaylist> get playlists => _playlists;
  double get defaultSpeed => _defaultSpeed;
  bool get hideUnknownArtist => _hideUnknownArtist;
  bool get offlineMetadataOnly => _offlineMetadataOnly;
  String? get organizerDestinationUri => _organizerDestinationUri;
  String? get organizerDestinationName => _organizerDestinationName;
  bool get organizerMoveMode => _organizerMoveMode;
  String? get quarantineDestinationUri => _quarantineDestinationUri;
  String? get quarantineDestinationName => _quarantineDestinationName;
  List<QuarantineEntry> get quarantineEntries =>
      List<QuarantineEntry>.unmodifiable(_quarantineEntries);
  int get quarantineEntryCount => _quarantineEntries.length;

  /// Единая история копирований, переносов, удалений и работы с карантином.
  List<MediaOperation> get mediaOperations =>
      List<MediaOperation>.unmodifiable(_mediaOperations);
  int get mediaOperationCount => _mediaOperations.length;

  /// Добавляет запись в историю операций и сохраняет её между запусками.
  Future<void> recordMediaOperation(MediaOperation operation) async {
    _mediaOperations = <MediaOperation>[
      operation,
      ..._mediaOperations.where((item) => item.id != operation.id),
    ].take(MediaOperation.maxEntries).toList(growable: false);
    await _saveMediaOperations();
    _notify('mediaOperations');
  }

  Future<void> clearMediaOperationHistory() async {
    if (_mediaOperations.isEmpty) return;
    _mediaOperations = <MediaOperation>[];
    await _prefsStore.remove(MediaOperation.storageKey);
    _notify('mediaOperations');
  }

  Future<void> _saveMediaOperations() {
    return _prefsStore.setString(
      MediaOperation.storageKey,
      MediaOperation.encodeList(_mediaOperations),
    );
  }

  Future<void> _logMediaOperation(
    MediaOperationKind kind, {
    bool automatic = false,
    int requested = 0,
    int copied = 0,
    int skipped = 0,
    int failed = 0,
    int deleted = 0,
    int pending = 0,
    int bytes = 0,
    String? destination,
    String? error,
    bool cancelled = false,
  }) {
    return recordMediaOperation(
      MediaOperation.now(
        kind: kind,
        automatic: automatic,
        requested: requested,
        copied: copied,
        skipped: skipped,
        failed: failed,
        deleted: deleted,
        pending: pending,
        bytes: bytes,
        destination: destination,
        error: error,
        cancelled: cancelled,
      ),
    );
  }

  /// Допуск длительности для «похожих» записей. 0 — только точное совпадение
  /// длительности; 100% дубликаты от него не зависят.
  int get duplicateToleranceMs => _duplicateToleranceMs;

  Future<void> setDuplicateToleranceMs(int value) async {
    final next = value.clamp(0, 10000).toInt();
    if (next == _duplicateToleranceMs) return;
    _duplicateToleranceMs = next;
    await _prefsStore.setInt('duplicate_scan_tolerance_ms', next);
    _notify('duplicateTolerance');
  }

  Future<void> addQuarantineEntries(
    Iterable<QuarantineEntry> entries,
  ) async {
    final byId = <String, QuarantineEntry>{
      for (final entry in _quarantineEntries) entry.id: entry,
    };
    var changed = false;
    for (final entry in entries) {
      byId[entry.id] = entry;
      changed = true;
    }
    if (!changed) return;
    final merged = byId.values.toList(growable: false)
      ..sort((a, b) => b.movedAt.compareTo(a.movedAt));
    _quarantineEntries = merged
        .take(QuarantineEntry.maxEntries)
        .toList(growable: false);
    await _saveQuarantineEntries();
    _notify('quarantineManifest');
  }

  Future<void> removeQuarantineEntries(Iterable<String> ids) async {
    final remove = ids.toSet();
    if (remove.isEmpty) return;
    final next = _quarantineEntries
        .where((entry) => !remove.contains(entry.id))
        .toList(growable: false);
    if (next.length == _quarantineEntries.length) return;
    _quarantineEntries = next;
    await _saveQuarantineEntries();
    _notify('quarantineManifest');
  }

  Future<void> clearQuarantineManifest() async {
    if (_quarantineEntries.isEmpty) return;
    _quarantineEntries = <QuarantineEntry>[];
    await _saveQuarantineEntries();
    _notify('quarantineManifest');
  }

  Future<void> _saveQuarantineEntries() {
    return _prefsStore.setString(
      QuarantineEntry.storageKey,
      jsonEncode(
        _quarantineEntries
            .map((entry) => entry.toJson())
            .toList(growable: false),
      ),
    );
  }

  Future<void> setQuarantineDestination(String uri, String name) async {
    _quarantineDestinationUri = uri;
    _quarantineDestinationName = name;
    await _prefsStore.setString('quarantine_destination_uri', uri);
    await _prefsStore.setString('quarantine_destination_name', name);
    _notify('quarantineDestination');
  }

  Future<void> clearQuarantineDestination() async {
    _quarantineDestinationUri = null;
    _quarantineDestinationName = null;
    await _prefsStore.remove('quarantine_destination_uri');
    await _prefsStore.remove('quarantine_destination_name');
    _notify('quarantineDestination');
  }

  /// Перемещает выбранные файлы в карантинную SAF-папку.
  ///
  /// Сначала создаёт и проверяет копии (размер + SHA-256), затем одним
  /// системным подтверждением удаляет источники. Если подтверждение
  /// отменено, копии остаются в карантине, а оригиналы — на месте.
  Future<AutoOrganizerRun?> moveToQuarantine(
    Iterable<AudioTrack> tracks,
  ) async {
    if (!systemDeleteConfirmationSupported) {
      return const AutoOrganizerRun(requested: 0, error: 'unsupported');
    }
    if (_autoOrganizerRunning || _manualOrganizerRunning) {
      return const AutoOrganizerRun(requested: 0, error: 'busy');
    }
    final destination = _quarantineDestinationUri;
    if (destination == null || destination.isEmpty) {
      return const AutoOrganizerRun(requested: 0, error: 'folder');
    }
    final list = <int, AudioTrack>{
      for (final track in tracks) track.id: track,
    }.values.toList(growable: false);
    if (list.isEmpty) {
      return const AutoOrganizerRun(requested: 0);
    }
    _manualOrganizerRunning = true;
    _autoOrganizerTimer?.cancel();
    try {
      final report = await MediaOrganizerService.instance.copyTracks(
        treeUri: destination,
        files: <Map<String, Object?>>[
          for (final track in list)
            <String, Object?>{
              'id': track.id,
              'uri': track.uri,
              'path': track.data ?? '',
              'name': AutoOrganizerSettings.fileNameFor(track),
              'size': track.size ?? 0,
            },
        ],
      );
      final byId = {for (final track in list) track.id: track};
      final handledItems = <OrganizerCopyItem>[
        ...report.copied,
        ...report.skipped,
      ];
      final movedAt = DateTime.now().millisecondsSinceEpoch;
      final manifest = <QuarantineEntry>[];
      for (final item in handledItems) {
        final track = byId[item.id];
        if (track == null || item.uri.isEmpty) continue;
        manifest.add(
          QuarantineEntry(
            id: item.uri,
            originalPath: track.data ?? '',
            originalUri: track.uri,
            fileName: item.name,
            quarantineUri: item.uri,
            size: item.bytes,
            movedAt: movedAt,
            folderName: _quarantineDestinationName ?? 'Карантин',
            sha256: item.sha256,
          ),
        );
      }
      if (manifest.isNotEmpty) {
        await addQuarantineEntries(manifest);
        await MediaOrganizerService.instance.writeQuarantineManifest(
          treeUri: destination,
          entries: <Map<String, Object?>>[
            for (final entry in manifest)
              <String, Object?>{
                'uri': entry.quarantineUri,
                'originalPath': entry.originalPath,
                'originalUri': entry.originalUri,
                'fileName': entry.fileName,
                'size': entry.size,
                'sha256': entry.sha256,
                'movedAt': entry.movedAt,
              },
          ],
        );
      }
      var deleted = 0;
      if (report.ok && !report.cancelled && handledItems.isNotEmpty) {
        // Пропущенные файлы тоже можно удалять только при подтверждённом URI
        // и полном 64-символьном SHA-256 от нативной части.
        final handledTracks = handledItems
            .where((item) => item.uri.isNotEmpty && item.sha256.length == 64)
            .map((item) => byId[item.id])
            .whereType<AudioTrack>()
            .toList(growable: false);
        if (handledTracks.isNotEmpty) {
          deleted = (await deleteTracksDetailed(
            handledTracks,
            record: false,
          ))
              .length;
        }
      }
      final summary = AutoOrganizerRun(
        requested: list.length,
        copied: report.copied.length,
        skipped: report.skipped.length,
        failed: report.failed.length,
        deleted: deleted,
        pending: handledItems.length - deleted,
        cancelled: report.cancelled,
        error: report.ok ? null : (report.error ?? 'copy_failed'),
      );
      await _logMediaOperation(
        MediaOperationKind.quarantine,
        requested: list.length,
        copied: report.copied.length,
        skipped: report.skipped.length,
        failed: report.failed.length,
        deleted: deleted,
        pending: handledItems.length - deleted,
        bytes: list.fold<int>(0, (sum, track) => sum + (track.size ?? 0)),
        destination: _quarantineDestinationName,
        error: summary.error,
        cancelled: report.cancelled,
      );
      return summary;
    } finally {
      _manualOrganizerRunning = false;
    }
  }

  Future<void> setOrganizerDestination(String uri, String name) async {
    final changed = _organizerDestinationUri != uri;
    _organizerDestinationUri = uri;
    _organizerDestinationName = name;
    if (changed) {
      _organizerLedger.bindDestination(uri);
      _autoMovePaused = false;
      _pendingMoves = <PendingMoveEntry>[];
      unawaited(_savePendingMoves());
      await _organizerLedger.persist(_prefsStore);
    }
    await _prefsStore.setString('organizer_destination_uri', uri);
    await _prefsStore.setString('organizer_destination_name', name);
    _notify('organizerDestination');
  }

  void clearOrganizerDestination() {
    _organizerDestinationUri = null;
    _organizerDestinationName = null;
    _autoOrganizerTimer?.cancel();
    _autoMovePaused = false;
    _pendingMoves = <PendingMoveEntry>[];
    _organizerLedger.bindDestination(null);
    unawaited(_savePendingMoves());
    unawaited(_organizerLedger.persist(_prefsStore));
    unawaited(_prefsStore.remove('organizer_destination_uri'));
    unawaited(_prefsStore.remove('organizer_destination_name'));
    _notify('organizerDestination');
  }

  void setOrganizerMoveMode(bool value) {
    if (_organizerMoveMode == value) return;
    _organizerMoveMode = value;
    unawaited(_prefsStore.setBool('organizer_move_mode', value));
    _notify('organizerMoveMode');
  }

  AutoOrganizerSettings get autoOrganizerSettings => _autoOrganizer;
  bool get autoOrganizerRunning => _autoOrganizerRunning;
  bool get manualOrganizerRunning => _manualOrganizerRunning;

  /// Результат последней авто-операции для уведомления в UI. Меняется только
  /// при фоновом (не ручном) запуске; [autoOrganizerNoticeId] позволяет
  /// отличить повторный одинаковый текст.
  String? get autoOrganizerNotice => _autoOrganizerNotice;
  int get autoOrganizerNoticeId => _autoOrganizerNoticeId;

  void _publishAutoOrganizerNotice(AutoOrganizerRun run) {
    _autoOrganizerNotice = 'Авто-организация: ${run.describe()}';
    _autoOrganizerNoticeId += 1;
    _notify('autoOrganizerNotice');
  }

  void setManualOrganizerRunning(bool value) {
    _manualOrganizerRunning = value;
    if (value) _autoOrganizerTimer?.cancel();
  }

  /// Любая операция с SAF уже выполняется.
  bool get organizerBusy => _autoOrganizerRunning || _manualOrganizerRunning;
  bool get autoOrganizerReady =>
      _autoOrganizer.enabled && _organizerDestinationUri != null;

  /// На Android 11+ пакетное удаление подтверждается системным диалогом.
  /// На более старых версиях такого API нет, поэтому «перенос» и авто-перенос
  /// недоступны: иначе файлы удалялись бы без системного подтверждения.
  bool get systemDeleteConfirmationSupported =>
      !Platform.isAndroid ||
      (_androidApiLevel != null && _androidApiLevel! >= 30);

  Future<void> _loadAndroidApiLevel() async {
    if (!Platform.isAndroid) return;
    final level = await MediaOrganizerService.instance.androidApiLevel();
    if (level > 0) {
      _androidApiLevel = level;
      _notify('androidApiLevel');
    }
  }
  bool get autoMovePaused => _autoMovePaused;
  int get organizerLedgerSize => _organizerLedger.length;
  int get autoOrganizerPendingMoves => _pendingMoves.length;

  List<AudioTrack> _resolvePendingMoveTracks() {
    final byId = {for (final track in _allTracks) track.id: track};
    final missing = <int>{};
    final result = <AudioTrack>[];
    for (final entry in _pendingMoves) {
      final track = byId[entry.id];
      if (track == null || !_pendingMoveMatches(entry, track)) {
        missing.add(entry.id);
        continue;
      }
      result.add(track);
    }
    if (missing.isNotEmpty && _allTracks.isNotEmpty) {
      // Если медиатека ещё не загрузилась, не считаем записи пропавшими:
      // иначе подтверждение удаления потеряет сохранённый журнал ожидания.
      _pendingMoves =
          _pendingMoves.where((entry) => !missing.contains(entry.id)).toList();
      unawaited(_savePendingMoves());
    }
    return result;
  }

  /// MediaStore ID может переиспользоваться после переиндексации. Перед
  /// удалением источника сверяем сохранённые путь/размер/дату, иначе можно
  /// удалить чужой файл, получивший тот же ID.
  bool _pendingMoveMatches(PendingMoveEntry entry, AudioTrack track) {
    if (entry.uri != track.uri) return false;
    final savedPath = entry.path?.trim();
    final trackPath = track.data?.trim();
    if (savedPath != null &&
        savedPath.isNotEmpty &&
        trackPath != null &&
        trackPath.isNotEmpty &&
        savedPath != trackPath) {
      return false;
    }
    if (entry.size > 0 && (track.size ?? 0) > 0 && entry.size != track.size) {
      return false;
    }
    final savedDate = entry.dateAdded ?? 0;
    final trackDate = track.dateAdded ?? 0;
    if (savedDate > 0 && trackDate > 0 && savedDate != trackDate) {
      return false;
    }
    return true;
  }

  Future<void> _addPendingMoves(
    Map<AudioTrack, OrganizerCopyItem> copies,
  ) async {
    final ids = copies.keys.map((track) => track.id).toSet();
    _pendingMoves = [
      for (final entry in _pendingMoves)
        if (!ids.contains(entry.id)) entry,
      for (final MapEntry(key: track, value: copy) in copies.entries)
        PendingMoveEntry(
          id: track.id,
          uri: track.uri,
          size: track.size ?? 0,
          path: track.data,
          dateAdded: track.dateAdded,
          copyUri: copy.uri,
          sha256: copy.sha256,
        ),
    ];
    if (_pendingMoves.length > 4000) {
      _pendingMoves = _pendingMoves.sublist(_pendingMoves.length - 4000);
    }
    await _savePendingMoves();
  }

  Future<List<AudioTrack>> _verifyPendingMoves(List<AudioTrack> tracks) async {
    final entries = {for (final entry in _pendingMoves) entry.id: entry};
    final verified = await MediaOrganizerService.instance.verifyCopies([
      for (final track in tracks)
        {
          'id': track.id,
          'path': track.data,
          'copyUri': entries[track.id]?.copyUri,
          'sha256': entries[track.id]?.sha256,
        },
    ]);
    final pending = _pendingMoves.toSet();
    return [
      for (final track in tracks)
        if (verified.contains(track.id) && pending.contains(entries[track.id]))
          track,
    ];
  }

  Future<void> _removePendingMoves(Set<int> ids) async {
    if (ids.isEmpty) return;
    _pendingMoves =
        _pendingMoves.where((entry) => !ids.contains(entry.id)).toList();
    await _savePendingMoves();
  }

  Future<void> _savePendingMoves() {
    return _prefsStore.setString(
      PendingMoveEntry.storageKey,
      jsonEncode([for (final entry in _pendingMoves) entry.toJson()]),
    );
  }

  /// Сколько треков подходит под текущие фильтры авто-организации.
  int autoOrganizerCandidateCount({bool includeCurrent = false}) =>
      autoOrganizerCandidates(includeCurrent: includeCurrent).length;

  List<AudioTrack> autoOrganizerCandidates({bool includeCurrent = false}) {
    final current = includeCurrent ? null : currentTrack;
    return _allTracks.where((track) {
      if (track.id == current?.id) return false;
      if (!_autoOrganizer.allows(track)) return false;
      if (_autoOrganizer.onlyNew &&
          _organizerLedger.contains(AutoOrganizerSettings.trackKey(track))) {
        return false;
      }
      return true;
    }).toList(growable: false);
  }

  Future<void> setAutoOrganizerMode(AutoOrganizerMode mode) async {
    if (_autoOrganizer.mode == mode) return;
    _autoOrganizer = _autoOrganizer.copyWith(mode: mode);
    if (mode == AutoOrganizerMode.off) {
      _autoOrganizerTimer?.cancel();
      _autoMovePaused = false;
    }
    if (mode != AutoOrganizerMode.move && _pendingMoves.isNotEmpty) {
      // Копии уже созданы, но пользователь отказался от переноса. Оставляем
      // оригиналы на месте и снимаем отложенное удаление.
      _pendingMoves = <PendingMoveEntry>[];
      _autoMovePaused = false;
      await _savePendingMoves();
    }
    await _saveAutoOrganizerSettings();
    _notify('autoOrganizerMode');
  }

  Future<void> setAutoOrganizerPreviewAcknowledged(bool value) async {
    if (_autoOrganizer.previewAcknowledged == value) return;
    _autoOrganizer =
        _autoOrganizer.copyWith(previewAcknowledged: value);
    await _saveAutoOrganizerSettings();
    _notify('autoOrganizerPreview');
  }

  Future<void> updateAutoOrganizerSettings(
    AutoOrganizerSettings settings,
  ) async {
    _autoOrganizer = settings;
    await _saveAutoOrganizerSettings();
    _notify('autoOrganizerSettings');
  }

  Future<void> resetAutoOrganizerLedger() async {
    _organizerLedger.clear();
    _autoMovePaused = false;
    await _organizerLedger.persist(_prefsStore);
    _notify('organizerLedger');
  }

  /// Отказывается от отложенного удаления источников. Копии остаются,
  /// оригиналы тоже — это безопасная отмена, а не удаление.
  Future<void> discardPendingMoves() async {
    _pendingMoves = <PendingMoveEntry>[];
    _autoMovePaused = false;
    await _savePendingMoves();
    _notify('organizerPendingMoves');
  }

  /// Продолжает перенос: просит Android подтвердить удаление источников,
  /// для которых копии уже созданы и проверены. Новые файлы не копируются —
  /// это отдельный запуск, чтобы не показывать два диалога подряд.
  ///
  /// Текущий трек не исключается: пользователь уже нажал «Подтвердить
  /// удаление», и удаление текущего корректно остановит воспроизведение.
  Future<AutoOrganizerRun?> resolvePendingMoves({
    bool skipCurrent = false,
  }) async {
    if (_autoOrganizerRunning || _manualOrganizerRunning) return null;
    if (_autoOrganizer.mode != AutoOrganizerMode.move) return null;
    if (!systemDeleteConfirmationSupported) {
      return const AutoOrganizerRun(requested: 0, error: 'unsupported');
    }

    final pendingTracks = _resolvePendingMoveTracks();
    if (pendingTracks.isEmpty) {
      if (_pendingMoves.isNotEmpty) {
        return const AutoOrganizerRun(requested: 0, error: 'library_loading');
      }
      _autoMovePaused = false;
      await _savePendingMoves();
      return const AutoOrganizerRun(requested: 0);
    }
    if (skipCurrent) {
      pendingTracks.removeWhere((track) => track.id == currentTrack?.id);
      if (pendingTracks.isEmpty) {
        return AutoOrganizerRun(requested: 1, pending: _pendingMoves.length);
      }
    }

    _autoOrganizerRunning = true;
    _notify('autoOrganizerStart');
    try {
      final verified = await _verifyPendingMoves(pendingTracks);
      if (skipCurrent) {
        verified.removeWhere((track) => track.id == currentTrack?.id);
      }
      if (verified.isEmpty) {
        return AutoOrganizerRun(
          requested: pendingTracks.length,
          pending: _pendingMoves.length,
          error: 'copy_unverified',
        );
      }
      final deletedIds = await deleteTracksDetailed(
        verified,
        record: !skipCurrent,
      );
      await _removePendingMoves(deletedIds);
      final left = _pendingMoves.length;
      _autoMovePaused = left > 0;
      final summary = AutoOrganizerRun(
        requested: pendingTracks.length,
        deleted: deletedIds.length,
        pending: left,
        failed: pendingTracks.length - verified.length,
        cancelled: deletedIds.length < verified.length,
      );
      if (skipCurrent) {
        await _logMediaOperation(
          MediaOperationKind.autoMove,
          requested: summary.requested,
          deleted: summary.deleted,
          failed: summary.failed,
          pending: summary.pending,
          bytes: verified.fold<int>(0, (sum, track) => sum + (track.size ?? 0)),
          destination: _organizerDestinationName,
          cancelled: summary.cancelled,
        );
      }
      _autoOrganizer = _autoOrganizer.copyWith(
        lastRunAt: DateTime.now().millisecondsSinceEpoch,
        lastResult: summary.describe(),
        lastCopied: 0,
        lastSkipped: 0,
        lastFailed: 0,
      );
      await _saveAutoOrganizerSettings();
      return summary;
    } catch (_) {
      return const AutoOrganizerRun(requested: 0, error: 'delete_failed');
    } finally {
      _autoOrganizerRunning = false;
      _notify('autoOrganizerFinish');
      _notify('organizerPendingMoves');
    }
  }

  Future<void> _saveAutoOrganizerSettings() {
    return _prefsStore.setString(
      'auto_organizer_v1',
      jsonEncode(_autoOrganizer.toJson()),
    );
  }

  void _scheduleAutoOrganizer() {
    final settings = _autoOrganizer;
    if (!settings.enabled ||
        !settings.runOnRefresh ||
        _manualOrganizerRunning ||
        _organizerDestinationUri == null) {
      return;
    }
    _autoOrganizerTimer?.cancel();
    _autoOrganizerTimer = Timer(const Duration(seconds: 4), () {
      unawaited(runAutoOrganizer());
    });
  }

  /// Запускает авто-организацию вручную или по расписанию.
  ///
  /// Копирование идёт в фоне через нативный SAF-мост. Для режима «Перенести»
  /// после проверки копий открывается одно системное подтверждение удаления
  /// источников; отмена оставляет и копии, и оригиналы.
  Future<AutoOrganizerRun?> runAutoOrganizer({bool manual = false}) async {
    final settings = _autoOrganizer;
    if (_autoOrganizerRunning || _manualOrganizerRunning) return null;
    if (settings.mode == AutoOrganizerMode.off) return null;
    if (settings.mode == AutoOrganizerMode.move &&
        !systemDeleteConfirmationSupported) {
      if (!manual) return null;
      return const AutoOrganizerRun(requested: 0, error: 'unsupported');
    }
    if (!manual && !settings.previewAcknowledged) return null;

    final destination = _organizerDestinationUri;
    if (destination == null || destination.isEmpty) {
      if (!manual) return null;
      return const AutoOrganizerRun(requested: 0, error: 'folder');
    }
    // Отложенное удаление подтверждает только пользователь. Авто-режим не
    // должен открывать системный диалог при запуске приложения.
    if (!manual && _pendingMoves.isNotEmpty) return null;
    if (!manual && _autoMovePaused) return null;
    if (!manual &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return null;
    }

    final current = currentTrack;
    if (settings.mode == AutoOrganizerMode.move && _pendingMoves.isNotEmpty) {
      return resolvePendingMoves(skipCurrent: true);
    }

    final candidates = _allTracks.where((track) {
      if (track.id == current?.id) return false;
      if (!settings.allows(track)) return false;
      if (settings.onlyNew &&
          _organizerLedger.contains(AutoOrganizerSettings.trackKey(track))) {
        return false;
      }
      return true;
    }).toList(growable: false);

    if (candidates.isEmpty) {
      if (!manual) return null;
      const empty = AutoOrganizerRun(requested: 0);
      _autoOrganizer = _autoOrganizer.copyWith(
        lastRunAt: DateTime.now().millisecondsSinceEpoch,
        lastResult: empty.describe(),
        lastCopied: 0,
        lastSkipped: 0,
        lastFailed: 0,
      );
      await _saveAutoOrganizerSettings();
      _notify('autoOrganizerRun');
      return empty;
    }

    _autoOrganizerRunning = true;
    _notify('autoOrganizerStart');
    AutoOrganizerRun? outcome;
    try {
      final files = <Map<String, Object?>>[
        for (final track in candidates)
          <String, Object?>{
            'id': track.id,
            'uri': track.uri,
            'path': track.data ?? '',
            'name': AutoOrganizerSettings.fileNameFor(track),
            'size': track.size ?? 0,
          },
      ];
      final report = await MediaOrganizerService.instance.copyTracks(
        treeUri: destination,
        files: files,
      );
      final byId = {for (final track in candidates) track.id: track};
      final handled = <int, AudioTrack>{};
      final verifiedCopies = <AudioTrack, OrganizerCopyItem>{};
      for (final item in <OrganizerCopyItem>[
        ...report.copied,
        ...report.skipped,
      ]) {
        final track = byId[item.id];
        if (track != null) {
          handled[track.id] = track;
          if (item.uri.isNotEmpty && item.sha256.length == 64) {
            verifiedCopies[track] = item;
          }
        }
      }
      if (settings.mode == AutoOrganizerMode.copy &&
          destination == _organizerDestinationUri &&
          handled.isNotEmpty) {
        _organizerLedger.addAll(
          handled.values.map(AutoOrganizerSettings.trackKey),
        );
        await _organizerLedger.persist(_prefsStore);
      }

      var deleted = 0;
      var pending = 0;
      if (settings.mode == AutoOrganizerMode.move &&
          _autoOrganizer.mode == AutoOrganizerMode.move &&
          destination == _organizerDestinationUri &&
          verifiedCopies.isNotEmpty &&
          !report.cancelled &&
          report.ok) {
        final handledTracks = verifiedCopies.keys.toList(growable: false);
        // Журнал ожидания сохраняем до диалога: если приложение будет убито
        // во время системного подтверждения, копии не потеряются. Сюда входят
        // и пропущенные файлы: их содержимое уже сверено по SHA-256.
        await _addPendingMoves(verifiedCopies);
        if (_autoOrganizer.mode == AutoOrganizerMode.move &&
            destination == _organizerDestinationUri) {
          _organizerLedger.addAll(
            handledTracks.map(AutoOrganizerSettings.trackKey),
          );
          await _organizerLedger.persist(_prefsStore);
        }
        final canRequestDeletion = manual ||
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed;
        if (canRequestDeletion &&
            _autoOrganizer.mode == AutoOrganizerMode.move &&
            destination == _organizerDestinationUri &&
            _pendingMoves.isNotEmpty) {
          final deletedIds = await deleteTracksDetailed(
            handledTracks,
            record: false,
          );
          await _removePendingMoves(deletedIds);
          deleted = deletedIds.length;
          pending = _pendingMoves.length;
          if (pending > 0) _autoMovePaused = true;
        } else {
          // Приложение ушло в фон, пока шло копирование. Не показываем
          // системный диалог поверх чужого экрана: подтверждение выполнит
          // пользователь, когда вернётся.
          pending = _pendingMoves.length;
          _autoMovePaused = true;
        }
      }

      final summary = AutoOrganizerRun(
        requested: candidates.length,
        copied: report.copied.length,
        skipped: report.skipped.length,
        failed: report.failed.length,
        deleted: deleted,
        pending: pending,
        cancelled: report.cancelled,
        error: report.ok ? null : (report.error ?? 'copy_failed'),
      );
      await _logMediaOperation(
        settings.mode == AutoOrganizerMode.move
            ? MediaOperationKind.autoMove
            : MediaOperationKind.autoCopy,
        automatic: !manual,
        requested: candidates.length,
        copied: report.copied.length,
        skipped: report.skipped.length,
        failed: report.failed.length,
        deleted: deleted,
        pending: pending,
        bytes: candidates.fold<int>(0, (sum, track) => sum + (track.size ?? 0)),
        destination: _organizerDestinationName,
        error: summary.error,
        cancelled: report.cancelled,
      );
      _autoOrganizer = _autoOrganizer.copyWith(
        lastRunAt: DateTime.now().millisecondsSinceEpoch,
        lastResult: summary.describe(),
        lastCopied: report.copied.length,
        lastSkipped: report.skipped.length,
        lastFailed: report.failed.length,
      );
      outcome = summary;
      await _saveAutoOrganizerSettings();
      return summary;
    } catch (_) {
      final summary = AutoOrganizerRun(
        requested: candidates.length,
        error: 'copy_failed',
      );
      outcome = summary;
      await _logMediaOperation(
        settings.mode == AutoOrganizerMode.move
            ? MediaOperationKind.autoMove
            : MediaOperationKind.autoCopy,
        automatic: !manual,
        requested: candidates.length,
        bytes: candidates.fold<int>(0, (sum, track) => sum + (track.size ?? 0)),
        destination: _organizerDestinationName,
        error: summary.error,
      );
      _autoOrganizer = _autoOrganizer.copyWith(
        lastRunAt: DateTime.now().millisecondsSinceEpoch,
        lastResult: summary.describe(),
      );
      await _saveAutoOrganizerSettings();
      return summary;
    } finally {
      _autoOrganizerRunning = false;
      if (!manual && outcome != null) {
        _publishAutoOrganizerNotice(outcome);
      }
      _notify('autoOrganizerFinish');
    }
  }
  bool get resumePlayback => _resumePlayback;
  bool get mediaServiceReady => _audioHandler != null;
  String? get mediaServiceError => _mediaServiceError;
  String? get lastPlaybackError => _lastPlaybackError;
  DateTime? get lastPlaybackErrorAt => _lastPlaybackErrorAt;
  int get playbackErrorCount => _playbackErrorCount;

  /// Текущий трек — бесконечный интернет-поток.
  bool get isLiveStream => currentTrack?.isLive ?? false;

  /// Идёт ожидание или попытка переподключения радио.
  bool get isReconnecting =>
      _liveRetryInProgress || (_liveRetryTimer?.isActive ?? false);

  int get liveRetryAttempts => _liveRetryAttempts;

  List<String> get mediaDebugLog {
    try {
      return _audioHandler?.debugLog ?? const [];
    } catch (_) {
      return const [];
    }
  }

  String get mediaDiagnostics {
    try {
      return _audioHandler?.diagnostics ?? 'Обработчик не подключён';
    } catch (e) {
      return 'ошибка: $e';
    }
  }

  void _notifyMediaBrowseChanged() {
    _audioHandler?.notifyBrowseChanged();
  }

  void setMediaServiceError(String message) {
    _mediaServiceError = message;
    _notify('setMediaServiceError');
  }

  static const MethodChannel _deleteChannel = MethodChannel(
    'neonwave/deletion',
  );

  Future<bool> deleteTrack(AudioTrack track, {bool record = true}) async {
    return await deleteTracks([track], record: record) == 1;
  }

  /// Delete a selected batch with one Android system confirmation when the
  /// platform provides MediaStore.createDeleteRequest.
  Future<int> deleteTracks(
    Iterable<AudioTrack> tracks, {
    bool record = true,
  }) async {
    return (await deleteTracksDetailed(tracks, record: record)).length;
  }

  /// Как [deleteTracks], но возвращает ID реально удалённых файлов.
  /// Нужен авто-переносу, чтобы повторять подтверждение только для тех
  /// источников, которые пользователь оставил.
  ///
  /// [record] = false используется составными операциями (перенос в папку или
  /// карантин): они пишут в историю одну запись с полным результатом, а не
  /// отдельное удаление.
  Future<Set<int>> deleteTracksDetailed(
    Iterable<AudioTrack> tracks, {
    bool record = true,
  }) async {
    final requested = <int, AudioTrack>{
      for (final track in tracks) track.id: track,
    };
    if (requested.isEmpty) return <int>{};

    try {
      final deletedIds = await _deleteChannel.invokeListMethod<int>(
            'deleteTracks',
            {
              'ids': requested.keys.toList(growable: false),
              'paths': [
                for (final track in requested.values) track.data ?? track.uri,
              ],
            },
          ) ??
          const <int>[];
      final deleted = <int>{};
      var deletedBytes = 0;
      for (final id in deletedIds.toSet()) {
        final track = requested[id];
        if (track == null) continue;
        await _removeDeletedTrackFromLibrary(track);
        deleted.add(id);
        deletedBytes += track.size ?? 0;
      }
      if (record && deleted.isNotEmpty) {
        await _logMediaOperation(
          MediaOperationKind.delete,
          requested: requested.length,
          deleted: deleted.length,
          bytes: deletedBytes,
        );
      }
      return deleted;
    } catch (_) {
      return <int>{};
    }
  }

  Future<void> _removeDeletedTrackFromLibrary(AudioTrack track) async {
    final deletedId = track.id;
    _allTracks.removeWhere((t) => t.id == deletedId);
    _libraryRawTracks.removeWhere((t) => t.id == deletedId);
    if (_ignoredTracks.isNotEmpty) {
      _ignoredTracks.removeWhere((t) => t.id == deletedId);
    }
    _invalidateFolderCache();
    _invalidateCategoryCache();
    _favoriteIds.removeWhere((id) => id == deletedId);
    _favoriteKeys.remove(favoriteKeyForTrack(track));
    for (var i = 0; i < _playlists.length; i++) {
      final ids =
          _playlists[i].trackIds.where((id) => id != deletedId).toList();
      if (ids.length != _playlists[i].trackIds.length) {
        _playlists[i] = _playlists[i].copyWith(trackIds: ids);
      }
    }

    final queueIndex = _playlist.indexWhere((t) => t.id == deletedId);
    if (queueIndex >= 0) {
      final wasCurrent = queueIndex == _currentIndex;
      final wasPlaying = _isPlaying;
      _playlist.removeAt(queueIndex);
      if (_originalPlaylist.isNotEmpty) {
        _originalPlaylist = _originalPlaylist
            .where((t) => t.id != deletedId)
            .toList(growable: false);
      }

      if (_playlist.isEmpty) {
        _repeatA = null;
        _repeatB = null;
        await _audioPlayer.stop();
        _isPlaying = false;
        _position = Duration.zero;
        _duration = Duration.zero;
        _currentIndex = -1;
        await _rebuildPlaylist();
      } else if (wasCurrent) {
        _repeatA = null;
        _repeatB = null;
        final nextIndex =
            queueIndex < _playlist.length ? queueIndex : _playlist.length - 1;
        _currentIndex = nextIndex;
        _position = Duration.zero;
        _duration = Duration(milliseconds: _playlist[nextIndex].duration);
        await _rebuildPlaylist();
        if (wasPlaying) await playAt(nextIndex);
      } else {
        if (queueIndex < _currentIndex) _currentIndex -= 1;
        final local = queueIndex - _nativeOffset;
        final inWindow = local >= 0 && local < _nativeLength;
        if (inWindow) {
          _switchingSource = true;
          try {
            await _audioPlayer.removeAudioSourceAt(local);
            _nativeLength -= 1;
            _lastEventIndex = _currentIndex;
            _syncAudioHandlerQueue();
          } catch (_) {
            await _rebuildPlaylist();
          } finally {
            _switchingSource = false;
          }
        } else {
          await _rebuildPlaylist();
        }
      }
    }

    if (!_favoritesLoaded) {
      _pendingFavoriteOps.add((
        id: deletedId,
        key: favoriteKeyForTrack(track),
        favorite: false,
      ));
    }
    await _saveFavorites();
    await _savePlaylists();
    _notifyMediaBrowseChanged();
    _notify('deleteTrack');
  }

  /// FPS-оверлей для замера лагов (Настройки → Диагностика).
  final ValueNotifier<bool> perfOverlay = ValueNotifier(false);

  void setPerfOverlay(bool v) {
    perfOverlay.value = v;
    _prefsStore.setBool('perf_overlay', v);
    _notify('setPerfOverlay');
  }

  bool get notifCustomActions => _notifCustomActions;

  void setNotifCustomActions(bool v) {
    _notifCustomActions = v;
    _prefsStore.setBool('notif_custom_actions', v);
    _audioHandler?.setUseCustomActions(v);
    _notify('setNotifCustomActions');
  }

  void attachAudioHandler(PlayerAudioHandler handler) {
    _audioHandler = handler;
    handler.setUseCustomActions(_notifCustomActions);
    handler.setShuffleState(_shuffleMode);
    handler.setRepeatState(_repeatMode.index);
    final track = currentTrack;
    if (track != null) handler.setFavoriteState(isFavorite(track.id));
    // The MediaSession may attach after the initial native window has been
    // materialized. Publish the current bounded window immediately so the
    // lockscreen/notification starts from a consistent queue.
    _syncAudioHandlerQueue();
    _notify('attachAudioHandler');
  }

  bool isFavorite(int id) => _favoriteIds.contains(id);

  late final Future<void> _initFuture;
  final Future<SharedPreferences>? _prefsFuture;
  late final Future<SharedPreferences> _resolvedPrefsFuture =
      _prefsFuture ?? SharedPreferences.getInstance();
  late final PrefsStore _prefsStore = PrefsStore(_resolvedPrefsFuture);
  final RescueStore? _rescue;
  Future<bool>? _authorizedLoadFuture;
  Future<void>? _trackScanFuture;
  StreamSubscription<dynamic>? _mediaStoreSubscription;
  Timer? _mediaStoreRefreshTimer;

  static const EventChannel _mediaStoreEvents =
      EventChannel('audio_player/media_store_changes');

  PlayerProvider({
    Future<SharedPreferences>? prefsFuture,
    RescueStore? rescue,
  })  : _prefsFuture = prefsFuture,
        _rescue = rescue,
        _audioQuery = OnAudioQuery() {
    _equalizer = AndroidEqualizer();
    _loudness = AndroidLoudnessEnhancer();
    _audioPlayer = AudioPlayer(
      audioPipeline: AudioPipeline(
        androidAudioEffects: [_equalizer, _loudness],
      ),
    );
    _initFuture = _init();
  }

  /// Completes after persisted settings and the audio session are initialized.
  /// Initialization failures are logged but do not prevent the app from
  /// starting, preserving the pre-existing provider resilience.
  Future<void> get ready async {
    try {
      await _initFuture;
    } catch (e, stack) {
      DebugLog.log('PlayerProvider init failed', e, stack);
    }
  }

  /// Flushes state changed before preferences became available and drains the
  /// serialized write queue before the app is suspended or detached.
  Future<void> flushPersistence() async {
    await _flushPendingWrites();
    await _prefsStore.flush();
  }

  final List<StreamSubscription<dynamic>> _subs = [];

  /// Гард от серии seek'ов при активном A/B-повторе.
  bool _seekingToRepeatA = false;
  bool _playbackStartedByUser = false;

  Future<void> _init() async {
    unawaited(_loadAndroidApiLevel());
    final rescue = _rescue;
    if (rescue != null) await rescue.ready;
    final prefsFuture = _resolvedPrefsFuture;
    final sw = Stopwatch()..start();
    var failed = false;
    try {
      _prefs = await prefsFuture.timeout(const Duration(seconds: 3));
      _prefsStore.adopt(_prefs!);
      DebugLog.log('prefs: загружены за ${sw.elapsedMilliseconds} мс');
    } on TimeoutException {
      DebugLog.log('SharedPreferences init: таймаут 3 с');
    } catch (e, st) {
      failed = true;
      DebugLog.log('SharedPreferences init failed', e, st);
    }

    // Аудио запускаем только после запроса prefs. Раньше setSpeed/audio_session
    // уходили в platform channel первыми и на части устройств блокировали
    // getInstance() — UI открывался, но любое сохранение молча пропадало.
    _attachPlayerStreams();
    unawaited(_configureAudioSessionWithTimeout());

    if (_prefs == null) {
      _loadRescueOnly();
      if (failed) {
        unawaited(_retryPrefsInit());
      } else {
        unawaited(_adoptLatePrefs(prefsFuture));
      }
      return;
    }

    await _loadPersistedState();
  }

  /// Один сбой platform channel не должен навсегда отключать сохранение.
  Future<void> _retryPrefsInit() async {
    for (var attempt = 1; attempt <= 2; attempt++) {
      await Future.delayed(Duration(seconds: attempt));
      try {
        final prefs = await SharedPreferences.getInstance();
        if (_prefs != null) return;
        _prefs = prefs;
        _prefsStore.adopt(prefs);
        await _loadPersistedState();
        _notify('prefs-retry');
        return;
      } catch (e, st) {
        DebugLog.log('SharedPreferences retry $attempt failed', e, st);
      }
    }
  }

  /// Если SharedPreferences не успел за таймаут, но всё-таки завершился —
  /// догружаем историю/плейлисты/настройки без перезапуска приложения.
  Future<void> _adoptLatePrefs(Future<SharedPreferences> prefsFuture) async {
    try {
      final prefs = await prefsFuture;
      if (_prefs != null) return;
      _prefs = prefs;
      _prefsStore.adopt(prefs);
      DebugLog.log('prefs: поздняя загрузка завершена');
      await _loadPersistedState();
      if (_resumePlayback && !_playbackStartedByUser) {
        await _maybeResume(allowReplace: true);
      }
      _notify('prefs-late');
    } catch (e, st) {
      DebugLog.log('SharedPreferences late init failed', e, st);
    }
  }

  /// Аварийная загрузка критичного состояния, когда SharedPreferences
  /// недоступны. RescueStore уже прочитал JSON-копию с диска.
  void _loadRescueOnly() {
    final rescue = _rescue;
    if (rescue == null) return;
    if (rescue.use('favorite_ids')) {
      final saved = rescue.get('favorite_ids');
      if (saved is List) {
        _favoriteIds.clear();
        for (final value in saved) {
          final id = value is int ? value : int.tryParse(value.toString());
          if (id != null) _favoriteIds.add(id);
        }
      }
    }
    if (rescue.use('favorite_keys')) {
      _favoriteKeys
        ..clear()
        ..addAll(_stringValues(rescue.get('favorite_keys')));
      _favoriteKeysAuthoritative = true;
    }
    for (final op in _pendingFavoriteOps) {
      if (op.favorite) {
        _favoriteIds.add(op.id);
        if (op.key != null) _favoriteKeys.add(op.key!);
      } else {
        _favoriteIds.remove(op.id);
        if (op.key != null) _favoriteKeys.remove(op.key);
      }
    }
    final hadPending = _pendingFavoriteOps.isNotEmpty;
    _pendingFavoriteOps.clear();
    _favoritesLoaded = true;
    _favoritesDirty = hadPending;

    if (!_sortTouched && rescue.use('sort_order')) {
      final saved = rescue.get('sort_order');
      if (saved is String) {
        _sortOrder = SortOrder.values.firstWhere(
          (s) => s.name == saved,
          orElse: () => SortOrder.title,
        );
      }
    }
    if (!_repeatTouched && rescue.use('repeat_mode')) {
      final saved = rescue.get('repeat_mode');
      if (saved is String) {
        _repeatMode = PlayerRepeatMode.values.firstWhere(
          (m) => m.name == saved,
          orElse: () => PlayerRepeatMode.off,
        );
      }
    }
    if (!_shuffleTouched && rescue.use('shuffle_mode')) {
      final saved = rescue.get('shuffle_mode');
      if (saved is bool) _shuffleMode = saved;
    }
    if (!_xBoostTouched && rescue.use('x_boost')) {
      final saved = rescue.get('x_boost');
      if (saved is bool) _xBoost = saved;
    }
    if (!_ignoreRulesTouched && rescue.use('ignore_rules')) {
      _ignoreRules = IgnoreRule.decodeList(rescue.get('ignore_rules'));
      if (_libraryRawTracks.isNotEmpty) {
        _applyIgnoreFilters(notify: false);
      }
    }

    _stateLoaded = true;
    _refreshTrackFavoriteFlags();
    _notifyMediaBrowseChanged();
    _audioHandler?.setShuffleState(_shuffleMode);
    _audioHandler?.setRepeatState(_repeatMode.index);
    _notify('rescue-only');
  }

  Future<void> _loadPersistedState() async {
    try {
      await _loadFavorites();
    } catch (e, st) {
      DebugLog.log('favorites load failed', e, st);
    }
    try {
      await _loadPlaylists();
    } catch (e, st) {
      DebugLog.log('playlists load failed', e, st);
    }
    try {
      await _loadSettings();
    } catch (e, st) {
      DebugLog.log('settings load failed', e, st);
    }
    _stateLoaded = true;
    await _flushPendingWrites();
    unawaited(_applyNativeLoopMode());
  }

  /// Сохраняет то, что пользователь успел изменить до готовности prefs.
  Future<void> _flushPendingWrites() async {
    final prefs = _prefs;
    if (prefs == null) return;
    if (_favoritesDirty) await _saveFavorites();
    if (_playlistsDirty) await _savePlaylists();
    if (_historyCleared) {
      await _prefsStore.remove('history');
      _historyDirty = false;
    } else if (_historyDirty) {
      await _prefsStore.setString('history', jsonEncode(_historyRaw));
      _historyDirty = false;
    }
    if (_sortTouched) {
      await _prefsStore.setString('sort_order', _sortOrder.name);
    }
    if (_repeatTouched) {
      await _prefsStore.setString('repeat_mode', _repeatMode.name);
    }
    if (_shuffleTouched) {
      await _prefsStore.setBool('shuffle_mode', _shuffleMode);
    }
    if (_xBoostTouched) {
      await _prefsStore.setBool('x_boost', _xBoost);
    }
    final rescue = _rescue;
    if (rescue != null) {
      rescue.setAll({
        if (_sortTouched) 'sort_order': _sortOrder.name,
        if (_repeatTouched) 'repeat_mode': _repeatMode.name,
        if (_shuffleTouched) 'shuffle_mode': _shuffleMode,
        if (_xBoostTouched) 'x_boost': _xBoost,
      });
    }
    await _prefsStore.flush();
  }

  Future<void> _configureAudioSessionWithTimeout() async {
    try {
      await _configureAudioSession().timeout(const Duration(seconds: 5));
    } on TimeoutException {
      DebugLog.log('audio_session: таймаут инициализации');
    } catch (e, st) {
      DebugLog.log('audio_session: ошибка инициализации', e, st);
    }
  }

  /// Подписки на just_audio не зависят от prefs/audio_session. Ставим их
  /// первыми, чтобы позиция, длительность и очередь обновлялись даже если
  /// platform channel инициализации завис.
  void _attachPlayerStreams() {
    _subs.add(
      _audioPlayer.positionStream.listen((pos) {
        _position = pos;
        // Локальный тикер для прогресса: мелкие виджеты (слайдер, время,
        // мини-прогресс) слушают его напрямую и не ждут глобальных нотификаций.
        positionTick.value = pos;
        if ((_sleepWaitingTrackEnd || _sleepTracksRemaining == 1) &&
            _sleepFadeOut) {
          _applySleepTrackEndFade(pos);
        }
        if (_repeatA != null && _repeatB != null && pos >= _repeatB!) {
          // ФИКС: seek вызывался на КАЖДОМ тике, пока он не завершится
          // (серия seek'ов). Теперь — один раз с гардом.
          if (!_seekingToRepeatA) {
            _seekingToRepeatA = true;
            _audioPlayer.seek(_repeatA!).whenComplete(() {
              _seekingToRepeatA = false;
            });
          }
        }
        _maybePersistPosition();
        // ФИКС ЛАГОВ: здесь РАНЬШЕ рассылался глобальный notifyListeners()
        // каждую секунду ('position-1Hz'), что перестраивало ВСЁ дерево
        // (тяжёлые вкладки DNA/Категории, все TrackTile) и давало фреймы ~1с.
        // Прогресс-виджеты читают positionTick напрямую через
        // ValueListenableBuilder, поэтому глобальный тик не нужен.
      }),
    );

    _subs.add(
      _audioPlayer.durationStream.listen((dur) {
        if (dur != null) {
          _duration = dur;
          _notify('durationStream');
        }
      }),
    );

    _subs.add(
      _audioPlayer.playerStateStream.listen((state) {
        // Дедуп: уведомляем UI только при реальном переключении play/pause,
        // а не на каждый тик плеера (иначе список/мини-плеер перестраиваются
        // постоянно, пока играет музыка).
        if (state.playing != _isPlaying) {
          _isPlaying = state.playing;
          _notify('playerStateStream');
        } else {
          _isPlaying = state.playing;
        }
      }),
    );

    _subs.add(
      _audioPlayer.processingStateStream.listen((state) {
        if (state == ProcessingState.ready) {
          _applyEqualizerPreset(_equalizerPreset);
          if (isLiveStream) {
            _liveRetryAttempts = 0;
            _liveRetryTimer?.cancel();
          }
        }
        if (state == ProcessingState.completed) {
          _onTrackComplete();
        }
      }),
    );

    // ProcessingState.completed относится ко всей последовательности sources,
    // а не к каждому элементу плейлиста. Для остановки после текущего трека
    // используем autoAdvance: событие возникает на границе дочернего источника,
    // в том числе при LoopMode.one. Обычный seek сюда не попадает.
    _subs.add(
      _audioPlayer.positionDiscontinuityStream.listen((event) {
        if (_switchingSource ||
            event.reason != PositionDiscontinuityReason.autoAdvance) {
          return;
        }
        if (_sleepWaitingTrackEnd) {
          _sleepWaitingTrackEnd = false;
          // Fade was applied during the final seconds of this source. Pause at
          // the boundary before the next source becomes audible.
          unawaited(
            Future<void>.microtask(
              () => _stopForSleep(fadeAlreadyApplied: true),
            ),
          );
          return;
        }
        if (_sleepTracksRemaining > 0) {
          _sleepTracksRemaining -= 1;
          if (_sleepTracksRemaining == 0) {
            unawaited(
              Future<void>.microtask(
                () => _stopForSleep(fadeAlreadyApplied: true),
              ),
            );
          } else {
            _lastSleepTrackFadeVolume = null;
            _notify('sleepTrackCountdown');
          }
        }
      }),
    );

    _subs.add(
      _audioPlayer.errorStream.listen((error) {
        _lastPlaybackError = error.toString();
        _lastPlaybackErrorAt = DateTime.now();
        _playbackErrorCount += 1;
        DebugLog.log('playback_error: $_lastPlaybackError');
        if (isLiveStream && !_liveRetryInProgress) {
          _scheduleLiveRetry();
        }
        _notify('errorStream');
      }),
    );

    // Единая обработка смены индекса из обоих стримов: playbackEventStream
    // и currentIndexStream (just_audio может листать очередь нативно без
    // playbackEvent, особенно при setAudioSources).
    _subs.add(
      _audioPlayer.playbackEventStream.listen((event) {
        if (_switchingSource) return;
        _handleIndexEvent(event.currentIndex);
      }),
    );

    _subs.add(
      _audioPlayer.currentIndexStream.listen((idx) {
        if (_switchingSource) return;
        _handleIndexEvent(idx);
      }),
    );
  }

  /// Настройка аудио-сессии: категория музыки (корректный аудиофокус, поведение
  /// при миксах/звонках) + пауза при отключении наушников (becomingNoisy).
  /// Без этого звук после отключения гарнитуры «выпрыгивал» в динамик.
  Future<void> _configureAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      _noisySub = session.becomingNoisyEventStream.listen((_) {
        if (_isPlaying) _audioPlayer.pause();
      });
      // F6: после звонка/потери аудио-фокуса и после смены устройства аудио-
      // эффекты пересоздаются системой, и пресет молча «слетал» на Flat.
      // Сбрасываем гейт `_lastEqApplied` и применяем эффекты заново.
      _sessionEventSub = session.interruptionEventStream.listen((e) {
        if (!e.begin) _reapplyAudioEffects();
      });
      _deviceSub = session.devicesChangedEventStream.listen((_) {
        _reapplyAudioEffects();
      });
    } catch (e) {
      DebugLog.log('audio_session: конфигурация недоступна', e);
    }
  }

  StreamSubscription<dynamic>? _noisySub;
  StreamSubscription<dynamic>? _sessionEventSub;
  StreamSubscription<dynamic>? _deviceSub;

  /// F6: пере-применение EQ/X-Boost после потери аудио-сессии или смены
  /// устройства вывода (гейт `_lastEqApplied` сбрасывается принудительно).
  void _reapplyAudioEffects() {
    if (debugNoAudioEffects) return;
    _lastEqApplied = null;
    _applyEqualizerPreset(_equalizerPreset);
    _applyLoudness();
  }

  /// Общий обработчик смены индекса плеера: repeat-one, история,
  /// избранное в уведомлении, нотификация UI и виджетов.
  void _handleIndexEvent(int? nativeIdx) {
    if (nativeIdx == null) return;
    final liveNative = _audioPlayer.currentIndex;
    if (liveNative != null && liveNative != nativeIdx) {
      // Drop stale queued stream event after a synchronous seek/slice update.
      return;
    }
    final idx = nativeIdx + _nativeOffset;
    // Repeat-one: just_audio листает очередь нативно, минуя next().
    // Ловим незапланированный автопереход и возвращаем трек в начало.
    if (idx != _lastEventIndex &&
        _repeatMode == PlayerRepeatMode.one &&
        !_nativeLoopOne &&
        _lastEventIndex >= 0 &&
        _lastEventIndex < _playlist.length) {
      final int back = _lastEventIndex - _nativeOffset;
      if (back >= 0 && back < _nativeLength) {
        _audioPlayer.seek(Duration.zero, index: back);
      }
      return;
    }
    final indexChanged = idx != _lastEventIndex;
    _lastEventIndex = idx;
    _currentIndex = idx;
    if (_currentIndex >= 0 && _currentIndex < _playlist.length) {
      final t = _playlist[_currentIndex];
      if (t.id != _lastHistoryTrackId) {
        _lastHistoryTrackId = t.id;
        _repeatA = null;
        _repeatB = null;
        if (!t.isLive) _recordHistory(t);
        _audioHandler?.setFavoriteState(isFavorite(t.id));
        // E3-часть 2: нативный автопереход (мимо playAt) — тоже применяем
        // баланс к новому треку, иначе поправка «залипнет» от прошлого.
        _baseVolumeMark = _volume;
        _applyLoudness();
        _audioPlayer.setVolume(_effectiveVolumeFor(t.id)).catchError((_) {});
      }
    }
    if (indexChanged) {
      _notify('_handleIndexEvent');
      WidgetService.playerChanged(this);
    }
    if (_finishIgnoredTrackId != null) {
      unawaited(_removeFinishedIgnoredTrack());
    }
  }

  /// Рекомендация №6: версия схемы настроек. Без неё ad-hoc миграции
  /// (как dateAdded -> dateAddedNew) накапливаются без контроля.
  static const int prefsSchemaVersion = 2;

  bool _readBool(SharedPreferences p, String key, bool fallback) {
    final v = p.get(key);
    return v is bool ? v : fallback;
  }

  double _readDouble(SharedPreferences p, String key, double fallback) {
    final v = p.get(key);
    return v is num ? v.toDouble() : fallback;
  }

  int _readInt(SharedPreferences p, String key, int fallback) {
    final v = p.get(key);
    return v is int ? v : fallback;
  }

  String? _readString(SharedPreferences p, String key) {
    final v = p.get(key);
    return v is String ? v : null;
  }

  void _migratePrefs(SharedPreferences prefs) {
    final from = _readInt(prefs, 'schema_version', 1);
    if (from >= prefsSchemaVersion) return;
    if (from < 2) {
      // v1 -> v2: SortOrder.dateAdded переименован в dateAddedNew.
      if (_readString(prefs, 'sort_order') == 'dateAdded') {
        _prefsStore.setString('sort_order', 'dateAddedNew');
      }
    }
    _prefsStore.setInt('schema_version', prefsSchemaVersion);
    DebugLog.log('prefs: миграция схемы $from -> $prefsSchemaVersion');
  }

  Future<void> _loadSettings() async {
    final prefs = _prefs;
    if (prefs == null) return;

    _migratePrefs(prefs);

    _defaultSpeed = _readDouble(prefs, 'default_speed', 1.0);
    perfOverlay.value = _readBool(prefs, 'perf_overlay', false);
    _hideUnknownArtist = _readBool(prefs, 'hide_unknown', false);
    _organizerDestinationUri = _readString(prefs, 'organizer_destination_uri');
    _organizerDestinationName =
        _readString(prefs, 'organizer_destination_name');
    _organizerMoveMode = _readBool(prefs, 'organizer_move_mode', false);
    _quarantineDestinationUri =
        _readString(prefs, 'quarantine_destination_uri');
    _quarantineDestinationName =
        _readString(prefs, 'quarantine_destination_name');
    _duplicateToleranceMs =
        _readInt(prefs, 'duplicate_scan_tolerance_ms', 2000)
            .clamp(0, 10000)
            .toInt();
    final rawAutoOrganizer = _readString(prefs, 'auto_organizer_v1');
    if (rawAutoOrganizer != null && rawAutoOrganizer.isNotEmpty) {
      try {
        _autoOrganizer = AutoOrganizerSettings.fromJson(
          jsonDecode(rawAutoOrganizer),
        );
      } catch (_) {
        _autoOrganizer = const AutoOrganizerSettings();
      }
    }
    final storedLedgerDestination =
        _readString(prefs, OrganizerLedger.destinationKey);
    _organizerLedger = OrganizerLedger.decode(
      prefs.getStringList(OrganizerLedger.storageKey),
      destination: _organizerDestinationUri,
    );
    if (storedLedgerDestination != _organizerDestinationUri) {
      _organizerLedger.clear();
    }
    final rawPendingMoves = _readString(prefs, PendingMoveEntry.storageKey);
    if (rawPendingMoves != null && rawPendingMoves.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawPendingMoves);
        if (decoded is List) {
          _pendingMoves = decoded
              .map(PendingMoveEntry.fromJson)
              .whereType<PendingMoveEntry>()
              .toList();
        }
      } catch (_) {
        _pendingMoves = <PendingMoveEntry>[];
      }
    }
    if (!_ignoreRulesTouched) {
      final rescued = _rescue?.use('ignore_rules') == true
          ? _rescue!.get('ignore_rules')
          : null;
      _ignoreRules = IgnoreRule.decodeList(
        rescued ?? prefs.get('ignore_rules_v1'),
      );
      if (_libraryRawTracks.isNotEmpty) {
        _applyIgnoreFilters(notify: false);
      }
    }
    _quarantineEntries = QuarantineEntry.decodeList(
      prefs.get(QuarantineEntry.storageKey),
    );
    _mediaOperations = MediaOperation.decodeList(
      prefs.get(MediaOperation.storageKey),
    );
    _resumePlayback = _readBool(prefs, 'resume_playback', false);
    _notifCustomActions = _readBool(prefs, 'notif_custom_actions', true);
    _audioHandler?.setUseCustomActions(_notifCustomActions);
    _speed = _defaultSpeed;

    final savedHistoryValue = prefs.get('history');
    final savedHistory = savedHistoryValue is String ? savedHistoryValue : null;
    if (savedHistory != null && !_historyCleared) {
      final parsed = _parseHistory(savedHistory);
      if (_historyRaw.isEmpty) {
        _historyRaw = parsed;
      } else if (parsed.isNotEmpty) {
        // Поздняя загрузка prefs не должна затирать историю, записанную
        // за время ожидания: сливаем по id+ts и оставляем свежие 300.
        final seen = <String>{
          for (final e in _historyRaw) '${e['id']}:${e['ts']}',
        };
        for (final e in parsed) {
          if (seen.add('${e['id']}:${e['ts']}')) _historyRaw.add(e);
        }
        _historyRaw.sort(
          (a, b) => (b['ts'] ?? 0).compareTo(a['ts'] ?? 0),
        );
        if (_historyRaw.length > 300) {
          _historyRaw = _historyRaw.sublist(0, 300);
        }
      }
      _playCountsCache = null;
      _invalidateDerivedCaches();
    }
    _historyLoaded = true;

    final savedNotNow = _readString(prefs, 'not_now');
    if (savedNotNow != null) {
      try {
        _notNowRaw = (jsonDecode(savedNotNow) as List)
            .whereType<Map>()
            .map((e) => e.cast<String, int>())
            .toList();
      } catch (_) {
        _notNowRaw = [];
      }
    }

    final savedContext = _readString(prefs, 'listening_context');
    if (savedContext != null && savedContext.isNotEmpty) {
      final names = savedContext.split(',');
      final parsed = names
          .map(
            (n) => ListeningContext.values.firstWhere(
              (c) => c.name == n,
              orElse: () => ListeningContext.balanced,
            ),
          )
          .toSet();
      _activeContexts = parsed.isEmpty ? {ListeningContext.balanced} : parsed;
    }

    final savedWeights = _readString(prefs, 'category_weights');
    if (savedWeights != null) {
      try {
        final raw = jsonDecode(savedWeights) as Map;
        raw.forEach((k, v) {
          final ctx = ListeningContext.values.firstWhere(
            (c) => c.name == k,
            orElse: () => ListeningContext.balanced,
          );
          final w = (v as num).toDouble();
          if (w >= 0.5 && w <= 2.5) _categoryWeights[ctx] = w;
        });
      } catch (_) {}
    }

    final savedManual = _readString(prefs, 'manual_categories');
    if (savedManual != null) {
      try {
        final raw = jsonDecode(savedManual) as Map;
        raw.forEach((k, v) {
          final id = int.tryParse(k.toString());
          if (id == null) return;
          final list = (v as List)
              .map(
                (e) => ListeningContext.values.firstWhere(
                  (c) => c.name == e,
                  orElse: () => ListeningContext.balanced,
                ),
              )
              .toSet();
          if (list.isNotEmpty) _manualCategories[id] = list;
        });
      } catch (_) {
        _manualCategories = {};
      }
    }

    final savedGenre = _readString(prefs, 'genre_cache');
    if (savedGenre != null) {
      try {
        final raw = jsonDecode(savedGenre) as Map;
        raw.forEach((k, v) {
          final id = int.tryParse(k.toString());
          if (id != null) _genreCache[id] = v.toString();
        });
      } catch (_) {}
    }

    final savedManualGenre = _readString(prefs, 'manual_genre');
    if (savedManualGenre != null) {
      try {
        final raw = jsonDecode(savedManualGenre) as Map;
        raw.forEach((k, v) {
          final id = int.tryParse(k.toString());
          final g = v.toString().trim();
          if (id != null && g.isNotEmpty) _manualGenre[id] = g;
        });
      } catch (_) {}
    }

    final savedSkips = _readString(prefs, 'skip_counts');
    if (savedSkips != null) {
      try {
        final raw = jsonDecode(savedSkips) as Map;
        raw.forEach((k, v) {
          final id = int.tryParse(k.toString());
          if (id != null) {
            _skipCount[id] = v as int;
          }
        });
      } catch (_) {
        _skipCount = {};
      }
    }

    _deepCuts = _readBool(prefs, 'dj_deep_cuts', false);
    // F4/F3: настройки таймера сна и громкость.
    _sleepFadeOut = _readBool(prefs, 'sleep_fade', true);
    _sleepUntilTrackEnd = _readBool(prefs, 'sleep_until_end', false);
    _volume = _readDouble(prefs, 'volume', 1.0).clamp(0.0, 1.0);
    _autoBalance = _readBool(prefs, 'auto_balance', false);
    final savedFix = _readString(prefs, 'balance_fix');
    if (savedFix != null) {
      try {
        final raw = jsonDecode(savedFix) as Map;
        raw.forEach((k, v) {
          final id = int.tryParse(k.toString());
          final fix = (v as num?)?.toDouble();
          if (id != null && fix != null) {
            _trackFix[id] = fix.clamp(0.5, 1.6);
          }
        });
      } catch (_) {
        _trackFix.clear();
      }
    }
    final savedDiscovery = _readString(prefs, 'dj_discovery');
    if (savedDiscovery != null) {
      _discoveryLevel = DiscoveryLevel.values.firstWhere(
        (d) => d.name == savedDiscovery,
        orElse: () => DiscoveryLevel.balanced,
      );
    }

    final savedBookmarks = _readString(prefs, 'bookmarks');
    if (savedBookmarks != null) {
      try {
        final raw = jsonDecode(savedBookmarks) as Map;
        raw.forEach((k, v) {
          final id = int.tryParse(k.toString());
          if (id != null) {
            _bookmarks[id] = (v as List).cast<int>();
          }
        });
      } catch (_) {
        _bookmarks = {};
      }
    }

    final savedSnapshots = _readString(prefs, 'queue_snapshots');
    if (savedSnapshots != null) {
      try {
        _queueSnapshots = (jsonDecode(savedSnapshots) as List)
            .whereType<Map>()
            .map((e) => QueueSnapshot.fromJson(e.cast<String, dynamic>()))
            .toList();
      } catch (_) {
        _queueSnapshots = [];
      }
    }

    final rescue = _rescue;
    final rescueSort = rescue?.use('sort_order') ?? false;
    final savedSortValue =
        rescueSort ? rescue!.get('sort_order') : prefs.get('sort_order');
    if (!_sortTouched && savedSortValue is String) {
      final migrated =
          savedSortValue == 'dateAdded' ? 'dateAddedNew' : savedSortValue;
      _sortOrder = SortOrder.values.firstWhere(
        (s) => s.name == migrated,
        orElse: () => SortOrder.title,
      );
    }
    if (_sortTouched || rescueSort) {
      unawaited(_prefsStore.setString('sort_order', _sortOrder.name));
    }

    final rescueRepeat = rescue?.use('repeat_mode') ?? false;
    final savedRepeatValue =
        rescueRepeat ? rescue!.get('repeat_mode') : prefs.get('repeat_mode');
    if (!_repeatTouched && savedRepeatValue is String) {
      _repeatMode = PlayerRepeatMode.values.firstWhere(
        (m) => m.name == savedRepeatValue,
        orElse: () => PlayerRepeatMode.off,
      );
    }
    if (rescueRepeat) {
      unawaited(_prefsStore.setString('repeat_mode', _repeatMode.name));
    }
    if (!_shuffleTouched) {
      final useRescue = rescue?.use('shuffle_mode') ?? false;
      final saved = useRescue ? rescue!.get('shuffle_mode') : null;
      _shuffleMode = useRescue
          ? saved is bool && saved
          : _readBool(prefs, 'shuffle_mode', false);
      if (useRescue) {
        unawaited(_prefsStore.setBool('shuffle_mode', _shuffleMode));
      }
    }
    if (!_xBoostTouched) {
      final useRescue = rescue?.use('x_boost') ?? false;
      final saved = useRescue ? rescue!.get('x_boost') : null;
      _xBoost = useRescue
          ? saved is bool && saved
          : _readBool(prefs, 'x_boost', false);
      if (useRescue) {
        unawaited(_prefsStore.setBool('x_boost', _xBoost));
      }
    }

    final savedEqValue = _readString(prefs, 'eq_preset');
    if (savedEqValue != null) {
      _equalizerPreset = savedEqValue;
    }
    _equalizerEnabled = _readBool(prefs, 'eq_enabled', true);
    _offlineMetadataOnly = _readBool(prefs, 'offline_metadata_only', false);
    final savedNegGenres = _readString(prefs, 'genre_negative_cache');
    if (savedNegGenres != null) {
      try {
        final decoded = jsonDecode(savedNegGenres);
        if (decoded is List) {
          _genreNegativeCache
            ..clear()
            ..addAll(decoded.whereType<num>().map((e) => e.toInt()));
        }
      } catch (_) {}
    }
    final savedCustomEq = _readString(prefs, 'eq_custom_gains');
    if (savedCustomEq != null) {
      try {
        final decoded = jsonDecode(savedCustomEq);
        if (decoded is List && decoded.isNotEmpty) {
          _customEqGains = List<double>.generate(
            10,
            (i) => i < decoded.length && decoded[i] is num
                ? (decoded[i] as num).toDouble().clamp(-12.0, 12.0)
                : 0.0,
          );
        }
      } catch (_) {}
    }

    // Поздняя загрузка prefs: библиотека уже могла быть отсортирована
    // дефолтным порядком — пересортировываем и сбрасываем все кеши.
    if (_allTracks.isNotEmpty) {
      _allTracks = sortTracks(_allTracks, _sortOrder);
      _invalidateFolderCache();
      _invalidateCategoryCache();
    }

    _audioHandler?.setShuffleState(_shuffleMode);
    _audioHandler?.setRepeatState(_repeatMode.index);
    if (_xBoost) _applyLoudness();

    try {
      await _audioPlayer.setSpeed(_speed).timeout(const Duration(seconds: 2));
    } catch (_) {}
    _notify('_loadSettings');
  }

  List<Map<String, int>> _parseHistory(String raw) {
    final result = <Map<String, int>>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return result;
      for (final item in decoded) {
        if (item is! Map) continue;
        final id = item['id'];
        final ts = item['ts'];
        if (id is int && ts is int) {
          result.add({'id': id, 'ts': ts});
        }
      }
    } catch (e) {
      DebugLog.log('history parse failed', e);
    }
    return result;
  }

  Future<void> _loadPlaylists() async {
    final prefs = _prefs;
    if (prefs == null) return;
    final rawValue = prefs.get('playlists');
    final raw = rawValue is String ? rawValue : null;
    final hadLocal = _playlists.isNotEmpty;
    if (raw == null) {
      _playlistsLoaded = true;
      if (hadLocal) {
        _playlistsDirty = true;
        await _savePlaylists();
      }
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final list = <CustomPlaylist>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        try {
          list.add(CustomPlaylist.fromJson(Map<String, dynamic>.from(item)));
        } catch (e) {
          DebugLog.log('playlist item parse failed', e);
        }
      }
      if (_playlists.isEmpty) {
        _playlists = list;
      } else {
        // Поздняя загрузка prefs: не теряем плейлисты, созданные в ожидании.
        final byId = {for (final p in _playlists) p.id: p};
        for (final p in list) {
          byId.putIfAbsent(p.id, () => p);
        }
        _playlists = byId.values.toList();
      }
      _playlistTracksCache.clear();
      _playlistsLoaded = true;
      if (hadLocal || _playlistsDirty) {
        _playlistsDirty = true;
        await _savePlaylists();
      }
      _notify('_loadPlaylists');
    } catch (e) {
      DebugLog.log('playlists parse failed', e);
    }
  }

  Future<void> _savePlaylists() async {
    _invalidateDerivedCaches();
    _playlistsDirty = true;
    final prefs = _prefs;
    if (prefs == null || !_playlistsLoaded) return;
    await _prefsStore.setString(
      'playlists',
      jsonEncode(_playlists.map((p) => p.toJson()).toList()),
    );
    _playlistsDirty = false;
  }

  Future<String?> createPlaylist(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    // B15: идемпотентность — плейлисты с дублирующимися именами запрещены.
    // Возвращаем id существующего, чтобы вызывающий добавил треки туда.
    for (final p in _playlists) {
      if (p.name.toLowerCase() == trimmed.toLowerCase()) return p.id;
    }
    final id = 'pl_${DateTime.now().millisecondsSinceEpoch}';
    _playlistTracksCache.clear();
    _playlists.add(
      CustomPlaylist(
        id: id,
        name: trimmed,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await _savePlaylists();
    _notifyMediaBrowseChanged();
    _notify('createPlaylist');
    return id;
  }

  Future<void> deletePlaylist(String id) async {
    _playlistTracksCache.remove(id);
    _playlists.removeWhere((p) => p.id == id);
    await _savePlaylists();
    _notifyMediaBrowseChanged();
    _notify('deletePlaylist');
  }

  Future<void> renamePlaylist(String id, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    final index = _playlists.indexWhere((p) => p.id == id);
    if (index < 0) return;
    _playlists[index] = _playlists[index].copyWith(name: trimmed);
    await _savePlaylists();
    _notifyMediaBrowseChanged();
    _notify('renamePlaylist');
  }

  /// Создать плейлист с именем и сразу добавить треки (вариант A):
  /// возвращает id (дедуп имён — B15), пустые треки игнорируются.
  Future<String?> createPlaylistWithTracks(
    String name,
    List<AudioTrack> tracks,
  ) async {
    final id = await createPlaylist(name);
    if (id == null) return null;
    final index = _playlists.indexWhere((p) => p.id == id);
    if (index < 0) return null;
    final seen = _playlists[index].trackIds.toSet();
    final merged = List<int>.of(_playlists[index].trackIds);
    for (final t in tracks) {
      if (seen.add(t.id)) merged.add(t.id);
    }
    _playlists[index] = _playlists[index].copyWith(trackIds: merged);
    await _savePlaylists();
    _notify('createPlaylistWithTracks');
    return id;
  }

  /// Пакетное добавление: одна запись в prefs и один notify на весь набор.
  /// Возвращает количество реально добавленных треков (дубли игнорируются).
  Future<int> addTracksToPlaylist(
    String playlistId,
    Iterable<AudioTrack> tracks,
  ) async {
    final index = _playlists.indexWhere((p) => p.id == playlistId);
    if (index < 0) return 0;
    final seen = _playlists[index].trackIds.toSet();
    final merged = List<int>.of(_playlists[index].trackIds);
    var added = 0;
    for (final track in tracks) {
      if (seen.add(track.id)) {
        merged.add(track.id);
        added++;
      }
    }
    if (added == 0) return 0;
    _playlists[index] = _playlists[index].copyWith(trackIds: merged);
    _playlistTracksCache.remove(playlistId);
    await _savePlaylists();
    _notifyMediaBrowseChanged();
    _notify('addTracksToPlaylist');
    return added;
  }

  Future<void> addToPlaylist(String playlistId, AudioTrack track) async {
    await addTracksToPlaylist(playlistId, [track]);
  }

  Future<void> removeFromPlaylist(String playlistId, int trackId) async {
    final index = _playlists.indexWhere((p) => p.id == playlistId);
    if (index < 0) return;
    _playlists[index] = _playlists[index].copyWith(
      trackIds: _playlists[index].trackIds.where((t) => t != trackId).toList(),
    );
    _playlistTracksCache.remove(playlistId);
    await _savePlaylists();
    _notifyMediaBrowseChanged();
    _notify('removeFromPlaylist');
  }

  List<AudioTrack> tracksOfPlaylist(CustomPlaylist playlist) {
    final cached = _playlistTracksCache[playlist.id];
    if (cached != null) return cached;
    // id -> трек за один проход вместо indexWhere на каждый id.
    final byId = <int, AudioTrack>{for (final t in _allTracks) t.id: t};
    final tracks = <AudioTrack>[];
    for (final id in playlist.trackIds) {
      final t = byId[id];
      if (t != null) tracks.add(t);
    }
    _playlistTracksCache[playlist.id] = tracks;
    return tracks;
  }

  Future<void> setDefaultSpeed(double speed) async {
    _defaultSpeed = speed;
    _speed = speed;
    await _prefsStore.setDouble('default_speed', speed);
    await _audioPlayer.setSpeed(speed);
    _notify('setDefaultSpeed');
  }

  Future<void> setHideUnknownArtist(bool value) async {
    _hideUnknownArtist = value;
    _invalidateFolderCache();
    _invalidateCategoryCache();
    await _prefsStore.setBool('hide_unknown', value);
    _notify('setHideUnknownArtist');
  }

  Future<void> setOfflineMetadataOnly(bool value) async {
    if (_offlineMetadataOnly == value) return;
    _offlineMetadataOnly = value;
    await _prefsStore.setBool('offline_metadata_only', value);
    _notify('setOfflineMetadataOnly');
  }

  Future<void> setResumePlayback(bool value) async {
    _resumePlayback = value;
    await _prefsStore.setBool('resume_playback', value);
    if (value) {
      // Включили «продолжить слушать» — сразу фиксируем текущую очередь,
      // иначе снимок появился бы только со следующей сменой очереди.
      _persistQueueSnapshot();
      _maybePersistPosition();
    }
    _notify('setResumePlayback');
  }

  /// ФИКС (перф): раньше здесь каждые 5 секунд сериализовался ВЕСЬ список
  /// id очереди (на 6k+ треков — заметная работа на UI-изоляте и лишние
  /// записи на диск). Теперь список пишется только при реальной смене
  /// очереди (_persistQueueSnapshot), а тут — лишь три скалярных значения.
  void _maybePersistPosition() {
    if (!_resumePlayback) return;
    // Не сохраняем позицию радио как «продолжить слушать».
    if (isLiveStream) return;
    final now = DateTime.now();
    if (now.difference(_lastPersist).inSeconds < 5) return;
    _lastPersist = now;
    final prefs = _prefs;
    if (prefs == null) return;
    // D1: храним и индекс, и id трека — при изменении библиотеки
    // «продолжить» ищет трек по id, а не смещается на чужой индекс.
    _prefsStore.setInt('last_index', _currentIndex);
    final t = currentTrack;
    _prefsStore.setInt('last_track_id', t?.id ?? -1);
    _prefsStore.setInt('last_position_ms', _position.inMilliseconds);
  }

  /// Снимок очереди для «продолжить слушать». Вызывать только при реальной
  /// смене состава очереди (старт воспроизведения, пересборка, радио-догрузка).
  void _persistQueueSnapshot() {
    if (!_resumePlayback) return;
    // Радио-поток не должен затирать сохранённую очередь локальной музыки:
    // после перезапуска его отрицательный id всё равно не восстановить.
    if (_playlist.isNotEmpty && _playlist.first.isLive) return;
    _prefsStore.setStringList(
      'last_playlist_ids',
      _playlist.map((t) => t.id.toString()).toList(),
    );
  }

  Future<void> _maybeResume({bool allowReplace = false}) async {
    if (!_resumePlayback) return;
    if (_playlist.isNotEmpty && !allowReplace) return;
    final prefs = _prefs;
    if (prefs == null) return;

    final ids = prefs.getStringList('last_playlist_ids');
    final savedIndex = prefs.getInt('last_index') ?? -1;
    final trackId = prefs.getInt('last_track_id') ?? -1;
    final positionMs = prefs.getInt('last_position_ms') ?? 0;
    if (ids == null || ids.isEmpty) return;

    final tracks = <AudioTrack>[];
    final byId = _tracksById;
    for (final idStr in ids) {
      final id = int.tryParse(idStr);
      if (id == null) continue;
      final t = byId[id];
      if (t != null) tracks.add(t);
    }
    if (tracks.isEmpty) return;

    // D1: предпочитаем трек по id — индекс мог «съехать» после изменения
    // библиотеки. Если id не найден — фолбэк на сохранённый индекс.
    var index = -1;
    if (trackId >= 0) {
      index = tracks.indexWhere((t) => t.id == trackId);
    }
    if (index < 0) index = savedIndex;
    if (index < 0 || index >= tracks.length) return;

    _playlist = tracks;
    _finishIgnoredTrackId = null;
    _switchingSource = true;
    try {
      await _buildNativeSlice(index, force: true);
      _currentIndex = index;
      _lastEventIndex = index;
      final knownMs = tracks[index].duration;
      if (knownMs > 0) {
        _duration = Duration(milliseconds: knownMs);
      }
      await _audioPlayer.seek(
        Duration(milliseconds: positionMs),
        index: index - _nativeOffset,
      );
    } finally {
      _switchingSource = false;
    }
    _syncAudioHandlerQueue();
    _notify('_maybeResume');
  }

  bool get hasLibrary => _allTracks.isNotEmpty;

  List<AudioTrack>? _visibleCache;

  List<AudioTrack> get visibleTracks {
    final cached = _visibleCache;
    if (cached != null) return cached;
    final result = !_hideUnknownArtist
        ? _allTracks
        : _allTracks
            .where((t) => t.artist.toLowerCase() != 'unknown artist')
            .toList();
    _visibleCache = result;
    return result;
  }

  Future<void> _loadFavorites() async {
    final prefs = _prefs;
    if (prefs == null) return;
    final rescue = _rescue;
    final useRescue = rescue?.use('favorite_ids') ?? false;
    final raw =
        useRescue ? rescue!.get('favorite_ids') : prefs.get('favorite_ids');
    final rawKeys = rescue?.use('favorite_keys') == true
        ? rescue!.get('favorite_keys')
        : prefs.get('favorite_keys');
    if (useRescue && !_favoritesLoaded) _favoriteIds.clear();
    if (rawKeys is List) {
      _favoriteKeys
        ..clear()
        ..addAll(_stringValues(rawKeys));
      _favoriteKeysAuthoritative = true;
    }
    if (raw is List) {
      // Битые записи раньше превращались в id=0 и «призрачно» попадали
      // в избранное — теперь непарсящиеся значения просто пропускаются.
      for (final value in raw) {
        final id = value is int ? value : int.tryParse(value.toString());
        if (id != null) _favoriteIds.add(id);
      }
    }
    // Действия, сделанные до загрузки prefs, применяем поверх сохранённых.
    for (final op in _pendingFavoriteOps) {
      if (op.favorite) {
        _favoriteIds.add(op.id);
        if (op.key != null) _favoriteKeys.add(op.key!);
      } else {
        _favoriteIds.remove(op.id);
        if (op.key != null) _favoriteKeys.remove(op.key);
      }
    }
    final hadPending = _pendingFavoriteOps.isNotEmpty;
    _pendingFavoriteOps.clear();
    _favoritesLoaded = true;
    _favoritesDirty = _favoritesDirty || hadPending || useRescue;
    if (_allTracks.isNotEmpty) _reconcileFavoriteMembership();
    _invalidateDerivedCaches();
    _refreshTrackFavoriteFlags();
    _notifyMediaBrowseChanged();
    _notify('_loadFavorites');
    if (_favoritesDirty) await _saveFavorites();
  }

  Future<void> _saveFavorites() async {
    if (!_favoritesLoaded) {
      _favoritesDirty = true;
      return;
    }
    final ids = _favoriteIds.map((id) => id.toString()).toList();
    final keys = _favoriteKeys.toList()..sort();
    var persisted = false;
    final prefs = _prefs;
    if (prefs != null) {
      try {
        persisted = await _prefsStore.setStringList('favorite_ids', ids);
        if (_favoriteLibraryReconciled || _favoriteKeysAuthoritative) {
          persisted = await _prefsStore.setStringList('favorite_keys', keys) &&
              persisted;
        }
      } catch (e, st) {
        DebugLog.log('favorites save failed', e, st);
      }
    }
    _rescue?.set('favorite_ids', ids);
    if (_favoriteLibraryReconciled || _favoriteKeysAuthoritative) {
      _rescue?.set('favorite_keys', keys);
    }
    _favoritesDirty = !persisted;
  }

  void _reconcileFavoriteMembership() {
    final result = reconcileFavorites(
      tracks: _allTracks,
      legacyIds: _favoriteIds,
      stableKeys: _favoriteKeys,
      keysAreAuthoritative: _favoriteKeysAuthoritative,
    );
    final changed = !_favoriteKeysAuthoritative ||
        !_setEquals(_favoriteIds, result.ids) ||
        !_setEquals(_favoriteKeys, result.keys);
    _allTracks = result.tracks;
    _favoriteIds
      ..clear()
      ..addAll(result.ids);
    _favoriteKeys
      ..clear()
      ..addAll(result.keys);
    _favoriteKeysAuthoritative = true;
    _favoriteLibraryReconciled = true;
    _playlist = _playlist
        .map((track) => track.copyWith(isFavorite: isFavorite(track.id)))
        .toList();
    if (_originalPlaylist.isNotEmpty) {
      _originalPlaylist = _originalPlaylist
          .map((track) => track.copyWith(isFavorite: isFavorite(track.id)))
          .toList();
    }
    final current = currentTrack;
    if (current != null) {
      _audioHandler?.setFavoriteState(isFavorite(current.id));
    }
    if (changed) {
      _favoritesDirty = true;
    }
  }

  bool _setEquals<T>(Set<T> a, Set<T> b) =>
      a.length == b.length && a.containsAll(b);

  void toggleFavorite(AudioTrack track) {
    // У радио своё избранное в RadioScreen; отрицательный id потока не
    // должен попадать в избранное локальной библиотеки.
    if (track.isLive) return;
    final favorite = !isFavorite(track.id);
    final key = favoriteKeyForTrack(track);
    if (favorite) {
      _favoriteIds.add(track.id);
      _favoriteKeys.add(key);
    } else {
      _favoriteIds.removeWhere((f) => f == track.id);
      _favoriteKeys.remove(key);
    }
    if (_favoritesLoaded) {
      unawaited(_saveFavorites());
    } else {
      _pendingFavoriteOps.add((id: track.id, key: key, favorite: favorite));
      _favoritesDirty = true;
    }
    _invalidateDerivedCaches();
    _refreshTrackFavoriteFlags();
    _audioHandler?.setFavoriteState(isFavorite(track.id));
    _notifyMediaBrowseChanged();
    _notify('toggleFavorite');
    WidgetService.playerChanged(this);
  }

  void toggleFavoriteCurrent() {
    // Раньше здесь был push в виджет ДО переключения избранного — виджет
    // успевал показать устаревшее состояние; toggleFavorite() пушит сам.
    final track = currentTrack;
    if (track == null) return;
    toggleFavorite(track);
  }

  void _refreshTrackFavoriteFlags() {
    _invalidateFolderCache();
    _allTracks = _allTracks
        .map((t) => t.copyWith(isFavorite: isFavorite(t.id)))
        .toList();
    _playlist =
        _playlist.map((t) => t.copyWith(isFavorite: isFavorite(t.id))).toList();
    if (_originalPlaylist.isNotEmpty) {
      _originalPlaylist = _originalPlaylist
          .map((t) => t.copyWith(isFavorite: isFavorite(t.id)))
          .toList();
    }
  }

  List<AudioTrack> get favoriteTracks {
    final cached = _favoriteCache;
    if (cached != null) return cached;
    final fav = visibleTracks.where((t) => isFavorite(t.id)).toList();
    final result = sortTracks(fav, _sortOrder);
    _favoriteCache = result;
    return result;
  }

  /// Недавно добавленные (по дате добавления)
  List<AudioTrack>? _smartAddedCache;
  List<AudioTrack>? _smartPlayedCache;
  List<AudioTrack>? _smartMostCache;

  void _invalidateSmartCaches() {
    _smartAddedCache = null;
    _smartPlayedCache = null;
    _smartMostCache = null;
  }

  List<AudioTrack> get smartRecentlyAdded {
    final cached = _smartAddedCache;
    if (cached != null) return cached;
    final list = List<AudioTrack>.from(visibleTracks);
    list.sort((a, b) => (b.dateAdded ?? 0).compareTo(a.dateAdded ?? 0));
    final result = list.take(40).toList();
    _smartAddedCache = result;
    return result;
  }

  /// Недавно прослушанные (до 66 уникальных треков из истории в порядке воспроизведения)
  List<AudioTrack> get smartRecentlyPlayed {
    final cached = _smartPlayedCache;
    if (cached != null) return cached;
    final byId = <int, AudioTrack>{for (final t in visibleTracks) t.id: t};
    final ids = <int>{};
    final list = <AudioTrack>[];
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id == null) continue;
      if (ids.contains(id)) continue;
      final t = byId[id];
      if (t == null) continue;
      ids.add(id);
      list.add(t);
      if (list.length >= 66) break;
    }
    _smartPlayedCache = list;
    return list;
  }

  /// Часто прослушиваемые (по числу воспроизведений в истории)
  List<AudioTrack> get smartMostPlayed {
    final cached = _smartMostCache;
    if (cached != null) return cached;
    final byId = <int, AudioTrack>{for (final t in visibleTracks) t.id: t};
    final counts = <int, int>{};
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id == null) continue;
      counts[id] = (counts[id] ?? 0) + 1;
    }
    final sortedIds = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));

    final list = <AudioTrack>[];
    for (final id in sortedIds) {
      final t = byId[id];
      if (t == null) continue;
      list.add(t);
      if (list.length >= 40) break;
    }
    _smartMostCache = list;
    return list;
  }

  List<({AudioTrack track, DateTime time})> get historyEntries {
    final cached = _historyEntriesCache;
    if (cached != null) return cached;
    final result = <({AudioTrack track, DateTime time})>[];
    if (_historyRaw.isEmpty) {
      _historyEntriesCache = result;
      return result;
    }
    final byId = <int, AudioTrack>{for (final t in _allTracks) t.id: t};
    for (final e in _historyRaw) {
      final id = e['id'];
      final ts = e['ts'];
      if (id == null || ts == null) continue;
      final t = byId[id];
      if (t == null) continue;
      result.add((
        track: t,
        time: DateTime.fromMillisecondsSinceEpoch(ts),
      ));
    }
    _historyEntriesCache = result;
    return result;
  }

  void _recordHistory(AudioTrack track) {
    _historyRaw.insert(0, {
      'id': track.id,
      'ts': DateTime.now().millisecondsSinceEpoch,
    });
    if (_historyRaw.length > 300) {
      _historyRaw.removeRange(300, _historyRaw.length);
    }
    _persistHistory();
    _playCountsCache = null;
    _invalidateDerivedCaches();
    _invalidateSmartCaches();
  }

  void _persistHistory() {
    _historyDirty = true;
    final prefs = _prefs;
    if (prefs == null || !_historyLoaded) return;
    final payload = jsonEncode(_historyRaw);
    unawaited(
      _prefsStore.setString('history', payload).then((_) {
        _historyDirty = false;
      }).catchError((Object e, StackTrace st) {
        DebugLog.log('history save failed', e, st);
      }),
    );
  }

  Map<int, int>? _playCountsCache;

  /// id трека -> число воспроизведений (кешируется, сбрасывается записью истории).
  Map<int, int> get playCounts {
    final cached = _playCountsCache;
    if (cached != null) return cached;
    final map = <int, int>{};
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id == null) continue;
      map[id] = (map[id] ?? 0) + 1;
    }
    _playCountsCache = map;
    return map;
  }

  Future<void> clearHistory() async {
    _historyRaw = [];
    _historyCleared = true;
    _historyDirty = true;
    _playCountsCache = null;
    _invalidateDerivedCaches();
    _invalidateSmartCaches();
    final prefs = _prefs;
    if (prefs != null) {
      await _prefsStore.remove('history');
      _historyDirty = false;
      if (_stateLoaded) _historyCleared = false;
    }
    _notifyMediaBrowseChanged();
    _notify('clearHistory');
  }

  // ─── "Не хочу сейчас" ──────────────────────────────────────────────
  static const int _notNowExpiryMs = 7 * 24 * 3600 * 1000;

  List<AudioTrack> get notNowTracks {
    _expireNotNow();
    final cached = _notNowCache;
    if (cached != null) return cached;
    final byId = <int, AudioTrack>{for (final t in _allTracks) t.id: t};
    final result = <AudioTrack>[];
    for (final e in _notNowRaw) {
      final id = e['id'];
      if (id == null) continue;
      final t = byId[id];
      if (t == null) continue;
      result.add(t);
    }
    _notNowCache = result;
    return result;
  }

  bool isNotNow(int id) => _notNowIds.contains(id);

  Set<int> get _notNowIds {
    final cached = _notNowIdsCache;
    if (cached != null) return cached;
    final ids = <int>{
      for (final e in _notNowRaw)
        if (e['id'] != null) e['id']!,
    };
    _notNowIdsCache = ids;
    return ids;
  }

  void _expireNotNow() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final before = _notNowRaw.length;
    _notNowRaw.removeWhere((e) => (now - (e['ts'] ?? 0)) > _notNowExpiryMs);
    if (_notNowRaw.length != before) {
      _notNowCache = null;
      _notNowIdsCache = null;
      _prefsStore.setString('not_now', jsonEncode(_notNowRaw));
    }
  }

  void toggleNotNow(AudioTrack track) {
    _expireNotNow();
    final index = _notNowRaw.indexWhere((e) => e['id'] == track.id);
    if (index >= 0) {
      _notNowRaw.removeAt(index);
    } else {
      _notNowRaw.insert(0, {
        'id': track.id,
        'ts': DateTime.now().millisecondsSinceEpoch,
      });
      if (_notNowRaw.length > 200) {
        _notNowRaw.removeRange(200, _notNowRaw.length);
      }
    }
    _notNowCache = null;
    _notNowIdsCache = null;
    _prefsStore.setString('not_now', jsonEncode(_notNowRaw));
    _invalidateDerivedCaches();
    _notify('toggleNotNow');
  }

  // ─── Listening Context ─────────────────────────────────────────────
  Set<ListeningContext> get activeContexts => Set.unmodifiable(_activeContexts);

  bool isContextActive(ListeningContext c) => _activeContexts.contains(c);

  void toggleContext(ListeningContext value) {
    if (value == ListeningContext.balanced) {
      _activeContexts = {ListeningContext.balanced};
    } else {
      _activeContexts.remove(ListeningContext.balanced);
      if (!_activeContexts.remove(value)) {
        _activeContexts.add(value);
      }
      if (_activeContexts.isEmpty) {
        _activeContexts.add(ListeningContext.balanced);
      }
    }
    _prefsStore.setString(
      'listening_context',
      _activeContexts.map((e) => e.name).join(','),
    );
    _notify('toggleContext');
  }

  // ─── Category Weights & Manual Overrides ─────────────────────────────
  Map<ListeningContext, double> get categoryWeights =>
      Map.unmodifiable(_categoryWeights);

  double categoryWeight(ListeningContext c) => _categoryWeights[c] ?? 1.0;

  void setCategoryWeight(ListeningContext c, double w) {
    final clamped = w.clamp(0.5, 2.5).toDouble();
    _categoryWeights[c] = clamped;
    _prefsStore.setString(
      'category_weights',
      jsonEncode(_categoryWeights.map((k, v) => MapEntry(k.name, v))),
    );
    _notify('setCategoryWeight');
  }

  void _invalidateCategoryCache() {
    _dataEpoch++; // ручные категории/жанры меняют данные вкладок
    _categoryCache.clear();
    _categoryTracksCache.clear();
    _primaryGenreCache.clear();
    _genreCachedCount = -1;
  }

  Set<ListeningContext> categoriesForTrack(AudioTrack track) {
    final manual = _manualCategories[track.id];
    if (manual != null && manual.isNotEmpty) return Set.unmodifiable(manual);
    final cached = _categoryCache[track.id];
    if (cached != null) return Set.unmodifiable(cached);
    final inferred = _inferCategories(track);
    _categoryCache[track.id] = inferred;
    return Set.unmodifiable(inferred);
  }

  bool isManualCategory(int trackId) => _manualCategories.containsKey(trackId);

  void toggleManualCategory(int trackId, ListeningContext ctx) {
    final set = _manualCategories[trackId] ?? <ListeningContext>{};
    if (set.contains(ctx)) {
      set.remove(ctx);
      if (set.isEmpty) {
        _manualCategories.remove(trackId);
      } else {
        _manualCategories[trackId] = set;
      }
    } else {
      // balanced is exclusive
      if (ctx == ListeningContext.balanced) {
        _manualCategories[trackId] = {ListeningContext.balanced};
      } else {
        set.remove(ListeningContext.balanced);
        set.add(ctx);
        _manualCategories[trackId] = set;
      }
    }
    _persistManualCategories();
    _invalidateCategoryCache();
    _notify('toggleManualCategory');
  }

  void clearManualCategory(int trackId) {
    if (_manualCategories.remove(trackId) != null) {
      _persistManualCategories();
      _invalidateCategoryCache();
      _notify('clearManualCategory');
    }
  }

  // ─── Жанры (отдельно от категорий) ───────────────────────────────────
  // У трека ОДИН основной жанр: ручной > онлайн > ключевые слова.
  String? genreForTrack(int id) => _genreCache[id];

  String primaryGenre(AudioTrack t) {
    final cached = _primaryGenreCache[t.id];
    if (cached != null) return cached;
    String g;
    final manual = _manualGenre[t.id];
    if (manual != null && manual.isNotEmpty) {
      g = manual;
    } else {
      final online = _genreCache[t.id];
      final norm =
          online == null ? null : GenreTaxonomy.normalizeOnline(online);
      if (norm != null) {
        g = norm;
      } else {
        g = GenreTaxonomy.guessFromText(
          '${t.title} ${t.artist} ${t.album ?? ''}',
        );
      }
    }
    _primaryGenreCache[t.id] = g;
    return g;
  }

  /// Источник жанра: manual / online / auto / none
  String genreSource(AudioTrack t) {
    if (_manualGenre.containsKey(t.id)) return 'manual';
    final online = _genreCache[t.id];
    if (online != null && GenreTaxonomy.normalizeOnline(online) != null) {
      return 'online';
    }
    final guess = GenreTaxonomy.guessFromText(
      '${t.title} ${t.artist} ${t.album ?? ''}',
    );
    return guess == 'Прочее' ? 'none' : 'auto';
  }

  void setManualGenre(int id, String genre) {
    final g = genre.trim();
    if (g.isEmpty || g.length > 32) return;
    _manualGenre[id] = g[0].toUpperCase() + g.substring(1);
    _prefsStore.setString(
      'manual_genre',
      jsonEncode(_manualGenre.map((k, v) => MapEntry('$k', v))),
    );
    _invalidateCategoryCache();
    _invalidateDerivedCaches();
    _notify('setManualGenre');
  }

  void clearManualGenre(int id) {
    if (_manualGenre.remove(id) != null) {
      _prefsStore.setString(
        'manual_genre',
        jsonEncode(_manualGenre.map((k, v) => MapEntry('$k', v))),
      );
      _invalidateCategoryCache();
      _invalidateDerivedCaches();
      _notify('clearManualGenre');
    }
  }

  /// Жанры, встречающиеся в библиотеке, с подсчётом (кэшируется).
  Map<String, int> genreCounts() {
    final cached = _genreCountsCache;
    if (cached != null) return cached;
    final map = <String, int>{};
    for (final t in visibleTracks) {
      final g = primaryGenre(t);
      map[g] = (map[g] ?? 0) + 1;
    }
    final sorted = map.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final result = Map<String, int>.fromEntries(sorted);
    _genreCountsCache = result;
    return result;
  }

  List<AudioTrack> tracksForGenre(String genre) {
    return visibleTracks.where((t) => primaryGenre(t) == genre).toList();
  }

  int get genreProgressCached {
    if (_genreCachedCount >= 0) return _genreCachedCount;
    var n = 0;
    for (final t in visibleTracks) {
      if (_genreCache.containsKey(t.id)) n++;
    }
    _genreCachedCount = n;
    return n;
  }

  int get genreProgressTotal => visibleTracks.length;

  // ─── Genre Cache (фоновая догрузка по названию) ─────────────────────

  Future<String?> fetchGenreForTrack(AudioTrack track) async {
    if (_offlineMetadataOnly) return _genreCache[track.id];
    if (_genreCache.containsKey(track.id)) return _genreCache[track.id];
    if (_genreNegativeCache.contains(track.id)) return null;
    if (_genreFetching.contains(track.id)) return null;
    _genreFetching.add(track.id);
    try {
      final term = Uri.encodeQueryComponent(
        '${track.artist} ${track.title}'.trim(),
      );
      if (term.isEmpty) return null;
      final url = Uri.parse(
        'https://itunes.apple.com/search?term=$term&media=music&limit=1',
      );
      final res = await http.get(url).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map;
        if ((data['resultCount'] as int? ?? 0) > 0) {
          final list = data['results'] as List;
          final genre = (list.first['primaryGenreName'] as String?)?.trim();
          if (genre != null && genre.isNotEmpty) {
            return _storeGenre(track.id, genre);
          }
        }
      }
      // iTunes пуст — фолбэк на MusicBrainz (теги записи, не чаще 1 req/s).
      final mbGenre = await _genreFromMusicBrainz(track);
      if (mbGenre != null) return _storeGenre(track.id, mbGenre);
      _rememberNegativeGenre(track.id);
    } catch (_) {
    } finally {
      _genreFetching.remove(track.id);
    }
    return null;
  }

  void _rememberNegativeGenre(int trackId) {
    if (!_genreNegativeCache.add(trackId)) return;
    if (_genreNegativeCache.length > 2000) {
      _genreNegativeCache.remove(_genreNegativeCache.first);
    }
    _prefsStore.setString(
      'genre_negative_cache',
      jsonEncode(_genreNegativeCache.toList()),
    );
  }

  String? _storeGenre(int trackId, String genre) {
    _genreCache[trackId] = genre;
    _prefsStore.setString(
      'genre_cache',
      jsonEncode(_genreCache.map((k, v) => MapEntry('$k', v))),
    );
    _invalidateCategoryCache();
    _invalidateDerivedCaches();
    _notify('_storeGenre');
    return genre;
  }

  /// MusicBrainz: ищем запись, берём первый тег, маппящийся в таксономию.
  /// Нужен User-Agent, иначе сервер режет запросы.
  Future<String?> _genreFromMusicBrainz(AudioTrack track) async {
    if (_offlineMetadataOnly) return null;
    try {
      final last = _lastMusicBrainzCallAt;
      if (last != null) {
        final elapsedMs = DateTime.now().difference(last).inMilliseconds;
        if (elapsedMs < 1100) {
          await Future<void>.delayed(Duration(milliseconds: 1100 - elapsedMs));
        }
      }
      _lastMusicBrainzCallAt = DateTime.now();
      final q = Uri.encodeQueryComponent(
        'artist:"${track.artist}" AND recording:"${track.title}"',
      );
      final url = Uri.parse(
        'https://musicbrainz.org/ws/2/recording/?query=$q&fmt=json&limit=1',
      );
      final res = await http.get(url, headers: {
        'User-Agent': 'NeonWave/1.0 (local-player)'
      }).timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(res.body) as Map;
      final recordings = data['recordings'] as List?;
      if (recordings == null || recordings.isEmpty) return null;
      final tags = (recordings.first as Map)['tags'] as List?;
      if (tags == null) return null;
      for (final t in tags) {
        final name = ((t as Map)['name'] as String?)?.trim();
        if (name == null || name.isEmpty) continue;
        final norm = GenreTaxonomy.normalizeOnline(name);
        if (norm != null) return norm;
      }
    } catch (_) {}
    return null;
  }

  Future<void> fetchGenresForVisible({
    int batchSize = 12,
    bool force = false,
  }) async {
    if (_offlineMetadataOnly) return;
    if (_genreBatchRunning) return;
    final now = DateTime.now();
    if (!force &&
        _genreBatchLastRun != null &&
        now.difference(_genreBatchLastRun!).inSeconds < 60) {
      return;
    }
    _genreBatchLastRun = now;
    _genreBatchRunning = true;
    try {
      final pending = visibleTracks
          .where(
            (t) =>
                !_genreCache.containsKey(t.id) &&
                !_genreNegativeCache.contains(t.id) &&
                !_genreFetching.contains(t.id),
          )
          .take(batchSize)
          .toList();
      for (final t in pending) {
        await fetchGenreForTrack(t);
        await Future.delayed(const Duration(milliseconds: 400));
      }
    } finally {
      _genreBatchRunning = false;
    }
  }

  void _persistManualCategories() {
    _prefsStore.setString(
      'manual_categories',
      jsonEncode(
        _manualCategories.map(
          (k, v) => MapEntry('$k', v.map((e) => e.name).toList()),
        ),
      ),
    );
  }

  List<AudioTrack> tracksForCategory(ListeningContext ctx) {
    final cached = _categoryTracksCache[ctx];
    if (cached != null) return cached;
    final list = visibleTracks
        .where((t) => categoriesForTrack(t).contains(ctx))
        .toList();
    _categoryTracksCache[ctx] = list;
    return list;
  }

  String categoryCriteria(ListeningContext ctx) {
    switch (ctx) {
      case ListeningContext.energy:
        return 'Ключевые слова: rock, dance, energy, power, beat, electro, synthwave, phonk, bass, hard + короткие треки <3:30';
      case ListeningContext.calm:
        return 'Ключевые слова: calm, chill, relax, ambient, sleep, piano, acoustic, soft, lofi, meditation + длинные треки >5:00';
      case ListeningContext.focus:
        return 'Ключевые слова: focus, study, concentration, instrumental, classical, jazz, chillhop + средняя длительность';
      case ListeningContext.party:
        return 'Ключевые слова: party, club, disco, pop, hit, festival, summer, funk, soul, house, edm';
      case ListeningContext.balanced:
        return 'Сбалансированная подборка — все треки без фильтрации';
    }
  }

  Set<ListeningContext> _inferCategories(AudioTrack track) {
    final title = '${track.title} ${track.artist}'.toLowerCase();
    final genre = (_genreCache[track.id] ?? '').toLowerCase();
    final combined = genre.isNotEmpty ? '$title $genre' : title;
    final dur = track.duration;
    final set = <ListeningContext>{};

    bool has(List<String> kws) => kws.any((k) => combined.contains(k));

    const energyKws = [
      'energy',
      'power',
      'hard',
      'beat',
      'rock',
      'metal',
      'punk',
      'electro',
      'synth',
      'phonk',
      'trap',
      'drill',
      'bass',
      'gym',
      'workout',
      'run',
      'rage',
    ];
    const calmKws = [
      'calm',
      'chill',
      'relax',
      'ambient',
      'sleep',
      'lullaby',
      'piano',
      'acoustic',
      'soft',
      'ballad',
      'lofi',
      'meditation',
      'yoga',
      'spa',
      'rain',
      'nature',
    ];
    const focusKws = [
      'focus',
      'study',
      'concentration',
      'instrumental',
      'classical',
      'jazz',
      'chillhop',
      'reading',
      'work',
      'concentration',
    ];
    const partyKws = [
      'party',
      'club',
      'disco',
      'pop',
      'hit',
      'dance',
      'festival',
      'celebration',
      'summer',
      'vibe',
      'funk',
      'soul',
      'house',
      'edm',
    ];

    if (has(energyKws) || (dur > 0 && dur < 210000 && !has(calmKws))) {
      set.add(ListeningContext.energy);
    }
    if (has(calmKws) || (dur > 300000)) set.add(ListeningContext.calm);
    if (has(focusKws)) set.add(ListeningContext.focus);
    if (has(partyKws)) set.add(ListeningContext.party);

    if (set.isEmpty) set.add(ListeningContext.balanced);
    // Если несколько категорий — оставляем, но balanced не смешиваем
    if (set.length > 1) set.remove(ListeningContext.balanced);
    return set;
  }

  // ─── Skip learning ─────────────────────────────────────────────────
  int skipCountFor(int id) => _skipCount[id] ?? 0;

  void _recordSkip(int id) {
    _skipCount[id] = (_skipCount[id] ?? 0) + 1;
    // D2: кап — счётчики скипов не должны расти бесконечно.
    // При переполнении оставляем только «значимые» (skip > 2).
    if (_skipCount.length > 800) {
      _skipCount.removeWhere((k, v) => v <= 2);
    }
    if (_skipCount.length > 800) {
      final sorted = _skipCount.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      _skipCount = {
        for (final e in sorted.take(500)) e.key: e.value,
      };
    }
    _prefsStore.setString(
      'skip_counts',
      jsonEncode(_skipCount.map((k, v) => MapEntry('$k', v))),
    );
  }

  // ─── DJ Options ────────────────────────────────────────────────────
  bool get deepCuts => _deepCuts;

  void setDeepCuts(bool value) {
    _deepCuts = value;
    _prefsStore.setBool('dj_deep_cuts', value);
    _notify('setDeepCuts');
  }

  DiscoveryLevel get discoveryLevel => _discoveryLevel;

  void setDiscoveryLevel(DiscoveryLevel value) {
    _discoveryLevel = value;
    _prefsStore.setString('dj_discovery', value.name);
    _notify('setDiscoveryLevel');
  }

  // ─── Music Bookmarks (закладки внутри трека) ──────────────────────
  List<int> bookmarksFor(int trackId) {
    final list = _bookmarks[trackId];
    if (list == null) return const [];
    final copy = List<int>.from(list);
    copy.sort();
    return copy;
  }

  void toggleBookmark(int trackId, int positionMs) {
    final list = _bookmarks[trackId] ??= [];
    if (list.contains(positionMs)) {
      list.remove(positionMs);
    } else {
      // D2: закладки не должны расти бессрочно — 30 на трек и 400 треков.
      if (list.length >= 30) {
        list.removeAt(0);
      }
      if (_bookmarks.length >= 400 && !_bookmarks.containsKey(trackId)) {
        _bookmarks.remove(_bookmarks.keys.first);
      }
      list.add(positionMs);
    }
    if (list.isEmpty) {
      _bookmarks.remove(trackId);
    }
    _persistBookmarks();
    _notify('toggleBookmark');
  }

  void removeBookmark(int trackId, int positionMs) {
    final list = _bookmarks[trackId];
    if (list == null) return;
    list.remove(positionMs);
    if (list.isEmpty) {
      _bookmarks.remove(trackId);
    }
    _persistBookmarks();
    _notify('removeBookmark');
  }

  void _persistBookmarks() {
    final map = <String, dynamic>{};
    _bookmarks.forEach((id, list) {
      map[id.toString()] = list;
    });
    _prefsStore.setString('bookmarks', jsonEncode(map));
  }

  List<({AudioTrack track, int positionMs})> get allBookmarks {
    final result = <({AudioTrack track, int positionMs})>[];
    _bookmarks.forEach((id, list) {
      final track = _tracksById[id];
      if (track == null) return;
      for (final ms in list) {
        result.add((track: track, positionMs: ms));
      }
    });
    result.sort((a, b) => b.positionMs - a.positionMs);
    return result;
  }

  // ─── Music DNA ─────────────────────────────────────────────────────
  List<({AudioTrack track, int plays})> topTracks({int limit = 5}) {
    final cached = _topTracksCache[limit];
    if (cached != null) return cached;
    final byId = <int, AudioTrack>{for (final t in _allTracks) t.id: t};
    final counts = <int, int>{};
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id != null) counts[id] = (counts[id] ?? 0) + 1;
    }
    final ranked = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final result = <({AudioTrack track, int plays})>[];
    for (final e in ranked) {
      final t = byId[e.key];
      if (t == null) continue;
      result.add((track: t, plays: e.value));
      if (result.length >= limit) break;
    }
    _topTracksCache[limit] = result;
    return result;
  }

  List<({String artist, int plays})> topArtists({int limit = 5}) {
    final cached = _topArtistsCache[limit];
    if (cached != null) return cached;
    final byId = <int, AudioTrack>{for (final t in _allTracks) t.id: t};
    final counts = <String, int>{};
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id == null) continue;
      final t = byId[id];
      if (t == null) continue;
      counts[t.artist] = (counts[t.artist] ?? 0) + 1;
    }
    final ranked = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final result =
        ranked.take(limit).map((e) => (artist: e.key, plays: e.value)).toList();
    _topArtistsCache[limit] = result;
    return result;
  }

  // ─── Умные автоплейлисты (P1) ─────────────────────────────────────
  // Готовый плейлист «Топ недели»: треки, которые реально слушали за 7 дней,
  // ранжированные по числу прослушиваний за этот период.
  List<AudioTrack> smartTopWeek({int limit = 30}) {
    final cutoff =
        DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch;
    final counts = <int, int>{};
    for (final e in _historyRaw) {
      final ts = e['ts'];
      if (ts is int && ts < cutoff) continue;
      final id = e['id'];
      if (id == null) continue;
      counts[id] = (counts[id] ?? 0) + 1;
    }
    final ranked = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final byId = _tracksById;
    return ranked
        .map((e) => byId[e.key])
        .whereType<AudioTrack>()
        .take(limit)
        .toList();
  }

  // «Свежее»: недавно добавленные в библиотеку, которые почти не слушали
  // (dateAdded есть — сортируем по нему, фильтруем малоигранные).
  List<AudioTrack> smartFresh({int limit = 30}) {
    final played = <int, int>{};
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id == null) continue;
      played[id] = (played[id] ?? 0) + 1;
    }
    final cutoff30d = DateTime.now()
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;
    final candidates = _allTracks.where((t) {
      final da = t.dateAdded;
      if (da == null) return false;
      return da * 1000 >= cutoff30d;
    }).toList();
    candidates.sort((a, b) => (b.dateAdded ?? 0).compareTo(a.dateAdded ?? 0));
    return candidates
        .where((t) => (played[t.id] ?? 0) < 3)
        .take(limit)
        .toList();
  }

  // «Часто пропускаемые»: треки с наибольшим skipCount — можно дать им второй
  // шанс или наоборот скрыть.
  List<AudioTrack> smartSkipped({int limit = 30}) {
    final ranked = _skipCount.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final byId = _tracksById;
    return ranked
        .map((e) => byId[e.key])
        .whereType<AudioTrack>()
        .where((t) => (_skipCount[t.id] ?? 0) > 0)
        .take(limit)
        .toList();
  }

  // «Неизведанное»: самые малоигранные (или ни разу не игранные) треки —
  // находка для Deep Cuts.
  List<AudioTrack> smartDeepCuts({int limit = 30}) {
    final played = <int, int>{};
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id == null) continue;
      played[id] = (played[id] ?? 0) + 1;
    }
    final notPlayed =
        _allTracks.where((t) => !played.containsKey(t.id)).toList();
    notPlayed.shuffle();
    if (notPlayed.length >= limit) return notPlayed.take(limit).toList();
    final little = _allTracks
        .where((t) => (played[t.id] ?? 0) > 0 && (played[t.id] ?? 0) <= 3)
        .toList()
      ..shuffle();
    return [...notPlayed, ...little].take(limit).toList();
  }

  /// Импорт M3U/M3U8: разбирает ссылки/пути, ищет совпадения по имени файла
  /// в локальной библиотеке и создаёт плейлист. Возвращает число найденных
  /// треков (0 — ничего не сопоставилось).
  Future<int> importM3U(String content, {String? name}) async {
    final lines = const LineSplitter()
        .convert(content)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .toList();
    if (lines.isEmpty) return 0;
    // Сначала строим точный индекс по локальному пути, затем — индекс
    // basename. Неоднозначные basename намеренно не выбираем случайно.
    final byPath = <String, AudioTrack>{};
    final byBasename = <String, List<AudioTrack>>{};
    for (final t in _allTracks) {
      final sources = <String>[
        if (t.data != null && t.data!.isNotEmpty) t.data!,
        t.uri,
      ];
      for (final source in sources) {
        final normalized = normalizeM3uPath(source);
        if (normalized.isNotEmpty) {
          byPath.putIfAbsent(normalized, () => t);
        }
      }
      final basename = m3uBasename(t.data ?? t.uri);
      if (basename.isNotEmpty) {
        (byBasename[basename] ??= <AudioTrack>[]).add(t);
      }
    }

    final found = <AudioTrack>[];
    final foundIds = <int>{};
    for (final line in lines) {
      final hit = matchM3uLine(line, byPath, byBasename);
      if (hit != null && foundIds.add(hit.id)) {
        found.add(hit);
      }
    }
    if (found.isEmpty) return 0;
    final plName = (name == null || name.trim().isEmpty)
        ? 'Импорт M3U ${DateTime.now().day}.${DateTime.now().month}'
        : name.trim();
    final id = await createPlaylist(plName);
    if (id == null) return 0;
    return addTracksToPlaylist(id, found);
  }

  /// F1: экспорт в M3U (симметрично [importM3U]) — очередь или плейлист.
  /// Строку кладём в буфер обмена на стороне UI.
  String exportM3U(List<AudioTrack> tracks, {String? name}) {
    final buffer = StringBuffer('#EXTM3U\n');
    if (name != null && name.trim().isNotEmpty) {
      buffer.write('#PLAYLIST:${name.trim()}\n');
    }
    for (final t in tracks) {
      final secs = (t.duration / 1000).round();
      buffer.write('#EXTINF:$secs,${t.artist} - ${t.title}\n');
      buffer.write('${t.uri}\n');
    }
    return buffer.toString();
  }

  /// Экспорт текущей очереди в M3U.
  String get queueAsM3U => exportM3U(_playlist, name: 'NeonWave Queue');

  /// Треки плейлиста по id (для экспорта/шаринга).
  List<AudioTrack> playlistTracks(String playlistId) {
    final idx = _playlists.indexWhere((p) => p.id == playlistId);
    if (idx < 0) return const [];
    final byId = _tracksById;
    return _playlists[idx]
        .trackIds
        .map((id) => byId[id])
        .whereType<AudioTrack>()
        .toList();
  }

  // ─── Резервная копия профиля (JSON) ─────────────────────────────────
  static const int profileBackupSchema = 1;

  /// Собирает переносимый JSON-бэкап: избранное, плейлисты, история,
  /// закладки, ручные жанры, снимки очереди и аудио-настройки.
  /// Файлы музыки не входят — только пользовательские данные.
  Map<String, dynamic> buildProfileBackup({Map<String, dynamic>? ui}) {
    return <String, dynamic>{
      'app': 'NeonWave',
      'schema': profileBackupSchema,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'favoriteIds': _favoriteIds.toList()..sort(),
      'favoriteKeys': _favoriteKeys.toList()..sort(),
      'playlists': _playlists.map((p) => p.toJson()).toList(),
      'history': _historyRaw,
      'bookmarks': _bookmarks.map((k, v) => MapEntry('$k', v)),
      'manualGenre': _manualGenre.map((k, v) => MapEntry('$k', v)),
      'queueSnapshots': _queueSnapshots.map((s) => s.toJson()).toList(),
      'settings': <String, dynamic>{
        'eqPreset': _equalizerPreset,
        'eqEnabled': _equalizerEnabled,
        'eqCustomGains': _customEqGains,
        'xBoost': _xBoost,
        'volume': _volume,
        'defaultSpeed': _defaultSpeed,
        'sortOrder': _sortOrder.name,
        'repeatMode': _repeatMode.name,
        'hideUnknownArtist': _hideUnknownArtist,
        'offlineMetadataOnly': _offlineMetadataOnly,
        'autoBalance': _autoBalance,
      },
      if (ui != null) 'ui': ui,
    };
  }

  String exportProfileBackup({Map<String, dynamic>? ui}) =>
      const JsonEncoder.withIndent('  ').convert(buildProfileBackup(ui: ui));

  /// Восстанавливает профиль из JSON. Данные объединяются: существующие
  /// плейлисты/избранное не удаляются. Возвращает сводку или бросает
  /// [FormatException] для чужого/битого файла.
  Future<ProfileImportResult> importProfileBackup(String raw) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw const FormatException('Файл не является JSON');
    }
    if (decoded is! Map || decoded['app'] != 'NeonWave') {
      throw const FormatException('Это не бэкап NeonWave');
    }
    final schema = (decoded['schema'] as num?)?.toInt() ?? 0;
    if (schema < 1 || schema > profileBackupSchema) {
      throw const FormatException('Неподдерживаемая версия бэкапа');
    }

    var favorites = 0;
    final favIds = decoded['favoriteIds'];
    if (favIds is List) {
      for (final v in favIds) {
        if (v is num && _favoriteIds.add(v.toInt())) favorites++;
      }
    }
    final favKeys = decoded['favoriteKeys'];
    if (favKeys is List) {
      _favoriteKeys.addAll(favKeys.whereType<String>());
    }
    if (favorites > 0 || favKeys is List) {
      _favoritesDirty = true;
      if (_allTracks.isNotEmpty) _reconcileFavoriteMembership();
      _refreshTrackFavoriteFlags();
      await _saveFavorites();
    }

    var playlists = 0;
    final rawPlaylists = decoded['playlists'];
    if (rawPlaylists is List) {
      final byId = {for (final p in _playlists) p.id: p};
      final names = _playlists.map((p) => p.name.toLowerCase()).toSet();
      for (final item in rawPlaylists) {
        if (item is! Map) continue;
        try {
          final p = CustomPlaylist.fromJson(Map<String, dynamic>.from(item));
          if (byId.containsKey(p.id) || names.contains(p.name.toLowerCase())) {
            continue;
          }
          byId[p.id] = p;
          names.add(p.name.toLowerCase());
          playlists++;
        } catch (_) {}
      }
      if (playlists > 0) {
        _playlists = byId.values.toList();
        _playlistTracksCache.clear();
        _playlistsLoaded = true;
        await _savePlaylists();
      }
    }

    var history = 0;
    final rawHistory = decoded['history'];
    if (rawHistory is List) {
      final seen = {for (final e in _historyRaw) '${e['id']}:${e['ts']}'};
      for (final item in rawHistory) {
        if (item is! Map) continue;
        final id = item['id'];
        final ts = item['ts'];
        if (id is! num || ts is! num) continue;
        if (seen.add('${id.toInt()}:${ts.toInt()}')) {
          _historyRaw.add({'id': id.toInt(), 'ts': ts.toInt()});
          history++;
        }
      }
      if (history > 0) {
        _historyRaw.sort((a, b) => (b['ts'] ?? 0).compareTo(a['ts'] ?? 0));
        if (_historyRaw.length > 300) {
          _historyRaw.removeRange(300, _historyRaw.length);
        }
        _historyLoaded = true;
        _playCountsCache = null;
        _persistHistory();
      }
    }

    var bookmarks = 0;
    final rawBookmarks = decoded['bookmarks'];
    if (rawBookmarks is Map) {
      rawBookmarks.forEach((key, value) {
        final id = int.tryParse(key.toString());
        if (id == null || value is! List) return;
        final list = _bookmarks[id] ??= <int>[];
        for (final ms in value.whereType<num>()) {
          if (!list.contains(ms.toInt()) && list.length < 30) {
            list.add(ms.toInt());
            bookmarks++;
          }
        }
        if (list.isEmpty) _bookmarks.remove(id);
      });
      if (bookmarks > 0) _persistBookmarks();
    }

    final rawGenres = decoded['manualGenre'];
    if (rawGenres is Map && rawGenres.isNotEmpty) {
      rawGenres.forEach((key, value) {
        final id = int.tryParse(key.toString());
        if (id != null && value is String && value.trim().isNotEmpty) {
          _manualGenre.putIfAbsent(id, () => value.trim());
        }
      });
      _prefsStore.setString(
        'manual_genre',
        jsonEncode(_manualGenre.map((k, v) => MapEntry('$k', v))),
      );
    }

    final rawSnapshots = decoded['queueSnapshots'];
    if (rawSnapshots is List) {
      final names = _queueSnapshots.map((s) => s.name).toSet();
      for (final item in rawSnapshots) {
        if (item is! Map) continue;
        try {
          final s = QueueSnapshot.fromJson(Map<String, dynamic>.from(item));
          if (names.add(s.name)) _queueSnapshots.add(s);
        } catch (_) {}
      }
      if (_queueSnapshots.length > 20) {
        _queueSnapshots.removeRange(20, _queueSnapshots.length);
      }
      _persistSnapshots();
    }

    final settings = decoded['settings'];
    if (settings is Map) {
      final gains = settings['eqCustomGains'];
      if (gains is List) {
        _customEqGains = List<double>.generate(
          10,
          (i) => i < gains.length && gains[i] is num
              ? (gains[i] as num).toDouble().clamp(-12.0, 12.0)
              : 0.0,
        );
        _prefsStore.setString('eq_custom_gains', jsonEncode(_customEqGains));
      }
      final preset = settings['eqPreset'];
      if (preset is String && preset.isNotEmpty) {
        _equalizerPreset = preset;
        _prefsStore.setString('eq_preset', preset);
      }
      final eqOn = settings['eqEnabled'];
      if (eqOn is bool) {
        _equalizerEnabled = eqOn;
        _prefsStore.setBool('eq_enabled', eqOn);
      }
      unawaited(_applyEqualizerPreset(_equalizerPreset, force: true));
      final boost = settings['xBoost'];
      if (boost is bool && boost != _xBoost) toggleXBoost();
      final speed = settings['defaultSpeed'];
      if (speed is num && speed >= 0.5 && speed <= 2.0) {
        await setDefaultSpeed(speed.toDouble());
      }
      final hide = settings['hideUnknownArtist'];
      if (hide is bool) await setHideUnknownArtist(hide);
      final offline = settings['offlineMetadataOnly'];
      if (offline is bool) await setOfflineMetadataOnly(offline);
      final balance = settings['autoBalance'];
      if (balance is bool) await setAutoBalance(balance);
      final sort = settings['sortOrder'];
      if (sort is String) {
        for (final o in SortOrder.values) {
          if (o.name == sort) sortOrder = o;
        }
      }
    }

    _invalidateDerivedCaches();
    _invalidateSmartCaches();
    _invalidateCategoryCache();
    _notifyMediaBrowseChanged();
    _notify('importProfileBackup');
    return ProfileImportResult(
      favorites: favorites,
      playlists: playlists,
      history: history,
      bookmarks: bookmarks,
      ui: decoded['ui'] is Map
          ? Map<String, dynamic>.from(decoded['ui'] as Map)
          : null,
    );
  }

  int get totalPlays => _historyRaw.length;

  Duration get totalListeningTime {
    var ms = 0;
    final byId = _tracksById;
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id == null) continue;
      final t = byId[id];
      if (t != null) ms += t.duration;
    }
    return Duration(milliseconds: ms);
  }

  int get uniqueTracksListened {
    final cached = _uniqueTracksCache;
    if (cached != null) return cached;
    final set = <int>{};
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id != null) set.add(id);
    }
    _uniqueTracksCache = set.length;
    return set.length;
  }

  int? _uniqueTracksCache;

  ({int morning, int day, int evening}) get listeningTimeProfile {
    final cached = _timeProfileCache;
    if (cached != null) return cached;
    var morning = 0, day = 0, evening = 0;
    for (final e in _historyRaw) {
      final ts = e['ts'];
      if (ts == null) continue;
      final h = DateTime.fromMillisecondsSinceEpoch(ts).hour;
      if (h < 12) {
        morning++;
      } else if (h < 18) {
        day++;
      } else {
        evening++;
      }
    }
    const r = (morning: 0, day: 0, evening: 0);
    _timeProfileCache = (morning: morning, day: day, evening: evening);
    return _timeProfileCache ?? r;
  }

  ({int morning, int day, int evening})? _timeProfileCache;

  /// Активность по дням недели (Пн..Вс) — для графиков DNA.
  /// Кэшируется вместе с остальными DNA-агрегатами.
  List<int> get playsByWeekday {
    final cached = _weekdayCache;
    if (cached != null) return cached;
    final days = List<int>.filled(7, 0);
    for (final e in _historyRaw) {
      final ts = e['ts'];
      if (ts == null) continue;
      days[DateTime.fromMillisecondsSinceEpoch(ts).weekday - 1]++;
    }
    _weekdayCache = days;
    return days;
  }

  List<int>? _weekdayCache;
  List<int>? _hourlyCache;

  /// Активность по 24 часам суток (0..23) — для почасового графика в Music DNA (F5).
  List<int> get playsByHour {
    final cached = _hourlyCache;
    if (cached != null) return cached;
    final hours = List<int>.filled(24, 0);
    for (final e in _historyRaw) {
      final ts = e['ts'];
      if (ts == null) continue;
      final h = DateTime.fromMillisecondsSinceEpoch(ts).hour;
      if (h >= 0 && h < 24) hours[h]++;
    }
    _hourlyCache = hours;
    return hours;
  }

  /// Топ жанров по прослушиваниям (взвешено историей, не библиотекой).
  List<({String genre, int plays})> topGenres({int limit = 6}) {
    final cached = _topGenresCache[limit];
    if (cached != null) return cached;
    final byId = <int, AudioTrack>{for (final t in _allTracks) t.id: t};
    final counts = <String, int>{};
    for (final e in _historyRaw) {
      final id = e['id'];
      if (id == null) continue;
      final t = byId[id];
      if (t == null) continue;
      final g = primaryGenre(t);
      counts[g] = (counts[g] ?? 0) + 1;
    }
    final ranked = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final result =
        ranked.take(limit).map((e) => (genre: e.key, plays: e.value)).toList();
    _topGenresCache[limit] = result;
    return result;
  }

  final Map<int, List<({String genre, int plays})>> _topGenresCache = {};

  // ─── Music Time Machine ────────────────────────────────────────────
  List<({AudioTrack track, DateTime time})> tracksForDay(DateTime day) {
    final result = <({AudioTrack track, DateTime time})>[];
    for (final e in _historyRaw) {
      final id = e['id'];
      final ts = e['ts'];
      if (id == null || ts == null) continue;
      final dt = DateTime.fromMillisecondsSinceEpoch(ts);
      if (dt.year != day.year || dt.month != day.month || dt.day != day.day) {
        continue;
      }
      final track = _tracksById[id];
      if (track == null) continue;
      result.add((track: track, time: dt));
    }
    result.sort((a, b) => a.time.compareTo(b.time));
    return result;
  }

  // ─── Explain Recommendation ────────────────────────────────────────
  RecommendationEngine _recommendationEngine({
    Set<ListeningContext>? contexts,
    DiscoveryLevel? discovery,
    bool? deepCuts,
    Set<int>? exclude,
  }) {
    _expireNotNow();
    final catalog = _allTracks;
    final pool = visibleTracks.where((track) => !isNotNow(track.id)).toList();
    return RecommendationEngine(
      pool: pool,
      catalog: catalog,
      history: _historyRaw,
      favoriteIds: _favoriteIds,
      categoryWeights: _categoryWeights,
      activeContexts: contexts ?? _activeContexts,
      currentTrack: currentTrack,
      skipCount: _skipCount,
      deepCuts: deepCuts ?? _deepCuts,
      discovery: discovery ?? _discoveryLevel,
      exclude: exclude,
      primaryGenre: primaryGenre,
      categoriesForTrack: categoriesForTrack,
    );
  }

  Map<String, double> trackScoreBreakdown(AudioTrack t) =>
      _recommendationEngine().explain(t);

  // ─── Personal DJ / Smart Queue ─────────────────────────────────────
  List<AudioTrack> buildSmartQueue({
    int count = 60,
    Set<ListeningContext>? contexts,
    DiscoveryLevel? discovery,
    bool? deepCuts,
    Set<int>? exclude,
  }) =>
      _recommendationEngine(
        contexts: contexts,
        discovery: discovery,
        deepCuts: deepCuts,
        exclude: exclude,
      ).buildQueue(count: count);

  Future<void> launchPersonalDJ({int count = 60}) async {
    final queue = buildSmartQueue(count: count);
    if (queue.isEmpty) return;
    await playFromPlaylist(queue, 0);
  }

  // ─── AI Radio ──────────────────────────────────────────────────────
  bool _radioMode = false;
  final Set<int> _radioUsedIds = <int>{};
  // R2: защита от параллельных расширений радио (дубли в очереди).
  bool _radioExtending = false;

  bool get radioMode => _radioMode;

  Future<void> launchRadio() async {
    _radioUsedIds.clear();
    final queue = buildSmartQueue(count: 60, exclude: _radioUsedIds);
    if (queue.isEmpty) return;
    _radioUsedIds.addAll(queue.map((t) => t.id));
    await playFromPlaylist(queue, 0, radio: true);
  }

  void stopRadio() {
    _radioMode = false;
    _radioUsedIds.clear();
    _notify('stopRadio');
  }

  Future<void> _extendRadio() async {
    if (_radioExtending) {
      return; // R2: сам гард (вызывается и из next(), и из onComplete)
    }
    _radioExtending = true;
    try {
      final more = buildSmartQueue(count: 30, exclude: _radioUsedIds);
      if (more.isEmpty) return;
      _radioUsedIds.addAll(more.map((t) => t.id));
      _playlist = [..._playlist, ...more];
      if (_originalPlaylist.isNotEmpty) {
        _originalPlaylist = [..._originalPlaylist, ...more];
      }
      // Через _rebuildPlaylist: он под гардом вернёт нативный плеер
      // на текущий трек/позицию. Без этого setAudioSources сбрасывает
      // нативный индекс в 0 — играет трек №1, а UI показывает старый.
      await _rebuildPlaylist();
      _notify('_extendRadio');
    } finally {
      _radioExtending = false;
    }
  }

  // ─── Natural Language Playlist ─────────────────────────────────────
  List<AudioTrack> buildPlaylistFromPrompt(String prompt) {
    final p = prompt.toLowerCase();
    final ctxs = <ListeningContext>{};

    if (RegExp(
      r'энерг|бодр|быстр|спорт|тренир|пробежк|заряд|кача|ускор',
    ).hasMatch(p)) {
      ctxs.add(ListeningContext.energy);
    }
    if (RegExp(
      r'спокойн|расслаб|медлен|сон|ночь|релакс|тих|уютн|дожд|лёгк',
    ).hasMatch(p)) {
      ctxs.add(ListeningContext.calm);
    }
    if (RegExp(r'фокус|работ|учеб|концентрац|сосред|глуб|начит').hasMatch(p)) {
      ctxs.add(ListeningContext.focus);
    }
    if (RegExp(r'вечеринк|танц|тусовк|драйв|весел').hasMatch(p)) {
      ctxs.add(ListeningContext.party);
    }

    final discovery =
        RegExp(r'нов|открыт|незнаком|эксперимент|свеж').hasMatch(p)
            ? DiscoveryLevel.experimental
            : (RegExp(r'знаком|любим|классик|привычн').hasMatch(p)
                ? DiscoveryLevel.familiar
                : _discoveryLevel);

    final deepCuts = RegExp(r'малоизвестн|редк|андерграунд|скрыт').hasMatch(p);

    return buildSmartQueue(
      count: 40,
      contexts: ctxs.isEmpty ? null : ctxs,
      discovery: discovery,
      deepCuts: deepCuts,
    );
  }

  // ─── Queue Snapshots ───────────────────────────────────────────────
  List<QueueSnapshot> get queueSnapshots => List.unmodifiable(_queueSnapshots);

  void _persistSnapshots() {
    _prefsStore.setString(
      'queue_snapshots',
      jsonEncode(_queueSnapshots.map((s) => s.toJson()).toList()),
    );
  }

  void saveQueueSnapshot(String name) {
    if (_playlist.isEmpty) return;
    _queueSnapshots.removeWhere((s) => s.name == name);
    _queueSnapshots.insert(
      0,
      QueueSnapshot(
        name: name,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        trackIds: _playlist.map((t) => t.id).toList(),
      ),
    );
    if (_queueSnapshots.length > 20) {
      _queueSnapshots.removeRange(20, _queueSnapshots.length);
    }
    _persistSnapshots();
    _notify('saveQueueSnapshot');
  }

  void deleteQueueSnapshot(String name) {
    _queueSnapshots.removeWhere((s) => s.name == name);
    _persistSnapshots();
    _notify('deleteQueueSnapshot');
  }

  /// B15: переименование снапшота очереди. Если имя занято другим
  /// снапшотом — старый владелец имени удаляется (уникальность имён).
  void renameQueueSnapshot(String oldName, String newName) {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed == oldName) return;
    final i = _queueSnapshots.indexWhere((s) => s.name == oldName);
    if (i < 0) return;
    final old = _queueSnapshots[i];
    _queueSnapshots[i] = QueueSnapshot(
      name: trimmed,
      createdAt: old.createdAt,
      trackIds: old.trackIds,
    );
    // Remove any *other* snapshot that previously held [trimmed] after
    // replacing at [i], so index [i] cannot shift out of bounds.
    for (var j = _queueSnapshots.length - 1; j >= 0; j--) {
      if (j != i && _queueSnapshots[j].name == trimmed) {
        _queueSnapshots.removeAt(j);
      }
    }
    _persistSnapshots();
    _notify('renameQueueSnapshot');
  }

  Future<void> applyQueueSnapshot(QueueSnapshot snapshot) async {
    final tracks = <AudioTrack>[];
    final byId = _tracksById;
    for (final id in snapshot.trackIds) {
      final t = byId[id];
      if (t != null) tracks.add(t);
    }
    if (tracks.isEmpty) return;
    await playFromPlaylist(tracks, 0);
  }

  SortOrder _sortOrder = SortOrder.title;
  bool _sortTouched = false;
  bool _shuffleTouched = false;
  bool _xBoostTouched = false;
  bool _repeatTouched = false;
  SortOrder get sortOrder => _sortOrder;
  set sortOrder(SortOrder value) {
    _sortOrder = value;
    _sortTouched = true;
    _invalidateFolderCache();
    _invalidateCategoryCache();
    _allTracks = sortTracks(_allTracks, value);
    if (_prefs != null) {
      unawaited(_prefsStore.setString('sort_order', value.name));
    }
    _rescue?.set('sort_order', value.name);
    _notify('sortOrder');
  }

  List<AudioTrack> sortTracks(List<AudioTrack> tracks, SortOrder order) =>
      sortTracksPure(tracks, order);

  List<AudioTrack> searchTracks(String query) {
    if (_searchCacheQuery == query && _searchCacheResult != null) {
      return _searchCacheResult!;
    }
    final base = visibleTracks;
    final List<AudioTrack> result;
    if (query.isEmpty) {
      result = base;
    } else {
      final q = query.toLowerCase();
      result = base.where((t) {
        return t.title.toLowerCase().contains(q) ||
            t.artist.toLowerCase().contains(q) ||
            (t.album ?? '').toLowerCase().contains(q);
      }).toList();
    }
    _searchCacheQuery = query;
    _searchCacheResult = result;
    return result;
  }

  List<String> get artists {
    if (_artistsCache != null) return _artistsCache!;
    final list = visibleTracks
        .map((t) => t.artist)
        .toSet()
        .where((a) => a.isNotEmpty)
        .toList()
      ..sort();
    _artistsCache = list;
    return list;
  }

  List<String> get albums {
    if (_albumsCache != null) return _albumsCache!;
    final list = visibleTracks
        .where((t) => t.album != null && t.album!.isNotEmpty)
        .map((t) => t.album!)
        .toSet()
        .toList()
      ..sort();
    _albumsCache = list;
    return list;
  }

  /// Альбомы с треками, отсортированные по названию. Кешируется:
  /// построение списком «O(альбомы×треки)» в UI каждый билд было заметным
  /// источником фризов на вкладке «Альбомы».
  List<({String album, List<AudioTrack> tracks})>? _albumEntriesCache;
  List<({String album, List<AudioTrack> tracks})> get albumEntries {
    final cached = _albumEntriesCache;
    if (cached != null) return cached;
    final byAlbum = <String, List<AudioTrack>>{};
    for (final t in visibleTracks) {
      final a = t.album;
      if (a == null || a.isEmpty) continue;
      (byAlbum[a] ??= <AudioTrack>[]).add(t);
    }
    final names = byAlbum.keys.toList()..sort();
    final result = <({String album, List<AudioTrack> tracks})>[];
    for (final n in names) {
      result.add((album: n, tracks: byAlbum[n]!));
    }
    _albumEntriesCache = result;
    return result;
  }

  String? _folderPathOf(AudioTrack t) {
    final d = t.data;
    if (d == null || d.isEmpty) return null;
    final idx = d.lastIndexOf('/');
    if (idx <= 0) return null;
    return d.substring(0, idx);
  }

  List<String> get folders {
    if (_foldersCache != null) return _foldersCache!;
    final set = <String>{};
    for (final t in visibleTracks) {
      final f = _folderPathOf(t);
      if (f != null) set.add(f);
    }
    final list = set.toList()..sort();
    _foldersCache = list;
    return list;
  }

  List<AudioTrack> tracksInFolder(String folder) {
    final cache = _folderTracksCache;
    if (cache != null && cache.containsKey(folder)) return cache[folder]!;
    final list =
        visibleTracks.where((t) => _folderPathOf(t) == folder).toList();
    (_folderTracksCache ??= {})[folder] = list;
    return list;
  }

  List<String>? _artistsCache;
  List<String>? _albumsCache;
  String? _searchCacheQuery;
  List<AudioTrack>? _searchCacheResult;

  Map<String, int>? _genreCountsCache;
  final Map<String, List<AudioTrack>> _playlistTracksCache = {};
  List<AudioTrack>? _favoriteCache;
  List<({AudioTrack track, DateTime time})>? _historyEntriesCache;
  List<AudioTrack>? _notNowCache;
  Set<int>? _notNowIdsCache;
  final Map<int, List<({AudioTrack track, int plays})>> _topTracksCache = {};
  final Map<int, List<({String artist, int plays})>> _topArtistsCache = {};

  /// Сброс всех производных кешей (списки/агрегаты). Вызывать при любом
  /// изменении библиотеки, истории, избранного, плейлистов и жанров.
  void _invalidateDerivedCaches() {
    _dataEpoch++; // сигнал тяжёлым вкладкам (DNA/Категории) перестроиться
    _genreCountsCache = null;
    _playlistTracksCache.clear();
    _favoriteCache = null;
    _historyEntriesCache = null;
    _notNowCache = null;
    _notNowIdsCache = null;
    _topTracksCache.clear();
    _topArtistsCache.clear();
    _uniqueTracksCache = null;
    _timeProfileCache = null;
    _weekdayCache = null;
    _hourlyCache = null;
    _topGenresCache.clear();
  }

  Map<int, AudioTrack>? _tracksByIdCache;

  /// Быстрый доступ «id → трек» вместо `_allTracks.indexWhere` внутри циклов
  /// по истории: на 6k треков и 300 записей истории это было до ~2 млн
  /// сравнений на один вызов (DNA/категории/закладки/время прослушивания).
  Map<int, AudioTrack> get _tracksById {
    final cached = _tracksByIdCache;
    if (cached != null) return cached;
    final map = <int, AudioTrack>{for (final t in _allTracks) t.id: t};
    _tracksByIdCache = map;
    return map;
  }

  void _invalidateFolderCache() {
    _tracksByIdCache = null;
    _visibleCache = null;
    _foldersCache = null;
    _folderTracksCache = null;
    _artistsCache = null;
    _albumsCache = null;
    _albumEntriesCache = null;
    _searchCacheQuery = null;
    _searchCacheResult = null;
    _invalidateSmartCaches();
    _invalidateDerivedCaches();
  }

  /// Loads MediaStore only when the audio permission is already granted.
  /// This is safe for Android Auto/background cold-start: it never prompts the
  /// user, but lets the service expose the local library when permission was
  /// granted during a previous phone session.
  Future<bool> loadTracksIfAuthorized() {
    if (_allTracks.isNotEmpty) {
      _startMediaStoreWatcher();
      return Future.value(true);
    }

    final existing = _authorizedLoadFuture;
    if (existing != null) return existing;

    final future = _loadTracksIfAuthorizedOnce();
    _authorizedLoadFuture = future;
    future.whenComplete(() {
      if (identical(_authorizedLoadFuture, future)) {
        _authorizedLoadFuture = null;
      }
    });
    return future;
  }

  Future<bool> _loadTracksIfAuthorizedOnce() async {
    await ready;
    if (_allTracks.isNotEmpty) {
      _startMediaStoreWatcher();
      return true;
    }
    try {
      final status = await Permission.audio.status;
      if (!status.isGranted) return false;
      _startMediaStoreWatcher();
      await loadTracks();
      return _allTracks.isNotEmpty;
    } catch (e) {
      DebugLog.log('loadTracksIfAuthorized failed', e);
      return false;
    }
  }

  Future<void> requestPermission() async {
    try {
      final status = await Permission.audio.request();
      if (!status.isGranted) return;
    } catch (_) {
      return;
    }
    await _requestNotificationPermission();
    try {
      _startMediaStoreWatcher();
      await loadTracks();
    } catch (e, st) {
      DebugLog.log('requestPermission: loadTracks failed', e, st);
    }
  }

  /// Re-query MediaStore without restarting playback or rebuilding its queue.
  /// Returns the number of tracks and the added/removed ID counts, or null if
  /// the audio permission is not granted.
  Future<({int total, int added, int removed})?> refreshLibrary({
    bool requestPermissionIfNeeded = false,
  }) async {
    await ready;
    var status = await Permission.audio.status;
    if (!status.isGranted && requestPermissionIfNeeded) {
      status = await Permission.audio.request();
    }
    if (!status.isGranted) return null;

    _startMediaStoreWatcher();
    final before = _allTracks.map((track) => track.id).toSet();

    // If a query started before this refresh request, wait for it and then
    // issue a fresh query. Otherwise a file added midway through that query
    // could be missed by both the caller and its in-flight scan.
    final running = _trackScanFuture;
    if (running != null) {
      try {
        await running;
      } catch (_) {
        // The fresh query below gets another chance to recover the library.
      }
    }
    await _scanTracks(preparePlayback: false);
    final after = _allTracks.map((track) => track.id).toSet();
    return (
      total: _allTracks.length,
      added: after.difference(before).length,
      removed: before.difference(after).length,
    );
  }

  void _startMediaStoreWatcher() {
    if (_mediaStoreSubscription != null) return;
    try {
      _mediaStoreSubscription =
          _mediaStoreEvents.receiveBroadcastStream().listen(
        (_) {
          // MediaStore can publish several notifications for a single download.
          // Coalesce them into one scan after the write/import has settled.
          _mediaStoreRefreshTimer?.cancel();
          _mediaStoreRefreshTimer = Timer(
            const Duration(milliseconds: 1100),
            () => unawaited(_refreshAfterMediaStoreChange()),
          );
        },
        onError: (Object error, StackTrace stack) {
          DebugLog.log('MediaStore watcher failed', error, stack);
          _mediaStoreSubscription = null;
        },
      );
    } catch (e, st) {
      DebugLog.log('MediaStore watcher could not start', e, st);
    }
  }

  Future<void> _refreshAfterMediaStoreChange() async {
    try {
      final result = await refreshLibrary();
      if (result != null && (result.added > 0 || result.removed > 0)) {
        DebugLog.log(
          'MediaStore refresh: +${result.added}, -${result.removed}, total ${result.total}',
        );
      }
    } catch (e, st) {
      DebugLog.log('MediaStore refresh failed', e, st);
    }
  }

  /// Лёгкий запрос только разрешения на уведомления (для медиа-карточки),
  /// вызывается при каждом старте независимо от состояния библиотеки.
  Future<void> ensureNotificationPermission() async {
    await _requestNotificationPermission();
  }

  Future<void> _requestNotificationPermission() async {
    try {
      await Permission.notification.request();
    } catch (_) {}
  }

  /// Сырые данные MediaStore (уже отфильтрованные: isMusic и duration > 5 c).
  ///
  /// Рекомендация №2 (частично): запрос выполняется в ФОНОВОМ ИЗОЛЯТЕ. На
  /// библиотеке в 6k+ треков построение моделей на главном изоляте давало
  /// заметный фриз при старте и при «Обновить библиотеку». Если платформенный
  /// канал в изоляте недоступен (нет RootIsolateToken или исключение) — тихий
  /// фолбэк на главный изолят, то есть прежнее поведение.
  Future<List<Map<dynamic, dynamic>>> _querySongsRaw() async {
    final token = RootIsolateToken.instance;
    if (token != null) {
      try {
        return await Isolate.run(() async {
          BackgroundIsolateBinaryMessenger.ensureInitialized(token);
          final query = OnAudioQuery();
          final songs = await query.querySongs(
            sortType: null,
            uriType: UriType.EXTERNAL,
            ignoreCase: true,
          );
          return songs
              .where((s) => s.isMusic != false)
              .where((s) => (s.duration ?? 0) > 5000)
              .map<Map<dynamic, dynamic>>(_songToRaw)
              .toList();
        });
      } catch (e) {
        DebugLog.log(
            'loadTracks: изолят недоступен, фолбэк на главный поток', e);
      }
    }
    final songs = await _audioQuery.querySongs(
      sortType: null,
      uriType: UriType.EXTERNAL,
      ignoreCase: true,
    );
    return songs
        .where((s) => s.isMusic != false)
        .where((s) => (s.duration ?? 0) > 5000)
        .map<Map<dynamic, dynamic>>(_songToRaw)
        .toList();
  }

  AudioTrack _trackFromRaw(Map<dynamic, dynamic> r) {
    final id = (r['id'] as int?) ?? 0;
    return AudioTrack(
      id: id,
      title: (r['title'] as String?) ?? 'Unknown',
      artist: (r['artist'] as String?) ?? 'Unknown Artist',
      album: r['album'] as String?,
      uri: (r['uri'] as String?) ?? '',
      duration: (r['duration'] as int?) ?? 0,
      size: r['size'] as int?,
      dateAdded: r['dateAdded'] as int?,
      dateModified: r['dateModified'] as int?,
      data: r['data'] as String?,
      albumId: r['albumId'] as int?,
      isFavorite: isFavorite(id),
    );
  }

  Future<void> loadTracks() => _scanTracks(preparePlayback: true);

  Future<void> _scanTracks({required bool preparePlayback}) {
    // Prevent an automatic MediaStore event and a manual tap from running two
    // full MediaStore queries at the same time.
    final running = _trackScanFuture;
    if (running != null) return running;

    late final Future<void> scan;
    scan = _performTrackScan(preparePlayback: preparePlayback).whenComplete(() {
      if (identical(_trackScanFuture, scan)) _trackScanFuture = null;
    });
    _trackScanFuture = scan;
    return scan;
  }

  Future<void> _performTrackScan({required bool preparePlayback}) async {
    final raw = await _querySongsRaw();
    final previous = _allTracks;
    _libraryRawTracks = raw.map(_trackFromRaw).toList();
    _applyIgnoreFilters(notify: false);
    if (_favoritesLoaded) {
      _reconcileFavoriteMembership();
      if (_favoritesDirty) unawaited(_saveFavorites());
    }
    final refreshed = _allTracks;
    final changed = !_sameLibrarySnapshot(previous, refreshed);
    if (changed) {
      _invalidateFolderCache();
      _invalidateCategoryCache();
      _notifyMediaBrowseChanged();
      _notify('loadTracks');
    }

    // Initial loading may restore a saved queue. A user-triggered or automatic
    // refresh must never seek or resume playback just because files changed.
    if (preparePlayback) {
      await _maybeResume();
      await _prepareInitialPlaylist();
    }

    if (changed) {
      // Heavy aggregates are only precomputed when the library actually changed.
      unawaited(_precomputeAggregates());
      _scheduleAutoOrganizer();
    }
    DebugLog.log(
      'MediaStore scan: ${_allTracks.length} tracks, changed=$changed',
    );
  }

  bool _sameLibrarySnapshot(List<AudioTrack> a, List<AudioTrack> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.id != y.id ||
          x.title != y.title ||
          x.artist != y.artist ||
          x.album != y.album ||
          x.uri != y.uri ||
          x.duration != y.duration ||
          x.size != y.size ||
          x.dateAdded != y.dateAdded ||
          x.dateModified != y.dateModified ||
          x.data != y.data ||
          x.albumId != y.albumId ||
          x.isFavorite != y.isFavorite) {
        return false;
      }
    }
    return true;
  }

  /// Фоновая предвыборка агрегатов после загрузки библиотеки.
  /// Идёт один раз на стабильном списке; кеши делают повтор дешёвым.
  Future<void> _precomputeAggregates() async {
    try {
      await Future.delayed(const Duration(seconds: 4));
      final stamp = _allTracks.length;
      topTracks();
      if (_allTracks.length != stamp) return;
      await Future.delayed(const Duration(milliseconds: 300));
      topArtists();
      if (_allTracks.length != stamp) return;
      await Future.delayed(const Duration(milliseconds: 300));
      genreCounts();
      if (_allTracks.length != stamp) return;
      await Future.delayed(const Duration(milliseconds: 300));
      for (final c in ListeningContext.values) {
        tracksForCategory(c);
        if (_allTracks.length != stamp) return;
        await Future.delayed(const Duration(milliseconds: 200));
      }
      // Обращение через .length форсирует вычисление геттеров.
      smartRecentlyAdded.length;
      favoriteTracks.length;
      historyEntries.length;
    } catch (_) {}
  }

  Future<void> _prepareInitialPlaylist() async {
    if (_playlist.isNotEmpty) return;
    // visibleTracks, а не _allTracks: иначе «скрыть Unknown Artist»
    // не действовало на стартовую очередь (в остальных вкладках — действует).
    final visible = visibleTracks;
    if (visible.isEmpty) return;

    List<AudioTrack> initial;
    final firstAlbum = visible.first.album;
    if (firstAlbum != null) {
      initial = visible.where((t) => t.album == firstAlbum).toList();
    } else {
      initial = List<AudioTrack>.from(visible);
    }
    if (initial.isEmpty) return;

    if (_shuffleMode && initial.length > 1) {
      _originalPlaylist = List<AudioTrack>.of(initial);
      final order = buildShuffleOrder(initial.length, 0);
      _playlist = [for (final i in order) initial[i]];
    } else {
      _originalPlaylist = const [];
      _playlist = initial;
    }
    _finishIgnoredTrackId = null;
    _switchingSource = true;
    try {
      await _buildNativeSlice(0, force: true);
      _currentIndex = 0;
      _lastEventIndex = 0;
      final knownMs = _playlist[0].duration;
      if (knownMs > 0) {
        _duration = Duration(milliseconds: knownMs);
      }
      await _audioPlayer.seek(Duration.zero, index: 0 - _nativeOffset);
    } finally {
      _switchingSource = false;
    }
    _syncAudioHandlerQueue();
    _notify('_prepareInitialPlaylist');
  }

  Future<void> playTrack(AudioTrack track) async {
    final index = _playlist.indexWhere((t) => t.id == track.id);
    if (index >= 0) {
      await playAt(index);
      return;
    }
    // Трек вне текущей очереди: строим очередь из всей библиотеки,
    // иначе next/prev/repeat работают с очередью из одного трека.
    final library = visibleTracks;
    final libIndex = library.indexWhere((t) => t.id == track.id);
    if (libIndex >= 0) {
      await playFromPlaylist(library, libIndex);
    } else {
      await playFromPlaylist([track], 0);
    }
  }

  /// Запускает [track] и перематывает на [position] после готовности источника,
  /// чтобы стартовый seek(0) в [playAt] не сбрасывал закладку в 0:00.
  Future<void> playTrackAtPosition(AudioTrack track, Duration position) async {
    if (currentTrack?.id == track.id) {
      await seek(position);
      if (!_isPlaying) {
        await togglePlay();
      }
      return;
    }
    await playTrack(track);
    await seek(position);
  }

  /// Включает режим перемешивания и сразу запускает коллекцию в случайном
  /// порядке, сохраняя исходный список в [_originalPlaylist] для возврата.
  Future<void> playShuffled(
    List<AudioTrack> tracks, {
    int? startIndex,
    math.Random? random,
  }) async {
    if (tracks.isEmpty) return;
    final rng = random ?? math.Random();
    final picked =
        (startIndex != null && startIndex >= 0 && startIndex < tracks.length)
            ? startIndex
            : (tracks.length > 1 ? rng.nextInt(tracks.length) : 0);
    if (!_shuffleMode) {
      _shuffleMode = true;
      _shuffleTouched = true;
      _prefsStore.setBool('shuffle_mode', true);
      _rescue?.set('shuffle_mode', true);
      _audioHandler?.setShuffleState(true);
    }
    await playFromPlaylist(tracks, picked);
  }

  int _urlCounter = 0;

  Future<void> playUrl(
    String url, {
    String? title,
    String? artist,
    bool live = false,
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    _liveRetryTimer?.cancel();
    _livePlaybackWanted = live;
    if (!_liveRetryInProgress) _liveRetryAttempts = 0;
    _urlCounter += 1;
    final track = AudioTrack(
      id: -(_urlCounter),
      title: (title == null || title.isEmpty) ? trimmed.split('/').last : title,
      artist: (artist == null || artist.isEmpty)
          ? (live ? 'Онлайн-радио' : 'Stream')
          : artist,
      uri: trimmed,
      duration: 0,
      isLive: live,
    );
    await playFromPlaylist([track], 0);
  }

  /// Переподключение живого потока после ошибки. До пяти попыток с
  /// нарастающей паузой; после успешного `ready` счётчик сбрасывается.
  void _scheduleLiveRetry() {
    if (!isLiveStream || !_livePlaybackWanted || _liveRetryInProgress) return;
    if (_liveRetryTimer?.isActive == true) return;
    if (_liveRetryAttempts >= 5) {
      _livePlaybackWanted = false;
      _notify('liveRetryExhausted');
      return;
    }
    _liveRetryTimer?.cancel();
    final delays = <int>[2, 5, 10, 20, 30];
    final attempt = _liveRetryAttempts.clamp(0, delays.length - 1);
    _liveRetryAttempts += 1;
    _liveRetryTimer = Timer(Duration(seconds: delays[attempt]), () {
      unawaited(_retryLiveStream());
    });
    _notify('liveRetryScheduled');
  }

  Future<void> _retryLiveStream() async {
    if (!isLiveStream || !_livePlaybackWanted || _liveRetryInProgress) return;
    final track = currentTrack;
    if (track == null) return;
    _liveRetryInProgress = true;
    var failed = false;
    try {
      await playUrl(
        track.uri,
        title: track.title,
        artist: track.artist,
        live: true,
      );
    } catch (e, st) {
      DebugLog.log('radio retry failed', e, st);
      failed = true;
    } finally {
      _liveRetryInProgress = false;
    }
    if (failed) _scheduleLiveRetry();
  }

  Future<void> playFromPlaylist(
    List<AudioTrack> tracks,
    int startIndex, {
    bool radio = false,
  }) async {
    if (tracks.isEmpty || startIndex < 0 || startIndex >= tracks.length) {
      return;
    }
    final shouldShuffle =
        _shuffleMode && !radio && tracks.length > 1 && !tracks[startIndex].isLive;
    final List<AudioTrack> effectiveTracks;
    final int effectiveStart;
    if (shouldShuffle) {
      _originalPlaylist = List<AudioTrack>.of(tracks);
      final order = buildShuffleOrder(tracks.length, startIndex);
      effectiveTracks = [for (final i in order) tracks[i]];
      effectiveStart = 0;
    } else {
      if (!_shuffleMode) _originalPlaylist = const [];
      effectiveTracks = tracks;
      effectiveStart = startIndex;
    }

    var sameList = !shouldShuffle && _playlist.length == effectiveTracks.length;
    if (sameList) {
      for (var i = 0; i < _playlist.length; i++) {
        if (_playlist[i].id != effectiveTracks[i].id) {
          sameList = false;
          break;
        }
      }
    }
    _radioMode = radio;
    if (!radio) _radioUsedIds.clear();
    if (!effectiveTracks[effectiveStart].isLive) {
      _livePlaybackWanted = false;
      _liveRetryTimer?.cancel();
      _liveRetryAttempts = 0;
    }

    // ФИКС (High): без try/finally любое исключение из _buildNativeSlice
    // (битый файл → setAudioSources бросает) оставляло _switchingSource=true
    // навсегда, и _handleIndexEvent игнорировал ВСЕ последующие события —
    // плеер «замирал» до перезапуска приложения.
    _switchingSource = true;
    try {
      if (!sameList) {
        _playlist = List<AudioTrack>.from(effectiveTracks);
        _finishIgnoredTrackId = null;
        _shuffleOrder = const [];
        _shufflePos = -1;
        _persistQueueSnapshot();
        if (!effectiveTracks[effectiveStart].isLive) {
          _prefsStore.setInt('last_index', effectiveStart);
          _prefsStore.setInt(
            'last_track_id',
            effectiveTracks[effectiveStart].id,
          ); // D1
        }
        // Только окно вокруг старта: маршалинг ~81 трека вместо тысяч.
        await _buildNativeSlice(effectiveStart, force: true);
        _syncAudioHandlerQueue(currentProviderIndex: effectiveStart);
      }

      // Оптимистичный индекс: UI сразу показывает выбранный трек,
      // без «мигания» первым элементом (событие index=0 подавлено).
      _currentIndex = effectiveStart;
      _lastEventIndex = effectiveStart;
      _lastHistoryTrackId = effectiveTracks[effectiveStart].id;
      _notify('playUrl');

      await playAt(effectiveStart);
    } finally {
      _switchingSource = false;
    }
    WidgetService.playerChanged(this);
  }

  Future<void> playAt(int index) async {
    if (index < 0 || index >= _playlist.length) return;
    _playbackStartedByUser = true;
    ++_sleepFadeSeq;
    // R1: токен запроса — если пользователь уже тапнул следующий трек,
    // устаревший playAt прекращается после каждого await.
    final req = ++_playReqSeq;
    final previousTrackId = _currentTrackId;
    var windowChanged = false;
    _switchingSource = true;
    try {
      windowChanged = await _buildNativeSlice(index);
    } finally {
      _lastEventIndex = _currentIndex;
      _switchingSource = false;
    }
    // B5: оптимистичный индекс пишем только когда запрос всё ещё актуален
    // и состав очереди не изменился — иначе UI показывает трек, который
    // не играет (прерванный запрос перетирал свежее состояние).
    if (req != _playReqSeq) return;
    if (index < 0 || index >= _playlist.length) return;
    _currentIndex = index;
    _lastEventIndex = index;
    _lastHistoryTrackId = _playlist[index].id;
    if (_playlist[index].id != previousTrackId) {
      _repeatA = null;
      _repeatB = null;
      _lastSleepTrackFadeVolume = null;
    }
    _position = Duration.zero;
    positionTick.value = Duration.zero;
    final isLive = _playlist[index].isLive;
    final knownMs = _playlist[index].duration;
    if (isLive) {
      // У потока нет длительности: иначе в UI останется время прошлого трека.
      _duration = Duration.zero;
    } else {
      _liveRetryTimer?.cancel();
      _liveRetryAttempts = 0;
      if (knownMs > 0) {
        _duration = Duration(milliseconds: knownMs);
      }
    }
    await _audioPlayer.seek(Duration.zero, index: index - _nativeOffset);
    if (req != _playReqSeq) return;
    // After a long jump the native slice is replaced. Publish the matching
    // MediaSession window only after the seek, otherwise a stale queueIndex
    // can restore the previous track's title/artwork in the notification.
    if (windowChanged) {
      _syncAudioHandlerQueue(currentProviderIndex: index);
    }
    // E3-часть 2: стартуем с итоговой громкостью (баланс + X-Boost),
    // эталон для обучения — пользовательская громкость.
    _baseVolumeMark = _volume;
    _applyLoudness();
    try {
      await _audioPlayer.setVolume(_effectiveVolumeFor(_playlist[index].id));
    } catch (_) {}
    await _audioPlayer.play();
    if (req != _playReqSeq) return;
    _lastPlaybackError = null;
    _audioHandler?.setFavoriteState(isFavorite(_playlist[index].id));
    _notify('playAt');
    WidgetService.playerChanged(this);
  }

  Future<void> togglePlay() async {
    if (currentTrack == null) return;
    if (_isPlaying) {
      if (isLiveStream) {
        // Пользователь поставил радио на паузу — переподключение не нужно.
        _livePlaybackWanted = false;
        _liveRetryTimer?.cancel();
      }
      await _audioPlayer.pause();
    } else {
      _playbackStartedByUser = true;
      ++_sleepFadeSeq;
      if (isLiveStream) {
        _livePlaybackWanted = true;
        _liveRetryAttempts = 0;
        // После ошибки поток остаётся в idle: просто play() его не поднимет,
        // поэтому пересоздаём источник. Обычная пауза продолжается с места.
        if (_audioPlayer.processingState == ProcessingState.idle ||
            _lastPlaybackError != null) {
          final track = currentTrack!;
          await playUrl(
            track.uri,
            title: track.title,
            artist: track.artist,
            live: true,
          );
          _isPlaying = _audioPlayer.playing;
          _notify('togglePlay');
          return;
        }
      }
      await _audioPlayer.play();
    }
    _isPlaying = _audioPlayer.playing;
    _notify('togglePlay');
  }

  Future<void> seek(Duration position) async {
    await _audioPlayer.seek(position);
  }

  /// [userInitiated] = false для автоперехода (трек доиграл): в этом случае
  /// «skip» не считается — иначе короткие треки (<25 c) попадали в статистику
  /// пропусков как «не понравившиеся» и портили DJ-очередь.
  Future<void> next({bool userInitiated = true}) async {
    if (_playlist.isEmpty) return;

    final cur = currentTrack;
    if (userInitiated &&
        cur != null &&
        _isPlaying &&
        _position.inMilliseconds < 25000) {
      _recordSkip(cur.id);
    }

    final nextIndex = currentIndex + 1;
    if (nextIndex >= _playlist.length) {
      if (_radioMode) {
        // R2: guard — двойной next на конце очереди не должен запускать
        // два параллельных _extendRadio (иначе дубли треков в очереди).
        if (_radioExtending) return;
        await _extendRadio();
        if (currentIndex + 1 < _playlist.length) {
          await playAt(currentIndex + 1);
          return;
        }
      }
      if (_repeatMode == PlayerRepeatMode.all) {
        if (_shuffleMode && _playlist.length > 1) {
          final lastId = cur?.id;
          final base = _originalPlaylist.isNotEmpty
              ? _restoreOriginalOrder()
              : List<AudioTrack>.of(_playlist);
          final nextRound = List<AudioTrack>.of(base)..shuffle();
          if (nextRound.length > 1 &&
              lastId != null &&
              nextRound.first.id == lastId) {
            final tmp = nextRound[0];
            nextRound[0] = nextRound[1];
            nextRound[1] = tmp;
          }
          _playlist = nextRound;
          _currentIndex = 0;
          _persistQueueSnapshot();
          _switchingSource = true;
          try {
            await _buildNativeSlice(0, force: true);
            _syncAudioHandlerQueue(currentProviderIndex: 0);
          } finally {
            _switchingSource = false;
          }
        }
        await playAt(0);
      } else {
        await _audioPlayer.pause();
        await _audioPlayer.seek(Duration.zero);
      }
    } else {
      await playAt(nextIndex);
    }
  }

  /// [restartCurrent] = false — всегда переходить к предыдущему треку
  /// (свайп в мини-плеере), даже если текущий играет больше 3 секунд.
  Future<void> previous({bool restartCurrent = true}) async {
    if (_playlist.isEmpty) return;
    if (restartCurrent && _position.inSeconds > 3) {
      await _audioPlayer.seek(Duration.zero);
      return;
    }

    // L5: previous() — навигация, а не «не понравилось»: skip-статистика
    // не считается (она влияет на DJ-очередь и должна отражать только next()).
    // Так как при включённом shuffle сам [_playlist] переставлен в реальном
    // порядке раунда, шаг назад — это просто соседний индекс `currentIndex - 1`.
    final prevIndex = currentIndex - 1;
    if (prevIndex < 0) {
      await _audioPlayer.seek(Duration.zero);
    } else {
      await playAt(prevIndex);
    }
  }

  /// Восстанавливает неперемешанный порядок очереди из [_originalPlaylist],
  /// учитывая треки, которые были удалены или добавлены за время shuffle.
  List<AudioTrack> _restoreOriginalOrder() {
    if (_originalPlaylist.isEmpty) return List<AudioTrack>.of(_playlist);
    final counts = <int, int>{};
    final latestById = <int, AudioTrack>{};
    for (final t in _playlist) {
      counts[t.id] = (counts[t.id] ?? 0) + 1;
      latestById[t.id] = t;
    }
    final restored = <AudioTrack>[];
    for (final orig in _originalPlaylist) {
      final left = counts[orig.id] ?? 0;
      if (left > 0) {
        restored.add(latestById[orig.id] ?? orig);
        counts[orig.id] = left - 1;
      }
    }
    for (final t in _playlist) {
      final left = counts[t.id] ?? 0;
      if (left > 0) {
        restored.add(t);
        counts[t.id] = left - 1;
      }
    }
    return restored;
  }

  /// Бесшовно обновляет нативное окно just_audio вокруг текущего трека
  /// после перестановки [_playlist] (включение/выключение shuffle),
  /// не перезапуская и не прерывая играющий источник.
  Future<void> _reconcileNativeWindowAroundCurrent({
    required int oldNativeLocal,
    required int moveSeq,
  }) async {
    _switchingSource = true;
    try {
      final len = _playlist.length;
      if (len == 0 ||
          _currentIndex < 0 ||
          _currentIndex >= len ||
          _nativeLength <= 0 ||
          oldNativeLocal < 0 ||
          oldNativeLocal >= _nativeLength) {
        await _rebuildPlaylist();
        return;
      }
      final center = _currentIndex;
      const span = _windowRadius * 2 + 1;
      var start = center - _windowRadius;
      if (start < 0) start = 0;
      var end = start + span;
      if (end > len) {
        end = len;
        start = math.max(0, end - span);
      }

      if (oldNativeLocal + 1 < _nativeLength) {
        await _audioPlayer.removeAudioSourceRange(
          oldNativeLocal + 1,
          _nativeLength,
        );
      }
      if (oldNativeLocal > 0) {
        await _audioPlayer.removeAudioSourceRange(0, oldNativeLocal);
      }
      if (center > start) {
        await _audioPlayer.insertAudioSources(
          0,
          _playlist
              .sublist(start, center)
              .map((t) => AudioSource.uri(Uri.parse(t.uri)))
              .toList(),
        );
      }
      if (end > center + 1) {
        await _audioPlayer.insertAudioSources(
          (center - start) + 1,
          _playlist
              .sublist(center + 1, end)
              .map((t) => AudioSource.uri(Uri.parse(t.uri)))
              .toList(),
        );
      }
      _nativeOffset = start;
      _nativeLength = end - start;
      _lastEventIndex = _currentIndex;
      _syncAudioHandlerQueue(currentProviderIndex: _currentIndex);
    } catch (_) {
      await _rebuildPlaylist();
    } finally {
      _lastEventIndex = _currentIndex;
      _switchingSource = false;
      if (moveSeq == _queueMoveSeq) _queueMoving = false;
    }
  }

  /// B2: синхронизирует нативный режим повтора с [_repeatMode].
  /// LoopMode.one даёт бесшовный повтор одного трека (без хвоста следующего).
  Future<void> _applyNativeLoopMode() async {
    final wantOne = _repeatMode == PlayerRepeatMode.one;
    if (wantOne == _nativeLoopOne) return;
    final prev = _nativeLoopOne;
    _nativeLoopOne = wantOne;
    try {
      await _audioPlayer.setLoopMode(wantOne ? LoopMode.one : LoopMode.off);
    } catch (_) {
      _nativeLoopOne = prev; // режим не поддержан — остаётся ручной фолбэк
    }
  }

  Future<void> _onTrackComplete() async {
    if (_sleepWaitingTrackEnd) {
      _sleepWaitingTrackEnd = false;
      await _stopForSleep(fadeAlreadyApplied: true);
      return;
    }
    // F4-часть 2: трек реально доигран — уменьшаем счётчик «через N треков».
    if (_sleepTracksRemaining > 0) {
      _sleepTracksRemaining -= 1;
      if (_sleepTracksRemaining == 0) {
        await _stopForSleep(fadeAlreadyApplied: true);
        return;
      }
      _notify('sleepTrackCountdown');
    }
    // Живой поток не «закончился» — оборвалось соединение. Переподключаемся,
    // а не переключаем очередь на следующий трек.
    if (isLiveStream) {
      _livePlaybackWanted = true;
      _liveRetryAttempts = 0;
      _scheduleLiveRetry();
      return;
    }
    final finishId = _finishIgnoredTrackId;
    final finishTrack = currentTrack;
    var finishingIgnored = false;
    if (finishId != null && finishTrack?.id == finishId) {
      final track = finishTrack!;
      finishingIgnored =
          _ignoreRules.any((rule) => rule.enabled && rule.matches(track));
      if (!finishingIgnored) _finishIgnoredTrackId = null;
    }
    if (finishingIgnored) {
      _finishIgnoredTrackId = null;
      _playlist = _playlist
          .where((track) => track.id != finishId)
          .toList(growable: false);
      if (_originalPlaylist.isNotEmpty) {
        _originalPlaylist = _originalPlaylist
            .where((track) => track.id != finishId)
            .toList(growable: false);
      }
      _position = Duration.zero;
      if (_playlist.isEmpty) {
        _currentIndex = -1;
        _duration = Duration.zero;
        _isPlaying = false;
        _notify('ignoreRulesQueue');
        return;
      }
      if (_repeatMode == PlayerRepeatMode.off) {
        _currentIndex = _playlist.length - 1;
        _duration = Duration(
          milliseconds: _playlist[_currentIndex].duration,
        );
        _isPlaying = false;
        await _audioPlayer.pause();
        await _rebuildPlaylist();
        _notify('ignoreRulesQueue');
        return;
      }
      _currentIndex = 0;
      _duration = Duration(milliseconds: _playlist.first.duration);
      await _rebuildPlaylist();
      _notify('ignoreRulesQueue');
      return;
    }
    if (_repeatMode == PlayerRepeatMode.one) {
      // B2: при нативном LoopMode.one повтор делает ExoPlayer; этот путь —
      // фолбэк для сборок, где режим не применился.
      if (_nativeLoopOne) return;
      await _audioPlayer.seek(Duration.zero);
      await _audioPlayer.play();
      return;
    }
    await next(userInitiated: false);
  }

  void toggleRepeat() {
    _repeatTouched = true;
    switch (_repeatMode) {
      case PlayerRepeatMode.off:
        _repeatMode = PlayerRepeatMode.all;
        break;
      case PlayerRepeatMode.all:
        _repeatMode = PlayerRepeatMode.one;
        break;
      case PlayerRepeatMode.one:
        _repeatMode = PlayerRepeatMode.off;
        break;
    }
    _prefsStore.setString('repeat_mode', _repeatMode.name);
    _rescue?.set('repeat_mode', _repeatMode.name);
    _applyNativeLoopMode();
    _audioHandler?.setRepeatState(_repeatMode.index);
    _notify('toggleRepeat');
    WidgetService.playerChanged(this);
  }

  /// Установка состояния (не тогглинг) — для системных команд MediaSession
  /// и переключения режима смешанной очереди.
  ///
  /// При включении физически переставляет [_playlist] (играющий трек встаёт
  /// первым, остальные перемешиваются по Фишеру–Йетсу, исходный порядок
  /// сохраняется в [_originalPlaylist]) и бесшовно обновляет нативное окно
  /// вокруг текущего трека без сброса позиции воспроизведения.
  Future<void> applyShuffle(bool on, {math.Random? random}) async {
    if (_shuffleMode == on) return;
    final oldCurIdx = currentIndex;
    final oldTrack = currentTrack;
    final liveNative = _audioPlayer.currentIndex;
    final oldNativeLocal = (liveNative != null &&
            liveNative >= 0 &&
            liveNative < _nativeLength)
        ? liveNative
        : (oldCurIdx - _nativeOffset);

    _shuffleMode = on;
    _shuffleTouched = true;
    _shuffleOrder = const [];
    _shufflePos = -1;

    var queueChanged = false;
    if (_playlist.length > 1 && !(oldTrack?.isLive ?? false)) {
      if (on) {
        _originalPlaylist = List<AudioTrack>.of(_playlist);
        final cur = (oldCurIdx >= 0 && oldCurIdx < _playlist.length)
            ? oldCurIdx
            : -1;
        final order = buildShuffleOrder(_playlist.length, cur, random: random);
        _playlist = [for (final i in order) _originalPlaylist[i]];
        if (cur >= 0) {
          _currentIndex = 0;
        }
        queueChanged = true;
      } else {
        final restored = _restoreOriginalOrder();
        _originalPlaylist = const [];
        if (restored.isNotEmpty) {
          final newIdx = oldTrack == null
              ? -1
              : restored.indexWhere((t) => t.id == oldTrack.id);
          _playlist = restored;
          _currentIndex = newIdx >= 0 ? newIdx : 0;
          queueChanged = true;
        }
      }
    } else if (!on) {
      _originalPlaylist = const [];
    }

    _prefsStore.setBool('shuffle_mode', on);
    _rescue?.set('shuffle_mode', on);
    _audioHandler?.setShuffleState(on);

    if (!queueChanged) {
      _notify('applyShuffle');
      WidgetService.playerChanged(this);
      return;
    }

    _queueMoving = true;
    final moveSeq = ++_queueMoveSeq;
    _persistQueueSnapshot();
    _notify('applyShuffle');
    WidgetService.playerChanged(this);

    await _reconcileNativeWindowAroundCurrent(
      oldNativeLocal: oldNativeLocal,
      moveSeq: moveSeq,
    );
  }

  /// Перемешивает текущую очередь заново (включая shuffle, если он был выкл),
  /// оставляя текущий трек первым и не прерывая его воспроизведение.
  Future<void> reshuffleQueue({math.Random? random}) async {
    if (!_shuffleMode) {
      await applyShuffle(true, random: random);
      return;
    }
    if (_playlist.length <= 1 || isLiveStream) return;
    final oldCurIdx = currentIndex;
    final liveNative = _audioPlayer.currentIndex;
    final oldNativeLocal = (liveNative != null &&
            liveNative >= 0 &&
            liveNative < _nativeLength)
        ? liveNative
        : (oldCurIdx - _nativeOffset);

    if (_originalPlaylist.isEmpty) {
      _originalPlaylist = List<AudioTrack>.of(_playlist);
    }
    final cur =
        (oldCurIdx >= 0 && oldCurIdx < _playlist.length) ? oldCurIdx : -1;
    final snapshot = List<AudioTrack>.of(_playlist);
    final order = buildShuffleOrder(snapshot.length, cur, random: random);
    _playlist = [for (final i in order) snapshot[i]];
    if (cur >= 0) _currentIndex = 0;

    _queueMoving = true;
    final moveSeq = ++_queueMoveSeq;
    _persistQueueSnapshot();
    _notify('reshuffleQueue');
    WidgetService.playerChanged(this);

    await _reconcileNativeWindowAroundCurrent(
      oldNativeLocal: oldNativeLocal,
      moveSeq: moveSeq,
    );
  }

  /// Полностью очищает очередь воспроизведения и останавливает плеер.
  Future<void> clearQueue() async {
    if (_playlist.isEmpty) return;
    _playlist = [];
    _originalPlaylist = const [];
    _shuffleOrder = const [];
    _shufflePos = -1;
    _finishIgnoredTrackId = null;
    _radioMode = false;
    _radioUsedIds.clear();
    _repeatA = null;
    _repeatB = null;
    _currentIndex = -1;
    _lastEventIndex = -1;
    _isPlaying = false;
    _position = Duration.zero;
    _duration = Duration.zero;
    positionTick.value = Duration.zero;
    await _rebuildPlaylist();
    _notify('clearQueue');
    WidgetService.playerChanged(this);
  }

  /// 0 = выкл, 1 = все, 2 = один (индекс PlayerRepeatMode).
  Future<void> applyRepeatIndex(int mode) async {
    if (mode < 0 || mode > 2 || _repeatMode.index == mode) return;
    _repeatTouched = true;
    _repeatMode = PlayerRepeatMode.values[mode];
    _prefsStore.setString('repeat_mode', _repeatMode.name);
    _rescue?.set('repeat_mode', _repeatMode.name);
    await _applyNativeLoopMode();
    _audioHandler?.setRepeatState(mode);
    _notify('applyRepeatIndex');
    WidgetService.playerChanged(this);
  }

  void toggleShuffle() {
    unawaited(applyShuffle(!_shuffleMode));
  }

  Future<void> setSpeed(double speed) async {
    _speed = speed;
    await _audioPlayer.setSpeed(speed);
    _notify('setSpeed');
  }

  void cycleSpeed() {
    const speeds = [1.0, 1.25, 1.5, 1.75, 2.0, 0.75, 0.5];
    // indexOf по double ненадёжен (1.1000000001 != 1.1) — берём ближайшую.
    var idx = -1;
    var best = double.infinity;
    for (var i = 0; i < speeds.length; i++) {
      final d = (speeds[i] - _speed).abs();
      if (d < best) {
        best = d;
        idx = i;
      }
    }
    setSpeed(speeds[(idx + 1) % speeds.length]);
  }

  void setSleepTimer(int minutes, {bool? fadeOut, bool? untilTrackEnd}) {
    if (_lastSleepTrackFadeVolume != null) {
      _lastSleepTrackFadeVolume = null;
      unawaited(
        _audioPlayer
            .setVolume(_effectiveVolumeFor(_currentTrackId))
            .catchError((_) {}),
      );
    }
    if (fadeOut != null) _sleepFadeOut = fadeOut;
    if (untilTrackEnd != null) _sleepUntilTrackEnd = untilTrackEnd;
    _prefsStore.setBool('sleep_fade', _sleepFadeOut);
    _prefsStore.setBool('sleep_until_end', _sleepUntilTrackEnd);
    ++_sleepFadeSeq;
    _sleepWaitingTrackEnd = false;
    _lastSleepTrackFadeVolume = null;
    _sleepTimerMinutes = minutes;
    _sleepTracksRemaining = 0;
    _sleepTimer?.cancel();
    _sleepTimer = Timer(Duration(minutes: minutes), _fireSleepTimer);
    _notify('setSleepTimer');
  }

  /// F4: остановка после [tracks] дослушанных до конца треков. В отличие от
  /// минутного таймера не зависит от длины треков; ручной next() счётчик
  /// не уменьшает (это «дослушать N треков», а не «переключить N раз»).
  void setSleepTimerTracks(int tracks, {bool? fadeOut}) {
    if (_lastSleepTrackFadeVolume != null) {
      _lastSleepTrackFadeVolume = null;
      unawaited(
        _audioPlayer
            .setVolume(_effectiveVolumeFor(_currentTrackId))
            .catchError((_) {}),
      );
    }
    if (fadeOut != null) _sleepFadeOut = fadeOut;
    _prefsStore.setBool('sleep_fade', _sleepFadeOut);
    ++_sleepFadeSeq;
    _sleepWaitingTrackEnd = false;
    _lastSleepTrackFadeVolume = null;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerMinutes = 0;
    _sleepTracksRemaining = tracks.clamp(0, 99);
    _notify('setSleepTimerTracks');
  }

  /// Fade out only during the final eight seconds of the current source.
  /// Position is source-local, so seeking and playback-speed changes naturally
  /// move the fade window with the track instead of relying on wall-clock time.
  void _applySleepTrackEndFade(Duration position) {
    final duration = _audioPlayer.duration;
    if (duration == null || duration <= Duration.zero) return;
    final remaining = duration - position;
    const fadeWindow = Duration(seconds: 8);
    if (remaining > fadeWindow) {
      if (_lastSleepTrackFadeVolume != null) {
        _lastSleepTrackFadeVolume = null;
        unawaited(
          _audioPlayer
              .setVolume(_effectiveVolumeFor(_currentTrackId))
              .catchError((_) {}),
        );
      }
      return;
    }
    final ratio = (remaining.inMilliseconds / fadeWindow.inMilliseconds)
        .clamp(0.0, 1.0)
        .toDouble();
    final target = _effectiveVolumeFor(_currentTrackId) * ratio;
    if (_lastSleepTrackFadeVolume != null &&
        (_lastSleepTrackFadeVolume! - target).abs() < 0.005) {
      return;
    }
    _lastSleepTrackFadeVolume = target;
    unawaited(_audioPlayer.setVolume(target).catchError((_) {}));
  }

  /// F4: срабатывание таймера. Раньше здесь была резкая пауза — теперь
  /// по желанию дослушиваем текущий трек и уходим в плавное затухание.
  Future<void> _fireSleepTimer() async {
    _sleepTimer = null;
    if (_sleepUntilTrackEnd && _isPlaying && _playlist.isNotEmpty) {
      // Wait for the real track completion event instead of an inaccurate
      // wall-clock timer that breaks on seek, pause, or manual track change.
      _sleepTimerMinutes = 0;
      _sleepWaitingTrackEnd = true;
      _notify('setSleepTimer');
      if (_sleepFadeOut) _applySleepTrackEndFade(_audioPlayer.position);
      return;
    }
    await _stopForSleep();
  }

  Future<void> _stopForSleep({bool fadeAlreadyApplied = false}) async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerMinutes = 0;
    _sleepTracksRemaining = 0;
    _sleepWaitingTrackEnd = false;
    _lastSleepTrackFadeVolume = null;
    _notify('setSleepTimer');
    if (_sleepFadeOut && !fadeAlreadyApplied) {
      await _fadeOutAndPause();
    } else {
      await _audioPlayer.pause();
      try {
        await _audioPlayer.setVolume(_effectiveVolumeFor(_currentTrackId));
      } catch (_) {}
    }
  }

  /// Плавно (≈8 c) уводит громкость в 0 и ставит паузу, затем возвращает
  /// пользовательскую громкость — иначе следующий запуск был бы «немым».
  Future<void> _fadeOutAndPause() async {
    final seq = ++_sleepFadeSeq;
    const steps = 20;
    const stepMs = 400;
    final baseStart = _volume <= 0 ? 1.0 : _volume;
    final effectiveStart = calculateEffectiveVolume(
      baseStart,
      trackFixFor(_currentTrackId),
    );
    for (var i = steps; i >= 0; i--) {
      if (seq != _sleepFadeSeq) {
        try {
          await _audioPlayer.setVolume(_effectiveVolumeFor(_currentTrackId));
        } catch (_) {}
        return;
      }
      try {
        await _audioPlayer.setVolume(effectiveStart * (i / steps));
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: stepMs));
    }
    if (seq != _sleepFadeSeq) {
      try {
        await _audioPlayer.setVolume(_effectiveVolumeFor(_currentTrackId));
      } catch (_) {}
      return;
    }
    await _audioPlayer.pause();
    try {
      await _audioPlayer.setVolume(_effectiveVolumeFor(_currentTrackId));
    } catch (_) {}
  }

  void cancelSleepTimer() {
    ++_sleepFadeSeq;
    _lastSleepTrackFadeVolume = null;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerMinutes = 0;
    _sleepTracksRemaining = 0;
    _sleepWaitingTrackEnd = false;
    unawaited(
      _audioPlayer
          .setVolume(_effectiveVolumeFor(_currentTrackId))
          .catchError((_) {}),
    );
    _notify('cancelSleepTimer');
  }

  double get volume => _volume;
  bool get sleepFadeOut => _sleepFadeOut;
  bool get sleepUntilTrackEnd => _sleepUntilTrackEnd;
  bool get autoBalance => _autoBalance;

  /// Поправка трека, ограниченная диапазоном [0.5 … 1.6].
  double trackFixFor(int trackId) =>
      ((_trackFix[trackId] ?? 1.0)).clamp(0.5, 1.6);

  /// Включение/выключение автобаланса (persist + применение к текущему).
  Future<void> setAutoBalance(bool on) async {
    _autoBalance = on;
    _prefsStore.setBool('auto_balance', on);
    await _applyBalanceToCurrent();
    _notify('setAutoBalance');
  }

  /// Сброс выученных поправок.
  Future<void> resetBalanceFixes() async {
    _trackFix.clear();
    _prefsStore.remove('balance_fix');
    await _applyBalanceToCurrent();
    _notify('resetBalanceFixes');
  }

  /// Применить баланс к текущему треку: эталон = пользовательская
  /// громкость, итог = effective. Вызывается при старте трека и смене
  /// настроек (баланс/X-Boost).
  Future<void> _applyBalanceToCurrent() async {
    final id = _currentTrackId;
    _baseVolumeMark = _volume;
    _applyLoudness();
    try {
      await _audioPlayer.setVolume(_effectiveVolumeFor(id));
    } catch (_) {}
  }

  /// Обучение на ручной правке громкости: отклонение от эталона начала
  /// трека наполовину уходит в поправку трека. Вызывается из setVolume
  /// (финального) когда автобаланс включён и трек играет.
  void _learnFromVolumeChange(double oldMark, double newVolume, int trackId) {
    if (!_autoBalance || trackId < 0 || oldMark < 0) return;
    final delta = newVolume - oldMark;
    if (delta.abs() < 0.02) return; // шум/тап без смысла — не учим
    final cur = _trackFix[trackId] ?? 1.0;
    final next = (cur * (1 + 0.5 * delta)).clamp(0.5, 1.6);
    if ((next - cur).abs() < 0.005) return;
    _trackFix[trackId] = next;
    if (_trackFix.length > 400) {
      _trackFix.remove(_trackFix.keys.first);
    }
    _prefsStore.setString(
      'balance_fix',
      jsonEncode(_trackFix.map((k, v) => MapEntry('$k', v))),
    );
    _baseVolumeMark = newVolume;
  }

  int get _currentTrackId {
    if (_currentIndex >= 0 && _currentIndex < _playlist.length) {
      return _playlist[_currentIndex].id;
    }
    return -1;
  }

  Future<void> setVolume(double v) async {
    final oldMark = _baseVolumeMark;
    final trackId = _currentTrackId;
    _volume = v.clamp(0.0, 1.0);
    _prefsStore.setDouble('volume', _volume);
    // Учимся только на осмысленной ручной правке во время игры.
    if (_isPlaying) _learnFromVolumeChange(oldMark, _volume, trackId);
    _baseVolumeMark = _volume;
    try {
      await _audioPlayer.setVolume(_effectiveVolumeFor(trackId));
    } catch (_) {}
    _notify('setVolume');
  }

  /// Лёгкое применение громкости во время drag слайдера: без записи
  /// в prefs и без `_notify` (иначе каждый пиксель перетаскивания
  /// перестраивал бы все подписчики — тот же урок, что с SeekSlider S1).
  /// Финальное значение фиксируется обычным [setVolume] в `onChangeEnd`.
  Future<void> previewVolume(double v) async {
    _volume = v.clamp(0.0, 1.0);
    try {
      // Preview follows the same per-track correction as the committed
      // volume value. X-Boost remains a separate LoudnessEnhancer effect.
      await _audioPlayer.setVolume(_effectiveVolumeFor(_currentTrackId));
    } catch (_) {}
  }

  Future<void> addToQueueNext(AudioTrack track) => addManyToQueueNext([track]);

  /// Пакетное «играть следующими» (альбом/подборка → в очередь).
  ///
  /// Одним вызовом вставляем все источники: сохраняется ПОРЯДОК треков
  /// (последовательные `insert(cur+1, t)` разворачивали список наизнанку)
  /// и не делается N полных пересборок окна.
  Future<void> addManyToQueueNext(List<AudioTrack> tracks) async {
    if (tracks.isEmpty) return;
    if (_playlist.isEmpty) {
      await playFromPlaylist(tracks, 0);
      return;
    }
    final insertIndex = (_currentIndex + 1).clamp(0, _playlist.length);
    _playlist.insertAll(insertIndex, tracks);
    if (_originalPlaylist.isNotEmpty) {
      _originalPlaylist = [..._originalPlaylist, ...tracks];
    }

    // FIX: вставляем источники в нативный плеер без перезапуска текущего трека.
    // Раньше вызывался _rebuildPlaylist(), который делает setAudioSources(force:true)
    // и тем самым сбрасывает позицию воспроизведения — играющий трек начинал играть
    // сначала. ExoPlayer `addMediaSources` удерживает текущий трек и его позицию.
    final wasPlaying = _isPlaying;
    _switchingSource = true;
    try {
      await _audioPlayer.insertAudioSources(
        insertIndex - _nativeOffset,
        tracks.map((t) => AudioSource.uri(Uri.parse(t.uri))).toList(),
      );
      // Инвариант окна: native[i] == playlist[i + _nativeOffset]. Вставка всегда
      // попадает внутрь/на границу окна (cur+1 - offset <= nativeLength), значит
      // окно удлиняется. Без этого следующий не-force rebuild считал бы длину от
      // _playlist, видел расхождение и делал лишний setAudioSources (перезапуск).
      _nativeLength += tracks.length;
      // Массовая вставка может временно сделать native queue длиннее
      // bounded window. Оставляем текущий трек и ближайшие элементы, а
      // дальние native sources удаляем — полный queue остаётся в provider.
      await _trimNativeWindowToBound();
      // Шторка/локскрин/виджет должны узнать о новом bounded окне очереди.
      _syncAudioHandlerQueue();
    } catch (_) {
      // Фолбэк: очередь провайдера уже консистентна — пересобираем целиком.
      await _rebuildPlaylist();
    } finally {
      _lastEventIndex = _currentIndex;
      _switchingSource = false;
    }

    _persistQueueSnapshot();
    if (wasPlaying) {
      await _audioPlayer.play();
    }
    _notify('addManyToQueueNext');
    WidgetService.playerChanged(this);
  }

  /// Перемещение трека внутри очереди (drag&drop, P2).
  /// Корректирует текущий индекс, порядок shuffle и нативное окно так,
  /// чтобы играющий трек не перезапускался и не терялся.
  ///
  /// Контракт `onReorderItem` (Flutter ≥3.41): `newIndex` уже скорректирован
  /// фреймворком под удаление элемента (вычитать повторно НЕ нужно).
  Future<void> moveInQueueRaw(int oldIndex, int target) async {
    if (oldIndex < 0 || oldIndex >= _playlist.length) return;
    if (target < 0 || target >= _playlist.length) return;
    if (oldIndex == target) return;
    final wasCurrent = oldIndex == _currentIndex;
    final reordered = List<AudioTrack>.of(_playlist);
    final track = reordered.removeAt(oldIndex);
    reordered.insert(target, track);
    _playlist = reordered;
    await _afterQueueMove(oldIndex, target, wasCurrent);
  }

  /// Общая пост-обработка перемещения: текущий индекс, shuffle-раунд,
  /// нативное окно, persist + notify.
  Future<void> _afterQueueMove(
    int oldIndex,
    int target,
    bool wasCurrent,
  ) async {
    // Текущий индекс следует за играющим треком.
    if (wasCurrent) {
      _currentIndex = target;
    } else if (oldIndex < _currentIndex && target >= _currentIndex) {
      _currentIndex -= 1;
    } else if (oldIndex > _currentIndex && target <= _currentIndex) {
      _currentIndex += 1;
    }

    // Shuffle-раунд: выкидываем старую позицию и вставляем новую,
    // курсор сохраняем на том же элементе раунда.
    if (_shuffleMode && _shuffleOrder.isNotEmpty) {
      final pos = _shuffleOrder.indexOf(oldIndex);
      final curPos = _shufflePos;
      final without = _shuffleOrder.where((i) => i != oldIndex).map((i) {
        var v = i;
        if (oldIndex < i) v -= 1;
        return v;
      }).toList();
      final mapped = without.map((i) => i >= target ? i + 1 : i).toList();
      final insertPos = pos >= 0 ? pos.clamp(0, mapped.length) : mapped.length;
      mapped.insert(insertPos, target);
      _shuffleOrder = mapped;
      _shufflePos = curPos.clamp(0, mapped.isEmpty ? 0 : mapped.length - 1);
    }

    // Список уже переставлен и индекс скорректирован — состояние для UI
    // публикуем СРАЗУ, не дожидаясь нативного ответа: иначе перерисовка
    // очереди зависела бы от скорости платформенного вызова (заметный лаг).
    _queueMoving = true;
    final moveSeq = ++_queueMoveSeq;
    _persistQueueSnapshot();
    _notify('moveInQueue');
    WidgetService.playerChanged(this);

    // Нативное окно: точечно двигаем источник вместо полной пересборки.
    _switchingSource = true;
    try {
      final fromLocal = oldIndex - _nativeOffset;
      final toLocal = target - _nativeOffset;
      final fromIn = fromLocal >= 0 && fromLocal < _nativeLength;
      final toIn = toLocal >= 0 && toLocal < _nativeLength;
      if (fromIn && toIn) {
        await _audioPlayer.moveAudioSource(fromLocal, toLocal);
        _lastEventIndex = _currentIndex;
      } else {
        // Перемещение через границу окна — дешевле пересобрать,
        // позиция играющего трека сохраняется через seek в _rebuildPlaylist.
        await _rebuildPlaylist();
      }
      _syncAudioHandlerQueue();
    } catch (_) {
      await _rebuildPlaylist();
    } finally {
      _lastEventIndex = _currentIndex;
      _switchingSource = false;
      // Нативная очередь и её индекс снова согласованы — возвращаемся
      // к обычному источнику истины (индексу just_audio). Сбрасываем только
      // если за время переноса не стартовало более новое перетаскивание.
      if (moveSeq == _queueMoveSeq) _queueMoving = false;
    }
  }

  /// Сохранить текущую очередь как именованный плейлист (P2).
  /// Возвращает id плейлиста (новый или существующий при дедупе имён).
  Future<String?> saveQueueAsPlaylist(String name) async {
    if (_playlist.isEmpty) return null;
    final id = await createPlaylist(name);
    if (id == null) return null;
    final idx = _playlists.indexWhere((p) => p.id == id);
    if (idx < 0) return null;
    _playlists[idx] = _playlists[idx].copyWith(
      trackIds: _playlist.map((t) => t.id).toList(),
    );
    _playlistTracksCache.remove(id);
    await _savePlaylists();
    _notifyMediaBrowseChanged();
    _notify('saveQueueAsPlaylist');
    return id;
  }

  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= _playlist.length) return;

    // Текущий трек удалён — окно пересобираем и переходим к следующему.
    if (index == _currentIndex) {
      final wasPlaying = _isPlaying;
      final removedId = _playlist[index].id;
      _playlist.removeAt(index);
      if (_originalPlaylist.isNotEmpty) {
        final origIdx = _originalPlaylist.indexWhere((t) => t.id == removedId);
        if (origIdx >= 0) {
          _originalPlaylist = List<AudioTrack>.of(_originalPlaylist)
            ..removeAt(origIdx);
        }
      }
      _repeatA = null;
      _repeatB = null;
      if (_playlist.isEmpty) {
        _currentIndex = -1;
        _lastEventIndex = -1;
        _position = Duration.zero;
        _duration = Duration.zero;
        positionTick.value = Duration.zero;
        await _rebuildPlaylist();
        _notify('removeFromQueue');
        WidgetService.playerChanged(this);
        return;
      }
      if (_currentIndex >= _playlist.length) {
        _currentIndex = 0;
      }
      _position = Duration.zero;
      positionTick.value = Duration.zero;
      final nextTrack = _playlist[_currentIndex];
      _duration = Duration(milliseconds: nextTrack.duration);
      await _rebuildPlaylist();
      if (wasPlaying) {
        await _applyBalanceToCurrent();
        _lastHistoryTrackId = nextTrack.id;
        _recordHistory(nextTrack);
      }
      _audioHandler?.setFavoriteState(isFavorite(nextTrack.id));
      _notify('removeFromQueue');
      WidgetService.playerChanged(this);
      return;
    }

    final removedId = _playlist[index].id;
    _playlist.removeAt(index);
    if (_originalPlaylist.isNotEmpty) {
      final origIdx = _originalPlaylist.indexWhere((t) => t.id == removedId);
      if (origIdx >= 0) {
        _originalPlaylist = List<AudioTrack>.of(_originalPlaylist)
          ..removeAt(origIdx);
      }
    }

    // B3: удаление «не текущего» трека — БЕЗ пересборки окна
    // (setAudioSources + seek давали слышимый разрыв). Правим нативную
    // последовательность точечно, держа инвариант:
    //   native[i] == playlist[i + _nativeOffset], _nativeLength == native.length
    final local = index - _nativeOffset;
    final inWindow = local >= 0 && local < _nativeLength;
    if (!inWindow) {
      // Индекс вне окна (далёкий хвост очереди) — дешевле пересобрать.
      if (index < _currentIndex) _currentIndex -= 1;
      await _rebuildPlaylist();
      _persistQueueSnapshot();
      _notify('removeFromQueue');
      WidgetService.playerChanged(this);
      return;
    }

    if (index < _currentIndex) _currentIndex -= 1;
    _switchingSource = true;
    try {
      await _audioPlayer.removeAudioSourceAt(local);
      // Инвариант сохраняется без сдвига offset: после удаления внутри окна
      // нативные элементы снова равны newPlaylist[off .. off+n-2], т.е. окно
      // просто укорачивается на 1. ExoPlayer сам сдвигает индекс текущего
      // трека, поэтому provider-индекс уменьшаем ровно на 1 (сделано выше).
      _nativeLength -= 1;
      _lastEventIndex = _currentIndex;
      _syncAudioHandlerQueue();
    } catch (_) {
      await _rebuildPlaylist();
    } finally {
      _switchingSource = false;
    }

    _persistQueueSnapshot();
    _notify('removeFromQueue');
    WidgetService.playerChanged(this);
  }

  Future<void> _rebuildPlaylist() async {
    // Очередь меняется только через этот метод — снимок для resume держим тут.
    _persistQueueSnapshot();
    // Гард обязателен: setAudioSources сбрасывает нативный индекс в 0,
    // и без подавления устаревшее событие перезапишет _currentIndex,
    // после чего UI/очередь/шторка/виджеты расходятся с реальностью.
    _switchingSource = true;
    try {
      if (_playlist.isEmpty) {
        _nativeOffset = 0;
        _nativeLength = 0;
        await _audioPlayer.stop();
        _syncAudioHandlerQueue();
        return;
      }
      await _buildNativeSlice(
        _currentIndex >= 0 ? _currentIndex : 0,
        force: true,
      );
      _syncAudioHandlerQueue();
      if (_currentIndex >= 0) {
        await _audioPlayer.seek(
          _position,
          index: _currentIndex - _nativeOffset,
        );
        if (_isPlaying) await _audioPlayer.play();
      }
    } catch (_) {
      // Очередь провайдера уже консистентна; ошибка нативного плеера
      // не должна ронять UI — состояние досинхронизируется следующим событием.
    } finally {
      // Гасим эхо пересборки: следующее событие с текущим нативным
      // индексом не должно трактоваться как смена трека.
      _lastEventIndex = _currentIndex;
      _switchingSource = false;
    }
  }

  static const Map<String, List<double>> _eqPresetGains = {
    'Flat (Стандарт)': [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
    'X-Bass': [9, 7, 5, 3, 1, 0, 0, 0, 0, 0],
    'Bass Boost': [8, 7, 5, 3, 1, 0, 0, 0, 0, 0],
    'Treble Boost': [0, 0, 0, 0, 0, 1, 3, 5, 7, 8],
    'X-Wide': [2, 3, 4, 3, 0, 0, 3, 4, 3, 2],
    'Reverb': [2, 2, 1, 0, 0, 0, 0, 1, 1, 2],
    'Rock': [5, 4, 2, 1, 0, -1, 1, 2, 4, 5],
    'Pop': [-1, 1, 3, 4, 5, 4, 2, 0, -1, -2],
    'Jazz': [4, 3, 1, 1, 0, -1, 0, 1, 3, 4],
    'Classical': [5, 4, 3, 2, 1, 0, 0, 1, 2, 3],
    'Electronic': [6, 5, 2, 0, -1, 1, 3, 5, 6, 5],
    'Hip-Hop': [7, 6, 4, 2, 1, 0, 0, 1, 2, 3],
    'Acoustic': [3, 2, 1, 1, 0, 0, 1, 2, 2, 1],
    'Dance': [6, 5, 3, 2, 1, 0, 1, 2, 3, 4],
    'Bass & Treble': [8, 6, 4, 2, 0, -2, 0, 2, 4, 6],
    'Vocal Clarity': [0, -1, 0, 2, 4, 5, 4, 2, 1, 0],
    'Classic Rock': [6, 5, 4, 2, 1, 0, 1, 2, 3, 4],
    'Soft Rock': [3, 2, 1, 0, 0, 1, 2, 2, 1, 1],
    'Reggae': [3, 2, 0, 0, 2, 3, 2, 1, 1, 0],
    'Soul': [3, 2, 1, 0, 0, 1, 2, 3, 3, 2],
    'Country': [2, 2, 1, 1, 0, 0, 1, 2, 2, 1],
    'Lounge': [0, 0, 1, 2, 2, 1, 0, 0, 0, 0],
    'Piano': [4, 3, 2, 1, 0, 0, 1, 2, 2, 1],
    'Opera': [4, 3, 2, 0, -1, 0, 2, 3, 4, 5],
  };

  static List<double> eqGainsFor(String name) =>
      List.from(_eqPresetGains[name] ?? const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);

  static List<double> _resampleGains(List<double> gains, int count) {
    if (count == gains.length) return List.from(gains);
    if (count <= 0) return const [];
    if (gains.isEmpty) return List.filled(count, 0);
    if (count == 1) return [gains[gains.length ~/ 2]];
    final result = <double>[];
    for (var i = 0; i < count; i++) {
      final pos = (gains.length - 1) * i / (count - 1);
      final low = pos.floor();
      final high = (low + 1).clamp(0, gains.length - 1);
      final frac = pos - low;
      result.add(gains[low] + (gains[high] - gains[low]) * frac);
    }
    return result;
  }

  String? _lastEqApplied;

  String _eqSignature(String name) {
    final custom = name == customEqPresetName
        ? _customEqGains.map((v) => v.toStringAsFixed(1)).join(',')
        : '';
    return '$_equalizerEnabled|$name|$custom';
  }

  Future<void> _applyEqualizerPreset(String name, {bool force = false}) async {
    // Kill-switch сухого тракта + гейт повторного применения
    // (10 setGain подряд на каждый ready давали щелчок в начале трека).
    if (debugNoAudioEffects) return;
    final sig = _eqSignature(name);
    if (!force && sig == _lastEqApplied) return;
    _lastEqApplied = sig;
    try {
      if (!_equalizerEnabled) {
        await _equalizer
            .setEnabled(false)
            .timeout(const Duration(seconds: 2));
        return;
      }
      final gains = name == customEqPresetName
          ? _customEqGains
          : (_eqPresetGains[name] ??
              _eqPresetGains['Flat (Стандарт)'] ??
              const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
      final params =
          await _equalizer.parameters.timeout(const Duration(seconds: 2));
      final bands = params.bands;
      final target = _resampleGains(gains, bands.length);
      for (var i = 0; i < bands.length; i++) {
        final clamped =
            target[i].clamp(params.minDecibels, params.maxDecibels).toDouble();
        await bands[i]
            .setGain(clamped)
            .timeout(const Duration(seconds: 2));
      }
      await _equalizer.setEnabled(true).timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  void setEqualizerPreset(String name) {
    _equalizerPreset = name;
    if (!_equalizerEnabled) {
      _equalizerEnabled = true;
      _prefsStore.setBool('eq_enabled', true);
    }
    _prefsStore.setString('eq_preset', name);
    unawaited(_applyEqualizerPreset(name));
    _notify('setEqualizerPreset');
  }

  Future<void> setEqualizerEnabled(bool enabled) async {
    if (_equalizerEnabled == enabled) return;
    _equalizerEnabled = enabled;
    _prefsStore.setBool('eq_enabled', enabled);
    unawaited(_applyEqualizerPreset(_equalizerPreset, force: true));
    _notify('setEqualizerEnabled');
  }

  /// Мгновенное применение одной полосы во время перетаскивания ползунка
  /// (без лишней записи в SharedPreferences и глобального notify на каждый пиксель).
  Future<void> previewCustomEqualizerBand(int bandIndex, double gainDb) async {
    if (bandIndex < 0 || bandIndex >= _customEqGains.length) return;
    final updated = List<double>.of(_customEqGains);
    updated[bandIndex] = gainDb.clamp(-12.0, 12.0);
    _customEqGains = updated;
    _equalizerPreset = customEqPresetName;
    if (_equalizerEnabled) {
      unawaited(_applyEqualizerPreset(customEqPresetName, force: true));
    }
  }

  /// Сохраняет все 10 полос пользовательского пресета «Свой (Custom)» и включает EQ.
  Future<void> setCustomEqualizerGains(List<double> gains) async {
    _customEqGains = List<double>.generate(
      10,
      (i) => i < gains.length ? gains[i].clamp(-12.0, 12.0) : 0.0,
    );
    _equalizerPreset = customEqPresetName;
    if (!_equalizerEnabled) {
      _equalizerEnabled = true;
      _prefsStore.setBool('eq_enabled', true);
    }
    _prefsStore.setString('eq_preset', customEqPresetName);
    _prefsStore.setString(
      'eq_custom_gains',
      jsonEncode(
        _customEqGains.map((v) => double.parse(v.toStringAsFixed(1))).toList(),
      ),
    );
    unawaited(_applyEqualizerPreset(customEqPresetName, force: true));
    _notify('setCustomEqualizerGains');
  }

  void toggleXBoost() {
    _xBoost = !_xBoost;
    _xBoostTouched = true;
    _prefsStore.setBool('x_boost', _xBoost);
    _rescue?.set('x_boost', _xBoost);
    if (debugNoAudioEffects) {
      _notify('toggleXBoost');
      return;
    }
    _applyLoudness();
    _notify('toggleXBoost');
  }

  /// Единственный путь для усиления через AndroidLoudnessEnhancer:
  /// X-Boost. Поправка отдельного трека применяется отдельно через
  /// setVolume(), чтобы не получить двойное усиление.
  void _applyLoudness() {
    try {
      _loudness.setEnabled(_xBoost);
      _loudness.setTargetGain(_xBoost ? 6.0 : 0.0);
    } catch (_) {}
  }

  /// Итоговая пользовательская громкость с учётом выученной поправки трека.
  /// Поправка применяется только при включённом автобалансе. X-Boost сюда
  /// НЕ входит: он применяется отдельно через LoudnessEnhancer.
  double _effectiveVolumeFor(int trackId) => calculateEffectiveVolume(
        _volume,
        _autoBalance ? trackFixFor(trackId) : 1.0,
      );

  void tapRepeatAB() {
    if (_repeatA == null) {
      _repeatA = _position;
      _repeatB = null;
    } else if (_repeatB == null) {
      if (_position > _repeatA!) {
        _repeatB = _position;
      } else {
        _repeatA = null;
      }
    } else {
      _repeatA = null;
      _repeatB = null;
    }
    _notify('tapRepeatAB');
  }

  void clearRepeatAB() {
    _repeatA = null;
    _repeatB = null;
    _notify('clearRepeatAB');
  }

  @override
  void dispose() {
    _disposed = true;
    _mediaStoreRefreshTimer?.cancel();
    _autoOrganizerTimer?.cancel();
    _mediaStoreSubscription?.cancel();
    _sleepTimer?.cancel();
    _noisySub?.cancel();
    _sessionEventSub?.cancel();
    _deviceSub?.cancel();
    // Раньше подписки из _init() не отменялись вовсе: при уничтожении
    // провайдера они продолжали дергать колбэки и писать в positionTick.
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    positionTick.dispose();
    _audioPlayer.dispose();
    super.dispose();
  }
}

/// Плоское представление [SongModel] для передачи между изолятами.
/// Только примитивы и строки — такие Map гарантированно sendable, поэтому
/// объект плагина не нужно «пересылать» между изолятами.
Map<dynamic, dynamic> _songToRaw(SongModel song) => {
      'id': song.id,
      'title': song.title,
      'artist': song.artist,
      'album': song.album,
      'uri': song.uri,
      'duration': song.duration,
      'size': song.size,
      'dateAdded': song.dateAdded,
      'dateModified': song.dateModified,
      'data': song.data,
      'albumId': song.albumId,
    };

import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/providers/player_provider.dart';
import 'package:audio_player/services/audio_handler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockAudioBackend {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final channels = <MethodChannel>[];
  final sources = <String>[];
  String? id;
  int index = 0;
  bool playing = false;
  double speed = 1.0;
  double volume = 1.0;
  final volumes = <double>[];

  void handle(String name, Future<Object?> Function(MethodCall) callback) {
    final channel = MethodChannel(name);
    channels.add(channel);
    messenger.setMockMethodCallHandler(channel, callback);
  }

  void install() {
    handle('com.ryanheise.audio_session', (call) async {
      if (call.method == 'getConfiguration') return null;
      if (call.method == 'setActive') return true;
      return null;
    });
    handle('com.ryanheise.just_audio.methods', (call) async {
      if (call.method == 'init') {
        id = (call.arguments as Map)['id'] as String;
        handle('com.ryanheise.just_audio.events.$id', (_) async => null);
        handle('com.ryanheise.just_audio.data.$id', (_) async => null);
        handle('com.ryanheise.just_audio.methods.$id', invoke);
      }
      return <String, Object?>{};
    });
  }

  void emit({int processingState = 3, int positionMs = 0}) {
    if (id == null) return;
    messenger.handlePlatformMessage(
      'com.ryanheise.just_audio.events.$id',
      const StandardMethodCodec().encodeSuccessEnvelope({
        'processingState': processingState,
        'updateTime': DateTime.now().millisecondsSinceEpoch,
        'updatePosition': positionMs,
        'bufferedPosition': 180000,
        'duration': 180000,
        'currentIndex': index,
      }),
      (_) {},
    );
  }

  void emitData() {
    if (id == null) return;
    messenger.handlePlatformMessage(
      'com.ryanheise.just_audio.data.$id',
      const StandardMethodCodec().encodeSuccessEnvelope({
        'playing': playing,
        'volume': volume,
        'speed': speed,
        'pitch': 1.0,
        'loopMode': 0,
        'shuffleMode': 0,
      }),
      (_) {},
    );
  }

  Future<Object?> invoke(MethodCall call) async {
    final args = (call.arguments as Map?) ?? {};
    switch (call.method) {
      case 'androidEqualizerGetParameters':
        return {
          'parameters': {
            'minDecibels': -15.0,
            'maxDecibels': 15.0,
            'bands': <Object>[],
          },
        };
      case 'load':
        final source = args['audioSource'] as Map;
        sources
          ..clear()
          ..addAll(
            (source['children'] as List).map((s) => (s as Map)['uri'] as String),
          );
        index = (args['initialIndex'] as int?) ?? 0;
        emit();
        return {'duration': 180000};
      case 'seek':
        index = (args['index'] as int?) ?? index;
        emit(positionMs: (args['position'] as int?) ?? 0);
      case 'play':
        playing = true;
        emitData();
      case 'pause':
        playing = false;
        emitData();
      case 'setSpeed':
        speed = (args['speed'] as num?)?.toDouble() ?? 1.0;
        emitData();
      case 'setVolume':
        volume = (args['volume'] as num?)?.toDouble() ?? 1.0;
        volumes.add(volume);
        emitData();
    }
    return <String, Object?>{};
  }

  void dispose() {
    for (final channel in channels) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  }
}

AudioTrack _track(int id) => AudioTrack(
  id: id,
  title: 'Track $id',
  artist: 'Artist $id',
  album: 'Album',
  uri: 'file:///music/$id.mp3',
  duration: 180000,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MockAudioBackend backend;
  late PlayerProvider provider;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    backend = _MockAudioBackend()..install();
    provider = PlayerProvider(prefsFuture: SharedPreferences.getInstance());
    await provider.ready;
  });

  tearDown(() async {
    provider.dispose();
    backend.dispose();
  });

  test('renameQueueSnapshot deduplicates safely without RangeError', () async {
    await provider.playFromPlaylist([_track(1)], 0);
    provider.saveQueueSnapshot('A');

    await provider.playFromPlaylist([_track(2)], 0);
    provider.saveQueueSnapshot('B');

    await provider.playFromPlaylist([_track(3)], 0);
    provider.saveQueueSnapshot('C');

    // Queue snapshots are inserted at index 0, so list order is [C, B, A].
    // Renaming the later item 'A' (index 2) to 'C' (index 0) previously threw
    // RangeError after removeWhere shrank the list.
    provider.renameQueueSnapshot('A', 'C');

    final names = provider.queueSnapshots.map((s) => s.name).toList();
    expect(names, containsAll(['B', 'C']));
    expect(names.length, 2);
    final renamed = provider.queueSnapshots.firstWhere((s) => s.name == 'C');
    expect(renamed.trackIds, [1]);
  });

  test('ignoring the current track can let it finish first', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    await provider.addIgnoreRuleForTrack(
      provider.playlist.first,
      keepCurrentPlaying: true,
    );

    expect(provider.playlist.map((t) => t.id), [1, 2]);
    expect(provider.currentTrack?.id, 1);

    // Автопереход на следующий трек: скрытый текущий убирается из очереди.
    backend.index = 1;
    backend.emit();
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(provider.playlist.map((t) => t.id), [2]);
    expect(provider.currentTrack?.id, 2);
  });

  test('disabling the rule keeps the finishing track in the queue', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    await provider.addIgnoreRuleForTrack(
      provider.playlist.first,
      keepCurrentPlaying: true,
    );
    await provider.setIgnoreRuleEnabled(provider.ignoreRules.single.id, false);

    backend.index = 1;
    backend.emit();
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(provider.playlist.map((t) => t.id), [1, 2]);
    expect(provider.currentTrack?.id, 2);
  });

  test('ignoring the current track stops it when asked', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    await provider.addIgnoreRuleForTrack(provider.playlist.first);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(provider.playlist.map((t) => t.id), [2]);
    expect(provider.currentTrack?.id, 2);
  });

  test('Repeat A-B clears when switching to a different track', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    provider.tapRepeatAB();
    expect(provider.repeatA, isNotNull);

    await provider.playAt(1);
    expect(provider.repeatA, isNull);
    expect(provider.repeatB, isNull);
  });

  test('removeFromQueue notifies when last track is removed and preserves pause state', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    await provider.togglePlay(); // pause
    await Future<void>.delayed(Duration.zero);
    expect(provider.isPlaying, isFalse);

    var notifications = 0;
    provider.addListener(() => notifications++);

    await provider.removeFromQueue(0);
    await Future<void>.delayed(Duration.zero);

    expect(provider.playlist.map((t) => t.id), [2]);
    expect(provider.currentTrack?.id, 2);
    expect(provider.isPlaying, isFalse);
    expect(notifications, greaterThan(0));

    final beforeEmptyNotify = notifications;
    await provider.removeFromQueue(0);
    await Future<void>.delayed(Duration.zero);

    expect(provider.playlist, isEmpty);
    expect(provider.currentTrack, isNull);
    expect(notifications, greaterThan(beforeEmptyNotify));
  });

  test('sleepTimer untilTrackEnd stops at the next source boundary', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    await Future<void>.delayed(Duration.zero);
    expect(provider.isPlaying, isTrue);

    provider.setSleepTimer(0, fadeOut: false, untilTrackEnd: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(provider.sleepWaitingTrackEnd, isTrue);
    expect(provider.sleepTimerActive, isTrue);

    // The first source ends and the native concatenated player advances to
    // track 2. ProcessingState remains ready because the playlist continues.
    backend.index = 1;
    backend.emit(positionMs: 0);
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(provider.currentTrack?.id, 2);
    expect(provider.sleepWaitingTrackEnd, isFalse);
    expect(provider.sleepTimerActive, isFalse);
    expect(provider.isPlaying, isFalse);
    expect(backend.playing, isFalse);
  });

  test('sleepTimer untilTrackEnd detects a LoopMode.one boundary', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    await provider.applyRepeatIndex(2);
    await Future<void>.delayed(Duration.zero);

    provider.setSleepTimer(0, fadeOut: false, untilTrackEnd: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(provider.sleepWaitingTrackEnd, isTrue);

    // LoopMode.one keeps the same currentIndex. just_audio reports its
    // end-and-restart as an autoAdvance position discontinuity.
    backend.emit(positionMs: 170000);
    await Future<void>.delayed(Duration.zero);
    backend.emit(positionMs: 0);
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(provider.currentTrack?.id, 1);
    expect(provider.sleepWaitingTrackEnd, isFalse);
    expect(provider.sleepTimerActive, isFalse);
    expect(provider.isPlaying, isFalse);
    expect(backend.playing, isFalse);
  });

  test('sleepTimer untilTrackEnd fades before the boundary and restores volume after pause', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    await Future<void>.delayed(Duration.zero);

    provider.setSleepTimer(0, fadeOut: true, untilTrackEnd: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(provider.sleepWaitingTrackEnd, isTrue);

    // Move into the final four seconds of source 1. The fade must be applied
    // before the player advances, not after track 2 has started.
    backend.emit(positionMs: 176000);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(backend.volume, lessThan(1.0));
    expect(backend.volumes.any((v) => v < 0.99), isTrue);

    backend.index = 1;
    backend.emit(positionMs: 0);
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(provider.isPlaying, isFalse);
    expect(backend.playing, isFalse);
    expect(backend.volume, closeTo(1.0, 0.001));
  });

  test('sleepTimerTracks counts each source transition and stops after N tracks', () async {
    await provider.playFromPlaylist([_track(1), _track(2)], 0);
    await Future<void>.delayed(Duration.zero);
    provider.setSleepTimerTracks(2, fadeOut: false);

    backend.index = 1;
    backend.emit(positionMs: 0);
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(provider.sleepTracksRemaining, 1);
    expect(provider.sleepTimerActive, isTrue);
    expect(provider.isPlaying, isTrue);

    // The final source has no next index, so completed remains the fallback.
    backend.emit(processingState: 4);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(provider.sleepTracksRemaining, 0);
    expect(provider.sleepTimerActive, isFalse);
    expect(provider.isPlaying, isFalse);
    expect(backend.playing, isFalse);
  });

  test('sleepTimer untilTrackEnd also stops at the end of the final source', () async {
    await provider.playFromPlaylist([_track(1)], 0);
    await Future<void>.delayed(Duration.zero);
    expect(provider.isPlaying, isTrue);

    provider.setSleepTimer(0, fadeOut: false, untilTrackEnd: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(provider.sleepWaitingTrackEnd, isTrue);

    // No next item exists, so the whole sequence reaches completed.
    backend.emit(processingState: 4);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(provider.sleepWaitingTrackEnd, isFalse);
    expect(provider.sleepTimerActive, isFalse);
    expect(provider.isPlaying, isFalse);
    expect(backend.playing, isFalse);
  });

  test('PlayerAudioHandler updates playbackState speed on speed changes', () async {
    final player = AudioPlayer();
    addTearDown(player.dispose);

    final handler = PlayerAudioHandler(
      player,
      onToggleRepeat: () {},
      onToggleShuffle: () {},
      onToggleFavorite: () {},
      onNext: () async {},
      onPrevious: () async {},
      onPlayAt: (_) async {},
      onApplyShuffle: (_) async {},
      onApplyRepeat: (_) async {},
      ensureLibraryLoaded: () async {},
      getLibraryTracks: () => const [],
      getFavoriteTracks: () => const [],
      getRecentTracks: () => const [],
      getPlaylists: () => const [],
      getPlaylistTracks: (_) => const [],
      onPlayTrackById: (_) async {},
    );

    await player.setSpeed(1.5);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(handler.playbackState.value.speed, 1.5);
  });
}

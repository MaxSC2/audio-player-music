import 'dart:io';
import 'dart:math' as math;

import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/providers/player_provider.dart';
import 'package:audio_player/services/duplicate_scanner.dart';
import 'package:audio_player/services/media_hash_cache.dart';
import 'package:audio_player/widgets/queue_sheet.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ShuffleMockAudioBackend {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final channels = <MethodChannel>[];
  final sources = <String>[];
  String? id;
  int index = 0;
  int positionMs = 0;
  bool playing = false;
  int loads = 0;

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

  void emit({int processingState = 3, int? overridePositionMs}) {
    if (id == null) return;
    if (overridePositionMs != null) {
      positionMs = overridePositionMs;
    }
    messenger.handlePlatformMessage(
      'com.ryanheise.just_audio.events.$id',
      const StandardMethodCodec().encodeSuccessEnvelope({
        'processingState': processingState,
        'updateTime': DateTime.now().millisecondsSinceEpoch,
        'updatePosition': positionMs * 1000, // just_audio native event micros
        'bufferedPosition': 180000000,
        'duration': 180000000,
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
        'volume': 1.0,
        'speed': 1.0,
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
        loads++;
        final source = args['audioSource'] as Map;
        sources
          ..clear()
          ..addAll(
            (source['children'] as List).map((s) => (s as Map)['uri'] as String),
          );
        index = (args['initialIndex'] as int?) ?? 0;
        positionMs = ((args['initialPosition'] as int?) ?? 0) ~/ 1000;
        emit();
        return {'duration': 180000000};
      case 'seek':
        index = (args['index'] as int?) ?? index;
        final posMicros = args['position'] as int?;
        if (posMicros != null) {
          positionMs = posMicros ~/ 1000;
        }
        emit();
      case 'play':
        playing = true;
        emitData();
      case 'pause':
        playing = false;
        emitData();
      case 'concatenatingRemoveRange':
        final start = args['startIndex'] as int;
        final end = args['endIndex'] as int;
        if (start < end && start >= 0 && end <= sources.length) {
          final active =
              (index >= 0 && index < sources.length) ? sources[index] : null;
          sources.removeRange(start, end);
          if (active != null) {
            final found = sources.indexOf(active);
            if (found >= 0) index = found;
          }
          emit();
        }
      case 'concatenatingInsertAll':
        final insertIdx = (args['index'] as int).clamp(0, sources.length);
        final children = (args['children'] as List)
            .map((s) => (s as Map)['uri'] as String)
            .toList();
        final active =
            (index >= 0 && index < sources.length) ? sources[index] : null;
        sources.insertAll(insertIdx, children);
        if (active != null) {
          final found = sources.indexOf(active);
          if (found >= 0) index = found;
        }
        emit();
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
      uri: 'file:///music/track_$id.mp3',
      duration: 180000,
    );

Future<void> _pumpQueueFrames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Shuffle queue permutation & native window sync', () {
    late _ShuffleMockAudioBackend backend;
    late PlayerProvider provider;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      backend = _ShuffleMockAudioBackend()..install();
      provider = PlayerProvider(prefsFuture: SharedPreferences.getInstance());
      await provider.ready;
    });

    tearDown(() async {
      provider.dispose();
      backend.dispose();
    });

    test(
      'applyShuffle(true) reorders playlist immediately without reloading current track and autoAdvance follows shuffled order',
      () async {
        final tracks = List.generate(12, _track);
        await provider.playFromPlaylist(tracks, 4);
        expect(provider.currentTrack?.id, 4);
        expect(backend.loads, 1);

        await provider.applyShuffle(true, random: math.Random(7));

        expect(provider.shuffleMode, isTrue);
        // Playing track moves to index 0 without restarting (loads stays 1).
        expect(provider.currentIndex, 0);
        expect(provider.currentTrack?.id, 4);
        expect(backend.loads, 1);

        final shuffledIds = provider.playlist.map((t) => t.id).toList();
        expect(shuffledIds.first, 4);
        expect(shuffledIds.toSet(), tracks.map((t) => t.id).toSet());
        expect(shuffledIds, isNot(equals(tracks.map((t) => t.id).toList())));

        // Native window sources match the shuffled queue so gapless autoAdvance
        // plays playlist[1], not old sequential track 5.
        expect(
          backend.sources,
          provider.playlist.map((t) => t.uri).toList(),
        );

        backend.index = 1;
        backend.emit(overridePositionMs: 0);
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(provider.currentIndex, 1);
        expect(provider.currentTrack?.id, shuffledIds[1]);
      },
    );

    test(
      'applyShuffle(false) restores original unshuffled order and preserves active track',
      () async {
        final tracks = List.generate(10, _track);
        await provider.playFromPlaylist(tracks, 3);
        await provider.applyShuffle(true, random: math.Random(11));

        // Advance to second shuffled track.
        await provider.next();
        final activeId = provider.currentTrack!.id;

        final loadsBeforeRestore = backend.loads;
        await provider.applyShuffle(false);

        expect(provider.shuffleMode, isFalse);
        expect(
          provider.playlist.map((t) => t.id).toList(),
          tracks.map((t) => t.id).toList(),
        );
        expect(provider.currentTrack?.id, activeId);
        expect(provider.currentIndex, activeId);
        expect(backend.loads, loadsBeforeRestore);
        expect(
          backend.sources,
          tracks.map((t) => t.uri).toList(),
        );
      },
    );

    test(
      'playFromPlaylist while shuffleMode is ON puts startIndex first and shuffles rest',
      () async {
        final tracks = List.generate(15, _track);
        await provider.applyShuffle(true, random: math.Random(3));
        await provider.playFromPlaylist(tracks, 6);

        expect(provider.shuffleMode, isTrue);
        expect(provider.currentIndex, 0);
        expect(provider.currentTrack?.id, 6);
        expect(provider.playlist.first.id, 6);
        expect(
          provider.playlist.map((t) => t.id).toList(),
          isNot(equals(tracks.map((t) => t.id).toList())),
        );

        // Turning shuffle off restores original album/folder order.
        await provider.applyShuffle(false);
        expect(
          provider.playlist.map((t) => t.id).toList(),
          tracks.map((t) => t.id).toList(),
        );
        expect(provider.currentTrack?.id, 6);
        expect(provider.currentIndex, 6);
      },
    );

    test('playShuffled activates shuffleMode and clearQueue empties playlist',
        () async {
      final tracks = List.generate(10, _track);
      expect(provider.shuffleMode, isFalse);

      await provider.playShuffled(tracks, random: math.Random(99));
      expect(provider.shuffleMode, isTrue);
      expect(provider.playlist.length, 10);
      expect(
        provider.playlist.map((t) => t.id).toList(),
        isNot(equals(tracks.map((t) => t.id).toList())),
      );

      await provider.clearQueue();
      expect(provider.playlist, isEmpty);
      expect(provider.currentTrack, isNull);
    });

    test(
      'playTrackAtPosition loads track first and preserves bookmark position',
      () async {
        final tracks = List.generate(4, _track);
        await provider.playFromPlaylist(tracks, 0);

        await provider.playTrackAtPosition(
          tracks[2],
          const Duration(seconds: 47),
        );

        expect(provider.currentTrack?.id, 2);
        expect(backend.positionMs, 47000);
      },
    );
  });

  testWidgets(
    'QueueSheet renders Shuffle, Clear and Remove controls on 320x640 and updates list on Shuffle tap',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      SharedPreferences.setMockInitialValues({});
      final backend = _ShuffleMockAudioBackend()..install();
      addTearDown(backend.dispose);

      final player = PlayerProvider();
      addTearDown(player.dispose);

      final tracks = List.generate(8, _track);
      await tester.runAsync(() => player.playFromPlaylist(tracks, 2));
      await tester.runAsync(() => player.player.pause());

      await tester.pumpWidget(
        ChangeNotifierProvider<PlayerProvider>.value(
          value: player,
          child: const MaterialApp(home: Scaffold(body: QueueSheet())),
        ),
      );
      await _pumpQueueFrames(tester);

      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.shuffle_rounded), findsOneWidget);
      expect(find.byIcon(Icons.delete_sweep_rounded), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsWidgets);

      await tester.runAsync(() => player.applyShuffle(true, random: math.Random(5)));
      await _pumpQueueFrames(tester);

      expect(tester.takeException(), isNull);
      expect(player.shuffleMode, isTrue);
      expect(player.playlist.first.id, 2);
    },
  );

  test(
    'MediaHashCache invalidates stale SHA-256 on in-place file edit even when dateModified is null',
    () async {
      final dir = await Directory.systemTemp.createTemp('neonwave_hash_mtime_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      final fileA = File('${dir.path}/a.mp3');
      final fileB = File('${dir.path}/b.mp3');
      final bytes = List<int>.filled(1024 * 1024, 7);
      await fileA.writeAsBytes(bytes, flush: true);
      await fileB.writeAsBytes(bytes, flush: true);

      final trackA = AudioTrack(
        id: 1,
        title: 'Dup',
        artist: 'Artist',
        uri: 'content://media/external/audio/media/1',
        duration: 120000,
        size: bytes.length,
        dateAdded: 1000,
        data: fileA.path,
      );
      final trackB = AudioTrack(
        id: 2,
        title: 'Dup',
        artist: 'Artist',
        uri: 'content://media/external/audio/media/2',
        duration: 120000,
        size: bytes.length,
        dateAdded: 1000,
        data: fileB.path,
      );

      Future<String?> hasher(AudioTrack t) async =>
          sha256.convert(await File(t.data!).readAsBytes()).toString();

      final cache = MediaHashCache.inMemory();
      final first = await scanDuplicateReport(
        tracks: [trackA, trackB],
        hasher: hasher,
        cache: cache,
      );
      expect(first!.exactGroups, hasLength(1));

      // Ensure filesystem mtime advances and modify 1 byte at offset 256 KiB
      // (between quick-hash sample blocks) without changing size or dateModified.
      final modified = List<int>.from(bytes);
      modified[256 * 1024] = 99;
      await fileB.writeAsBytes(modified, flush: true);
      await fileB.setLastModified(
        DateTime.now().add(const Duration(seconds: 2)),
      );

      final second = await scanDuplicateReport(
        tracks: [trackA, trackB],
        hasher: hasher,
        quickHasher: (_) async => 'identical-quick-sample',
        cache: cache,
      );
      expect(second!.exactGroups, isEmpty);
    },
  );
}

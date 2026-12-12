import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/providers/player_provider.dart';
import 'package:audio_player/state/palette_controller.dart';
import 'package:audio_player/widgets/equalizer_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MinimalAudioBackend {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final channels = <MethodChannel>[];
  String? id;
  bool eqEnabled = false;
  final bandGains = <int, double>{};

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

  Future<Object?> invoke(MethodCall call) async {
    final args = (call.arguments as Map?) ?? {};
    switch (call.method) {
      case 'androidEqualizerGetParameters':
        return {
          'parameters': {
            'minDecibels': -15.0,
            'maxDecibels': 15.0,
            'bands': List.generate(
              5,
              (i) => {
                'index': i,
                'lowerFrequency': 60.0 * (i + 1),
                'upperFrequency': 120.0 * (i + 1),
                'centerFrequency': 90.0 * (i + 1),
                'gain': bandGains[i] ?? 0.0,
              },
            ),
          },
        };
      case 'androidEqualizerBandSetGain':
        final idx = (args['bandIndex'] as num?)?.toInt() ?? 0;
        final gain = (args['gain'] as num?)?.toDouble() ?? 0.0;
        bandGains[idx] = gain;
      case 'audioEffectSetEnabled':
        eqEnabled = args['enabled'] == true;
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

  group('10-band Equalizer, Offline Metadata & JSON Profile Backup', () {
    late _MinimalAudioBackend backend;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      backend = _MinimalAudioBackend()..install();
    });

    tearDown(() {
      backend.dispose();
    });

    test('custom 10-band EQ gains and enable toggle persist across restart',
        () async {
      final provider =
          PlayerProvider(prefsFuture: SharedPreferences.getInstance());
      await provider.ready;

      final custom = [6.0, 4.0, 2.0, 0.0, -1.0, -2.0, 1.0, 3.0, 5.0, 7.0];
      await provider.setCustomEqualizerGains(custom);
      expect(provider.equalizerPreset, PlayerProvider.customEqPresetName);
      expect(provider.equalizerEnabled, isTrue);
      expect(provider.activeEqualizerGains, custom);

      await provider.setEqualizerEnabled(false);
      expect(provider.equalizerEnabled, isFalse);
      await provider.flushPersistence();
      provider.dispose();

      // Restart provider on the same SharedPreferences store.
      final restarted =
          PlayerProvider(prefsFuture: SharedPreferences.getInstance());
      await restarted.ready;
      addTearDown(restarted.dispose);

      expect(restarted.equalizerPreset, PlayerProvider.customEqPresetName);
      expect(restarted.equalizerEnabled, isFalse);
      expect(restarted.customEqualizerGains, custom);
    });

    test('offlineMetadataOnly persists and prevents network genre lookups',
        () async {
      final provider =
          PlayerProvider(prefsFuture: SharedPreferences.getInstance());
      await provider.ready;

      expect(provider.offlineMetadataOnly, isFalse);
      await provider.setOfflineMetadataOnly(true);
      expect(provider.offlineMetadataOnly, isTrue);

      // Should return immediately without making any HTTP call.
      final genre = await provider.fetchGenreForTrack(_track(1));
      expect(genre, isNull);

      await provider.flushPersistence();
      provider.dispose();

      final restarted =
          PlayerProvider(prefsFuture: SharedPreferences.getInstance());
      await restarted.ready;
      addTearDown(restarted.dispose);
      expect(restarted.offlineMetadataOnly, isTrue);
    });

    test(
      'JSON profile backup exports, merges cleanly on import and rejects invalid payloads',
      () async {
        final source =
            PlayerProvider(prefsFuture: SharedPreferences.getInstance());
        await source.ready;

        final t1 = _track(101);
        final t2 = _track(102);
        source.toggleFavorite(t1);
        await source.createPlaylistWithTracks('Roadtrip', [t1, t2]);
        source.toggleBookmark(t1.id, 42000);
        await source.setCustomEqualizerGains(
          [5, 3, 1, 0, 0, 0, 1, 2, 3, 4],
        );
        await source.setOfflineMetadataOnly(true);

        final backupJson = source.exportProfileBackup(
          ui: {
            'style': 'neon',
            'paletteIndex': 2,
            'paletteLight': false,
          },
        );
        source.dispose();

        // Fresh prefs simulating a new device / clean reinstall.
        SharedPreferences.setMockInitialValues({});
        final target =
            PlayerProvider(prefsFuture: SharedPreferences.getInstance());
        await target.ready;
        addTearDown(target.dispose);

        await target.createPlaylist('Local Only');
        final result = await target.importProfileBackup(backupJson);

        expect(result.favorites, 1);
        expect(result.playlists, 1);
        expect(result.bookmarks, 1);
        expect(result.ui?['style'], 'neon');
        expect(target.isFavorite(101), isTrue);
        expect(
          target.playlists.map((p) => p.name).toSet(),
          containsAll(['Local Only', 'Roadtrip']),
        );
        expect(target.bookmarksFor(101), [42000]);
        expect(target.equalizerPreset, PlayerProvider.customEqPresetName);
        expect(target.offlineMetadataOnly, isTrue);

        // PaletteController importBackup applies restored palette cleanly.
        final palette =
            PaletteController(prefsFuture: SharedPreferences.getInstance());
        await palette.init();
        addTearDown(palette.dispose);
        palette.importBackup(index: 2, light: false);
        expect(palette.index, 2);

        // Invalid payloads throw FormatException without crashing.
        await expectLater(
          () => target.importProfileBackup('not-json'),
          throwsFormatException,
        );
        await expectLater(
          () => target.importProfileBackup('{"app":"Other","schema":1}'),
          throwsFormatException,
        );
      },
    );

    test('playsByHour returns 24 buckets initialized cleanly', () async {
      final provider =
          PlayerProvider(prefsFuture: SharedPreferences.getInstance());
      await provider.ready;
      addTearDown(provider.dispose);

      expect(provider.playsByHour.length, 24);
      expect(provider.playsByHour.every((v) => v == 0), isTrue);
    });

    testWidgets(
      'EqualizerDialog renders 10 bands, presets tab and master switch without overflow on 320x640',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final provider = PlayerProvider();
        addTearDown(provider.dispose);

        await tester.pumpWidget(
          ChangeNotifierProvider<PlayerProvider>.value(
            value: provider,
            child: const MaterialApp(
              home: Scaffold(body: EqualizerDialog()),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(tester.takeException(), isNull);
        expect(find.text('10 полос'), findsOneWidget);
        expect(find.text('Пресеты'), findsOneWidget);
        expect(find.byType(Slider), findsNWidgets(10));

        // Switch to Presets tab and verify custom preset row.
        await tester.tap(find.text('Пресеты'));
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(find.text(PlayerProvider.customEqPresetName), findsOneWidget);
        // Drain PlayerProvider._loadSettings 2s setSpeed timeout timer.
        await tester.pump(const Duration(seconds: 3));
      },
    );
  });
}

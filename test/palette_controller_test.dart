import 'dart:convert';

import 'package:audio_player/core/rescue_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:audio_player/state/palette_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PaletteColors.decode', () {
    const valid = '4278914068,4289222135,4290807036,4278630100,4293675161,4279286145,4294286859';

    test('decodes a valid seven-color payload', () {
      final palette = PaletteColors.decode(valid);
      expect(palette.background, const Color(0xFF0B0C14));
      expect(palette.accent, const Color(0xFFA855F7));
      expect(palette.accentCyan, const Color(0xFF06B6D4));
      expect(palette.accentAmber, const Color(0xFFF59E0B));
    });

    test('rejects a truncated payload', () {
      expect(
        () => PaletteColors.decode('4278910016,4289011180'),
        throwsFormatException,
      );
    });

    test('rejects malformed or out-of-range colors', () {
      expect(
        () => PaletteColors.decode('x,1,2,3,4,5,6'),
        throwsFormatException,
      );
      expect(
        () => PaletteColors.decode('1,2,3,4,5,6,4294967296'),
        throwsFormatException,
      );
    });
  });

  group('PaletteController persistence', () {
    const customPayload =
        '4278914068,4294901760,4294934656,4278630100,4293675161,4279286145,4294286859';

    test('preserves custom palette (-1) restored from SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({
        'palette_mode': -1,
        'palette_custom': customPayload,
      });

      final controller = PaletteController(
        prefsFuture: SharedPreferences.getInstance(),
      );
      await controller.init();

      expect(controller.isCustom, isTrue);
      expect(controller.index, -1);
      expect(controller.active.accent, const Color(0xFFFF0000));
    });

    test('preserves custom palette (-1) restored from RescueStore', () async {
      SharedPreferences.setMockInitialValues({});
      const channel = MethodChannel('neonwave/rescue_palette_test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'load') {
              return {
                'state': jsonEncode({
                  'version': 1,
                  'savedAt': 200,
                  'values': {
                    'palette_mode': -1,
                    'palette_custom': customPayload,
                  },
                }),
                'savedAt': 200,
                'prefsSavedAt': 0,
                'prefsHasAny': false,
              };
            }
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final rescue = RescueStore(channel: channel);
      await rescue.load(SharedPreferences.getInstance());
      final controller = PaletteController(
        prefsFuture: SharedPreferences.getInstance(),
        rescue: rescue,
      );
      await controller.init();

      expect(controller.isCustom, isTrue);
      expect(controller.index, -1);
      expect(controller.active.accent, const Color(0xFFFF0000));
    });

    test('falls back to preset 0 when mode is -1 without custom data', () async {
      SharedPreferences.setMockInitialValues({'palette_mode': -1});

      final controller = PaletteController(
        prefsFuture: SharedPreferences.getInstance(),
      );
      await controller.init();

      expect(controller.isCustom, isFalse);
      expect(controller.index, 0);
    });
  });
}

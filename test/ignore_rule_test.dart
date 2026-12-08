import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/models/ignore_rule.dart';
import 'package:flutter_test/flutter_test.dart';

AudioTrack _track({
  String title = 'Song',
  String artist = 'Artist',
  String? data = '/storage/emulated/0/Music/Artist/song.mp3',
  String uri = 'content://media/external/audio/media/1',
  int duration = 120000,
  int? size = 1000,
}) {
  return AudioTrack(
    id: data.hashCode,
    title: title,
    artist: artist,
    uri: uri,
    duration: duration,
    size: size,
    data: data,
  );
}

void main() {
  group('IgnoreRule path matching', () {
    test('normalizes slashes, trailing slash and case', () {
      expect(
        IgnoreRule.normalizePath('  /Storage/Emulated/0/WhatsApp/  '),
        '/storage/emulated/0/whatsapp',
      );
      expect(
        IgnoreRule.normalizePath('file:///Music\\\\Voice//'),
        '/music/voice',
      );
    });

    test('folder hides nested files but not a sibling with the same prefix', () {
      final rule = IgnoreRule(
        id: 'folder',
        type: IgnoreRuleType.folder,
        path: IgnoreRule.normalizePath('/storage/emulated/0/WhatsApp/Media'),
        label: 'WhatsApp',
      );
      expect(
        rule.matches(_track(
          data: '/storage/emulated/0/WhatsApp/Media/WhatsApp Audio/a.opus',
        )),
        isTrue,
      );
      expect(
        rule.matches(_track(
          data: '/storage/emulated/0/WhatsApp/Media2/a.mp3',
        )),
        isFalse,
      );
      expect(
        rule.matches(_track(
          data: '/storage/emulated/0/Music/a.mp3',
        )),
        isFalse,
      );
    });

    test('file rule matches only that file and is case-insensitive', () {
      final rule = IgnoreRule(
        id: 'file',
        type: IgnoreRuleType.file,
        path: IgnoreRule.normalizePath('/Music/Voice/note.opus'),
        label: 'note.opus',
      );
      expect(
        rule.matches(_track(data: '/music/voice/NOTE.OPUS')),
        isTrue,
      );
      expect(
        rule.matches(_track(data: '/music/voice/note2.opus')),
        isFalse,
      );
    });

    test('disabled rule never matches', () {
      const rule = IgnoreRule(
        id: 'folder',
        type: IgnoreRuleType.folder,
        path: '/music/voice',
        label: 'voice',
        enabled: false,
      );
      expect(rule.matches(_track(data: '/Music/Voice/a.opus')), isFalse);
    });

    test('file fallback key still works when the path is gone', () {
      final original = _track(
        data: '/Music/Voice/note.opus',
        title: 'Note',
        artist: 'Me',
        duration: 5000,
        size: 321,
      );
      final rule = IgnoreRule(
        id: 'file',
        type: IgnoreRuleType.file,
        path: '/music/voice/note.opus',
        label: 'Note',
        fallbackKey: IgnoreRule.fallbackKeyForTrack(original),
      );
      expect(
        rule.matches(_track(
          data: '/Music/Other/copied.opus',
          title: 'Note',
          artist: 'Me',
          duration: 5000,
          size: 321,
        )),
        isTrue,
      );
    });

    test('folder rule does not use the file fallback key', () {
      final original = _track(
        data: '/Music/Voice/note.opus',
        title: 'Note',
        artist: 'Me',
        duration: 5000,
        size: 321,
      );
      final rule = IgnoreRule(
        id: 'folder',
        type: IgnoreRuleType.folder,
        path: '/music/other',
        label: 'Other',
        fallbackKey: IgnoreRule.fallbackKeyForTrack(original),
      );
      expect(
        rule.matches(_track(
          data: '/Music/Voice/copied.opus',
          title: 'Note',
          artist: 'Me',
          duration: 5000,
          size: 321,
        )),
        isFalse,
      );
    });
  });

  group('IgnoreRule serialization', () {
    test('round-trips through JSON', () {
      final rules = [
        const IgnoreRule(
          id: 'folder:/music/voice',
          type: IgnoreRuleType.folder,
          path: '/music/voice',
          label: 'Voice',
          createdAt: 42,
          note: 'recorder',
        ),
        const IgnoreRule(
          id: 'file:/music/a.mp3',
          type: IgnoreRuleType.file,
          path: '/music/a.mp3',
          label: 'a.mp3',
          enabled: false,
        ),
      ];
      final encoded = rules.map((rule) => rule.toJson()).toList();
      final decoded = IgnoreRule.decodeList(encoded);
      expect(decoded, hasLength(2));
      expect(decoded.first.path, '/music/voice');
      expect(decoded.first.note, 'recorder');
      expect(decoded.last.enabled, isFalse);
    });

    test('tolerates broken and duplicate entries', () {
      final decoded = IgnoreRule.decodeList([
        {'type': 'folder', 'path': '/music/a'},
        {'type': 'folder', 'path': '/music/a'},
        {'type': 'unknown', 'path': '/music/b'},
        {'type': 'file', 'path': ''},
        'not a map',
      ]);
      expect(decoded, hasLength(1));
      expect(decoded.single.path, '/music/a');
    });

    test('broken JSON returns an empty list', () {
      expect(IgnoreRule.decodeList('{not json'), isEmpty);
      expect(IgnoreRule.decodeList(''), isEmpty);
      expect(IgnoreRule.decodeList(null), isEmpty);
    });
  });
}

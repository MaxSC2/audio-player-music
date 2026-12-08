import 'dart:convert';

import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/models/radio_station.dart';
import 'package:audio_player/services/external_links.dart';
import 'package:audio_player/services/radio_browser_service.dart';
import 'package:audio_player/services/radio_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ExternalLinks.youtubeSearchUri', () {
    test('добавляет исполнителя и название в запрос', () {
      final track = AudioTrack(
        id: 1,
        title: 'Bohemian Rhapsody',
        artist: 'Queen',
        uri: 'file:///music/queen.mp3',
        duration: 355000,
      );
      final uri = ExternalLinks.youtubeSearchUri(track);
      expect(uri.host, 'www.youtube.com');
      expect(uri.path, '/results');
      expect(uri.queryParameters['search_query'], 'Queen Bohemian Rhapsody');
      expect(uri.scheme, 'https');
    });

    test('не подставляет Unknown Artist и Stream в запрос', () {
      final track = AudioTrack(
        id: 2,
        title: 'Solo Track',
        artist: 'Unknown Artist',
        uri: 'file:///music/solo.mp3',
        duration: 1000,
      );
      expect(
        ExternalLinks.youtubeSearchUri(track).queryParameters['search_query'],
        'Solo Track',
      );

      final stream = AudioTrack(
        id: -1,
        title: 'Radio',
        artist: 'Stream',
        uri: 'https://example.com/stream',
        duration: 0,
      );
      expect(
        ExternalLinks.youtubeSearchUri(stream).queryParameters['search_query'],
        'Radio',
      );
    });
  });

  group('ExternalLinks.isSecureStreamUrl', () {
    test('пропускает только абсолютный HTTPS', () {
      expect(
        ExternalLinks.isSecureStreamUrl('https://radio.example.com/live'),
        isTrue,
      );
      expect(
        ExternalLinks.isSecureStreamUrl('http://radio.example.com/live'),
        isFalse,
      );
      expect(
        ExternalLinks.isSecureStreamUrl('https:///no-host'),
        isFalse,
      );
      expect(ExternalLinks.isSecureStreamUrl('not a url'), isFalse);
      expect(ExternalLinks.isSecureStreamUrl(''), isFalse);
    });
  });

  group('RadioStation', () {
    test('разбирает HTTPS-станцию Radio Browser', () {
      final station = RadioStation.fromRadioBrowser(<String, dynamic>{
        'stationuuid': 'abc-123',
        'name': '  Jazz FM  ',
        'url': 'http://insecure.example.com/live',
        'url_resolved': 'https://secure.example.com/live',
        'favicon': 'https://secure.example.com/icon.png',
        'tags': 'jazz, smooth, jazz',
        'country': 'Germany',
        'codec': 'MP3',
        'bitrate': 128,
        'homepage': 'https://secure.example.com',
        'lastcheckok': 1,
      });
      expect(station, isNotNull);
      expect(station!.id, 'abc-123');
      expect(station.name, 'Jazz FM');
      expect(station.url, 'https://secure.example.com/live');
      expect(station.tags, <String>['jazz', 'smooth']);
      expect(station.bitrate, 128);
      expect(station.subtitle, contains('128 кбит/с'));
    });

    test('отбрасывает HTTP-станции и станции без имени', () {
      expect(
        RadioStation.fromRadioBrowser(<String, dynamic>{
          'stationuuid': 'http-only',
          'name': 'HTTP Radio',
          'url_resolved': 'http://plain.example.com/live',
        }),
        isNull,
      );
      expect(
        RadioStation.fromRadioBrowser(<String, dynamic>{
          'stationuuid': 'no-name',
          'name': '   ',
          'url_resolved': 'https://ok.example.com/live',
        }),
        isNull,
      );
    });

    test('не хранит небезопасный favicon', () {
      final station = RadioStation.fromRadioBrowser(<String, dynamic>{
        'stationuuid': 'icon',
        'name': 'Icon Radio',
        'url_resolved': 'https://ok.example.com/live',
        'favicon': 'http://ok.example.com/icon.png',
      });
      expect(station, isNotNull);
      expect(station!.favicon, isNull);
    });

    test('JSON-сериализация отклоняет HTTP-поток', () {
      expect(
        () => RadioStation.fromJson(<String, dynamic>{
          'id': 'old',
          'name': 'Old HTTP',
          'url': 'http://old.example.com/live',
        }),
        throwsFormatException,
      );
    });
  });

  group('RadioBrowserService', () {
    test('переходит на следующее зеркало и оставляет только HTTPS', () async {
      final requestedHosts = <String>[];
      final client = MockClient((request) async {
        requestedHosts.add(request.url.host);
        if (request.url.host == 'de1.api.radio-browser.info') {
          return http.Response('unavailable', 503);
        }
        return http.Response(
          jsonEncode(<Map<String, dynamic>>[
            <String, dynamic>{
              'stationuuid': 'a',
              'name': 'Secure FM',
              'url_resolved': 'https://secure.example.com/live',
              'tags': 'jazz',
              'bitrate': 192,
              'lastcheckok': 1,
            },
            <String, dynamic>{
              'stationuuid': 'b',
              'name': 'Plain FM',
              'url_resolved': 'http://plain.example.com/live',
            },
            <String, dynamic>{
              'stationuuid': 'c',
              'name': 'Duplicate FM',
              'url_resolved': 'https://secure.example.com/live',
            },
          ]),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        );
      });
      final service = RadioBrowserService(
        client: client,
        mirrors: <String>[
          'https://de1.api.radio-browser.info',
          'https://nl1.api.radio-browser.info',
        ],
      );

      final stations = await service.search(query: 'fm', tag: 'jazz');
      expect(requestedHosts, <String>[
        'de1.api.radio-browser.info',
        'nl1.api.radio-browser.info',
      ]);
      expect(stations.length, 1);
      expect(stations.single.name, 'Secure FM');
      expect(stations.single.url, 'https://secure.example.com/live');
      service.dispose();
    });

    test('сообщает понятную ошибку, когда все зеркала недоступны', () async {
      final client = MockClient((request) async => http.Response('down', 500));
      final service = RadioBrowserService(
        client: client,
        mirrors: <String>['https://one.example.com'],
      );
      expect(
        () => service.search(),
        throwsA(isA<RadioCatalogException>()),
      );
      service.dispose();
    });
  });

  group('RadioStore', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('сохраняет и загружает избранное', () async {
      final store = RadioStore();
      final station = RadioStation.local(
        name: 'My Radio',
        url: 'https://radio.example.com/live',
      );
      expect(station, isNotNull);
      await store.saveFavorites(<RadioStation>[station!]);
      final loaded = await store.loadFavorites();
      expect(loaded.length, 1);
      expect(loaded.single.name, 'My Radio');
      expect(loaded.single.url, 'https://radio.example.com/live');
    });

    test('пропускает старые HTTP-записи из кэша', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'radio_favorites_v1': jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'old',
            'name': 'Old HTTP',
            'url': 'http://old.example.com/live',
          },
          <String, dynamic>{
            'id': 'new',
            'name': 'New HTTPS',
            'url': 'https://new.example.com/live',
          },
        ]),
      });
      final loaded = await RadioStore().loadFavorites();
      expect(loaded.length, 1);
      expect(loaded.single.name, 'New HTTPS');
    });
  });
}

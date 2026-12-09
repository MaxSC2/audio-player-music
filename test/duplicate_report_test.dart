import 'package:audio_player/models/audio_track.dart';
import 'package:audio_player/models/duplicate_report.dart';
import 'package:flutter_test/flutter_test.dart';

AudioTrack _track(int id, {int size = 1000, int duration = 180000}) {
  return AudioTrack(
    id: id,
    title: 'Track $id',
    artist: 'Artist',
    uri: 'content://media/track/$id',
    duration: duration,
    size: size,
    dateAdded: 1,
    data: '/music/track-$id.mp3',
  );
}

void main() {
  group('DuplicateReport.withoutTrackIds', () {
    test('removes deleted files and keeps exact groups with two files', () {
      final report = DuplicateReport(
        exactGroups: <ExactDuplicateGroup>[
          ExactDuplicateGroup(
            hash: 'abc',
            size: 1000,
            tracks: <AudioTrack>[
              _track(1),
              _track(2),
              _track(3),
              _track(4),
            ],
          ),
        ],
        totalCandidates: 4,
        checkedFiles: 4,
      );

      final updated = report.withoutTrackIds(<int>{3, 4});

      expect(updated.exactGroups, hasLength(1));
      expect(
        updated.exactGroups.single.tracks.map((track) => track.id),
        <int>[1, 2],
      );
      expect(updated.exactGroups.single.wastedBytes, 1000);
      expect(updated.totalCandidates, 2);
      expect(updated.checkedFiles, 2);
    });

    test('drops groups that have fewer than two files left', () {
      final report = DuplicateReport(
        exactGroups: <ExactDuplicateGroup>[
          ExactDuplicateGroup(
            hash: 'abc',
            size: 1000,
            tracks: <AudioTrack>[_track(1), _track(2)],
          ),
        ],
        reviewGroups: <ReviewDuplicateGroup>[
          ReviewDuplicateGroup(
            tracks: <AudioTrack>[_track(1), _track(2), _track(3)],
            confidence: DuplicateConfidence.medium,
            reason: 'похожие метаданные',
            containsExactCopy: true,
          ),
        ],
      );

      final updated = report.withoutTrackIds(<int>{2, 3});

      expect(updated.exactGroups, isEmpty);
      expect(updated.reviewGroups, isEmpty);
      expect(updated.hasAnyExact, isFalse);
      expect(updated.hasAnyReview, isFalse);
    });

    test('recalculates containsExactCopy after exact group removal', () {
      final report = DuplicateReport(
        exactGroups: <ExactDuplicateGroup>[
          ExactDuplicateGroup(
            hash: 'abc',
            size: 1000,
            tracks: <AudioTrack>[_track(1), _track(2)],
          ),
        ],
        reviewGroups: <ReviewDuplicateGroup>[
          ReviewDuplicateGroup(
            tracks: <AudioTrack>[_track(1), _track(2), _track(5)],
            confidence: DuplicateConfidence.low,
            reason: 'разная длительность',
            containsExactCopy: true,
          ),
        ],
      );

      // Точная группа распалась, но проверочная из двух файлов осталась.
      final updated = report.withoutTrackIds(<int>{1});

      expect(updated.exactGroups, isEmpty);
      expect(updated.reviewGroups, hasLength(1));
      expect(updated.reviewGroups.single.containsExactCopy, isFalse);
    });

    test('returns the same report when nothing was removed', () {
      const report = DuplicateReport(totalCandidates: 10);

      expect(identical(report.withoutTrackIds(<int>{}), report), isTrue);
    });
  });
}

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/audio_resolution_race.dart';
import 'package:mazikty/data/services/resolved_audio_info.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

ResolvedAudioInfo _direct(String url, {String source = 'albumaty'}) =>
    ResolvedAudioInfo(url: url, source: source);

ResolvedAudioInfo _video(String id, {String source = 'innertube'}) =>
    ResolvedAudioInfo(url: '', source: source, videoId: VideoId(id));

AudioResolutionLane _lane(
  String label,
  Future<ResolvedAudioInfo?> Function() run, {
  bool direct = true,
  Duration deadline = const Duration(milliseconds: 400),
}) =>
    AudioResolutionLane(
      label: label,
      run: run,
      deadline: deadline,
      prefersDirect: direct,
    );

void main() {
  group('AudioResolutionRace', () {
    test('a direct URL beats a video id that arrived first', () async {
      final race = AudioResolutionRace(
        directGrace: const Duration(milliseconds: 150),
        hardDeadline: const Duration(seconds: 2),
      );

      final result = await race.run([
        _lane('innertube', () async => _video('abcdefghijk'), direct: false),
        _lane('albumaty', () async {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return _direct('https://serv1.albumaty.com/a.mp3');
        }),
      ]);

      expect(result, isNotNull);
      expect(result!.url, 'https://serv1.albumaty.com/a.mp3');
      expect(race.winnerLabel, 'albumaty');
    });

    test('a lane that passes its deadline is ignored, not fatal', () async {
      final race = AudioResolutionRace(
        directGrace: const Duration(milliseconds: 150),
        hardDeadline: const Duration(seconds: 2),
      );

      final result = await race.run([
        _lane(
          'soundcloud',
          () => Completer<ResolvedAudioInfo?>().future,
          deadline: const Duration(milliseconds: 60),
        ),
        _lane('albumaty', () async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return _direct('https://serv2.albumaty.com/b.mp3');
        }),
      ]);

      expect(result?.url, 'https://serv2.albumaty.com/b.mp3');
      expect(race.timedOut, contains('soundcloud'));
    });

    test('a video id is used once the direct lanes give up', () async {
      final stopwatch = Stopwatch()..start();
      final race = AudioResolutionRace(
        directGrace: const Duration(seconds: 5),
        hardDeadline: const Duration(seconds: 5),
      );

      final result = await race.run([
        _lane('albumaty', () async => null),
        _lane('soundcloud', () async => null),
        _lane('innertube', () async => _video('ou-7AboPoXE'), direct: false),
      ]);
      stopwatch.stop();

      expect(result?.videoId?.value, 'ou-7AboPoXE');
      // Nothing to wait for once both direct lanes have said no.
      expect(stopwatch.elapsedMilliseconds, lessThan(1000));
    });

    test('a video id waits for the grace window, then is taken', () async {
      final stopwatch = Stopwatch()..start();
      final race = AudioResolutionRace(
        directGrace: const Duration(milliseconds: 120),
        hardDeadline: const Duration(seconds: 3),
      );

      final result = await race.run([
        _lane(
          'albumaty',
          () => Completer<ResolvedAudioInfo?>().future,
          deadline: const Duration(seconds: 2),
        ),
        _lane('innertube', () async => _video('abcdefghijk'), direct: false),
      ]);
      stopwatch.stop();

      expect(result?.videoId?.value, 'abcdefghijk');
      expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(110));
      expect(stopwatch.elapsedMilliseconds, lessThan(1500));
    });

    test('a video id that already failed is never used', () async {
      final race = AudioResolutionRace(
        directGrace: const Duration(milliseconds: 100),
        hardDeadline: const Duration(seconds: 2),
        excludedVideoIds: const {'8CdcCD5V-d8'},
      );

      final result = await race.run([
        _lane('albumaty', () async => null),
        _lane('innertube', () async => _video('8CdcCD5V-d8'), direct: false),
        _lane('youtube_search', () async => _video('8CdcCD5V-d8'), direct: false),
      ]);

      expect(result, isNull);
    });

    test('no source at all finishes without waiting for the hard deadline',
        () async {
      final stopwatch = Stopwatch()..start();
      final race = AudioResolutionRace(
        directGrace: const Duration(milliseconds: 100),
        hardDeadline: const Duration(seconds: 5),
      );

      final result = await race.run([
        _lane('albumaty', () async => null),
        _lane('soundcloud', () async => null),
        _lane('innertube', () async => null, direct: false),
      ]);
      stopwatch.stop();

      expect(result, isNull);
      expect(stopwatch.elapsedMilliseconds, lessThan(1000));
    });

    test('a lane that throws does not break the race', () async {
      final race = AudioResolutionRace(
        directGrace: const Duration(milliseconds: 100),
        hardDeadline: const Duration(seconds: 2),
      );

      final result = await race.run([
        _lane('soundcloud', () async => throw StateError('boom')),
        _lane('albumaty', () async => _direct('https://serv3.albumaty.com/c.mp3')),
      ]);

      expect(result?.url, 'https://serv3.albumaty.com/c.mp3');
      expect(race.failed, contains('soundcloud'));
    });

    test('a hostless URL from a direct lane is not a result', () async {
      final race = AudioResolutionRace(
        directGrace: const Duration(milliseconds: 100),
        hardDeadline: const Duration(seconds: 2),
      );

      final result = await race.run([
        _lane('albumaty', () async => _direct('')),
        _lane('soundcloud', () async => _direct('not-a-url')),
        _lane('innertube', () async => _video('abcdefghijk'), direct: false),
      ]);

      expect(result?.videoId?.value, 'abcdefghijk');
    });
  });
}

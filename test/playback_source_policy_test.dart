import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/audio_url_guard.dart';
import 'package:mazikty/data/services/playback_source_policy.dart';
import 'package:mazikty/data/services/resolved_audio_info.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

void main() {
  group('AudioUrlGuard', () {
    test('an empty or hostless URL is refused', () {
      expect(AudioUrlGuard.isPlayable(''), isFalse);
      expect(AudioUrlGuard.isPlayable('   '), isFalse);
      expect(AudioUrlGuard.isPlayable(null), isFalse);
      expect(AudioUrlGuard.isPlayable('http://'), isFalse);
      expect(AudioUrlGuard.isPlayable('?client_id=abc'), isFalse);
      expect(AudioUrlGuard.isPlayable('/stream.m4a?v=abc'), isFalse);
      expect(AudioUrlGuard.isPlayable('file:///tmp/a.mp3'), isFalse);
    });

    test('a real stream URL is accepted', () {
      expect(AudioUrlGuard.isPlayable('https://serv1.albumaty.com/a.mp3'), isTrue);
      expect(AudioUrlGuard.isPlayable('http://127.0.0.1:8080/stream.m4a?v=abc'), isTrue);
    });

    test('requirePlayable names the origin it rejected', () {
      expect(
        () => AudioUrlGuard.requirePlayable('', origin: 'albumaty'),
        throwsA(isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('albumaty'),
        )),
      );
    });
  });

  group('PlaybackSourcePolicy', () {
    test('an Albumaty MP3 from a fallback search is played directly', () {
      // The regression in his log: the fallback found this MP3 and the player
      // sent the track through the proxy anyway.
      final choice = PlaybackSourcePolicy.choose(
        const ResolvedAudioInfo(
          url: 'https://serv4.albumaty.com/nasini.mp3',
          source: 'albumaty',
        ),
        songId: 'yt_ou-7AboPoXE',
      );

      expect(choice.isDirect, isTrue);
      expect(choice.directUrl, 'https://serv4.albumaty.com/nasini.mp3');
      expect(choice.videoId, isNull);
    });

    test('any source with a playable URL is played directly', () {
      for (final source in ['direct_url', 'soundcloud_full', 'youtube', 'mystery']) {
        final choice = PlaybackSourcePolicy.choose(
          ResolvedAudioInfo(url: 'https://cdn.example.com/a.mp3', source: source),
        );
        expect(choice.isDirect, isTrue, reason: 'source $source');
      }
    });

    test('a video id alone goes through the proxy', () {
      final choice = PlaybackSourcePolicy.choose(
        ResolvedAudioInfo(
          url: '',
          source: 'innertube',
          videoId: VideoId('ou-7AboPoXE'),
        ),
      );

      expect(choice.isDirect, isFalse);
      expect(choice.videoId, 'ou-7AboPoXE');
    });

    test('a yt_ song id is the video id when the resolver gave none', () {
      final choice = PlaybackSourcePolicy.choose(
        const ResolvedAudioInfo(url: '', source: 'youtube_direct'),
        songId: 'yt_8CdcCD5V-d8',
      );

      expect(choice.videoId, '8CdcCD5V-d8');
    });

    test('an id that already failed is refused', () {
      expect(
        () => PlaybackSourcePolicy.choose(
          ResolvedAudioInfo(
            url: '',
            source: 'innertube',
            videoId: VideoId('8CdcCD5V-d8'),
          ),
          songId: 'yt_8CdcCD5V-d8',
          excludedVideoIds: const {'8CdcCD5V-d8'},
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('no usable source at all is an explicit failure, not an empty URI', () {
      expect(
        () => PlaybackSourcePolicy.choose(
          const ResolvedAudioInfo(url: '', source: 'innertube'),
          songId: 'plain_song',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/audio_file_validator.dart';
import 'package:mazikty/data/services/playback_attempt_tracker.dart';

void main() {
  group('AudioFileValidator', () {
    test('the 13 KB file that broke offline saving is rejected', () {
      // "Menina de Vermelho": 13559 bytes, a four minute track.
      final usable = AudioFileValidator.isUsable(
        bytes: 13559,
        duration: const Duration(minutes: 4, seconds: 2),
      );
      expect(usable, isFalse);
      final reason =
          AudioFileValidator.rejectionReason(bytes: 13559, duration: const Duration(minutes: 4));
      expect(reason, contains('13559'));
      expect(reason, contains('240'));
    });

    test('a real four minute download is accepted', () {
      expect(
        AudioFileValidator.isUsable(
          bytes: 4 * 1024 * 1024,
          duration: const Duration(minutes: 4),
        ),
        isTrue,
      );
    });

    test('a short track is judged against the floor, not the duration', () {
      expect(
        AudioFileValidator.isUsable(bytes: 40 * 1024, duration: const Duration(seconds: 12)),
        isTrue,
      );
      expect(
        AudioFileValidator.isUsable(bytes: 20 * 1024, duration: const Duration(seconds: 12)),
        isFalse,
      );
    });

    test('an unknown duration still gets the absolute floor', () {
      expect(AudioFileValidator.isUsable(bytes: 10 * 1024, duration: null), isFalse);
      expect(AudioFileValidator.isUsable(bytes: 100 * 1024, duration: null), isTrue);
    });

    test('a file that is right at the boundary is accepted', () {
      const duration = Duration(minutes: 3);
      final exact = AudioFileValidator.minimumBytesFor(duration);
      expect(AudioFileValidator.isUsable(bytes: exact, duration: duration), isTrue);
      expect(AudioFileValidator.isUsable(bytes: exact - 1, duration: duration), isFalse);
    });
  });

  group('PlaybackAttemptTracker', () {
    test('a track cannot retry past its budget', () {
      final tracker = PlaybackAttemptTracker(maxAttempts: 3);
      expect(tracker.canAttempt('song'), isTrue);
      tracker.recordFailure('song', videoId: 'a');
      tracker.recordFailure('song', videoId: 'b');
      expect(tracker.canAttempt('song'), isTrue);
      tracker.recordFailure('song', videoId: 'c');
      expect(tracker.canAttempt('song'), isFalse);
      expect(tracker.attemptsFor('song'), 3);
    });

    test('an id that failed is remembered so a fallback cannot return it', () {
      final tracker = PlaybackAttemptTracker();
      tracker.recordFailure('song', videoId: '8CdcCD5V-d8');
      expect(tracker.hasFailed('song', '8CdcCD5V-d8'), isTrue);
      expect(tracker.hasFailed('song', 'somethingElse'), isFalse);
      expect(tracker.hasFailed('other', '8CdcCD5V-d8'), isFalse);
    });

    test('a deliberate replay gets a fresh budget', () {
      final tracker = PlaybackAttemptTracker(maxAttempts: 2);
      tracker.recordFailure('song', videoId: 'a');
      tracker.recordFailure('song', videoId: 'b');
      expect(tracker.canAttempt('song'), isFalse);
      tracker.reset('song');
      expect(tracker.canAttempt('song'), isTrue);
      expect(tracker.hasFailed('song', 'a'), isFalse);
    });

    test('failures are counted per track, not globally', () {
      final tracker = PlaybackAttemptTracker(maxAttempts: 2);
      tracker.recordFailure('one');
      tracker.recordFailure('one');
      expect(tracker.canAttempt('one'), isFalse);
      expect(tracker.canAttempt('two'), isTrue);
    });

    test('an empty video id is not remembered as a failure id', () {
      final tracker = PlaybackAttemptTracker();
      tracker.recordFailure('song', videoId: '');
      expect(tracker.hasFailed('song', ''), isFalse);
      expect(tracker.attemptsFor('song'), 1);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:mazikty/data/services/source_memory.dart';

class _Store {
  String? value;
}

SourceMemory _memory(_Store store) => SourceMemory(
      loadRaw: () async => store.value,
      saveRaw: (value) async => store.value = value,
    );

const Map<String, Duration> _defaults = {
  'albumaty': Duration(milliseconds: 2500),
  'soundcloud': Duration(milliseconds: 2500),
  'innertube': Duration(milliseconds: 2000),
  'youtube_search': Duration(milliseconds: 2500),
};

void main() {
  group('SourceMemory plan', () {
    test('a device that has never played anything uses the cautious numbers',
        () async {
      final memory = _memory(_Store());
      await memory.ensureLoaded();
      final plan = memory.plan(defaultDeadlines: _defaults);

      expect(plan.hasHistory, isFalse);
      expect(plan.directGrace, SourceMemory.coldGrace);
      expect(plan.directGrace, const Duration(milliseconds: 900));
      expect(plan.hardDeadline, const Duration(milliseconds: 2800));
      expect(plan.preferredLabel, isNull);
      expect(plan.deadlineFor('albumaty', Duration.zero),
          const Duration(milliseconds: 2500));
    });

    test('a direct winner shortens the grace and gets started first', () async {
      final memory = _memory(_Store());
      await memory.ensureLoaded();
      memory.recordWin('soundcloud', direct: true, elapsedMs: 520);

      final plan = memory.plan(defaultDeadlines: _defaults);
      expect(plan.directGrace, const Duration(milliseconds: 700));
      expect(plan.hardDeadline, const Duration(milliseconds: 2500));
      expect(plan.preferredLabel, 'soundcloud');
    });

    test('a video-id winner stops paying for a direct URL it never gets',
        () async {
      final memory = _memory(_Store());
      await memory.ensureLoaded();
      memory.recordWin('innertube', direct: false, elapsedMs: 410);

      final plan = memory.plan(defaultDeadlines: _defaults);
      expect(plan.directGrace, const Duration(milliseconds: 150));
      expect(plan.preferredLabel, 'innertube');
    });

    test('a source that keeps losing gets less time to lose again', () async {
      final memory = _memory(_Store());
      await memory.ensureLoaded();

      for (var i = 0; i < SourceMemory.lossesBeforeShortLeash; i++) {
        memory.recordLoss('albumaty');
      }
      expect(
        memory.plan(defaultDeadlines: _defaults).deadlineFor('albumaty', Duration.zero),
        SourceMemory.shortLeash,
      );

      for (var i = SourceMemory.lossesBeforeShortLeash;
          i < SourceMemory.lossesBeforeVeryShortLeash;
          i++) {
        memory.recordLoss('albumaty');
      }
      expect(
        memory.plan(defaultDeadlines: _defaults).deadlineFor('albumaty', Duration.zero),
        SourceMemory.veryShortLeash,
      );
    });

    test('one win gives a source its full deadline back', () async {
      final memory = _memory(_Store());
      await memory.ensureLoaded();
      for (var i = 0; i < 6; i++) {
        memory.recordLoss('albumaty');
      }
      memory.recordWin('albumaty', direct: true, elapsedMs: 300);

      expect(
        memory.plan(defaultDeadlines: _defaults).deadlineFor('albumaty', Duration.zero),
        const Duration(milliseconds: 2500),
      );
    });

    test('a preferred source that starts losing loses the preference', () async {
      final memory = _memory(_Store());
      await memory.ensureLoaded();
      memory.recordWin('soundcloud', direct: true, elapsedMs: 500);
      expect(memory.plan(defaultDeadlines: _defaults).preferredLabel, 'soundcloud');

      memory.recordLoss('soundcloud');
      expect(memory.plan(defaultDeadlines: _defaults).preferredLabel, 'soundcloud');

      memory.recordLoss('soundcloud');
      expect(memory.plan(defaultDeadlines: _defaults).preferredLabel, isNull);
    });

    test('the hard stop never falls below the floor', () async {
      final memory = _memory(_Store());
      await memory.ensureLoaded();
      final plan = memory.plan(defaultDeadlines: const {
        'albumaty': Duration(milliseconds: 200),
      });
      expect(plan.hardDeadline, greaterThanOrEqualTo(const Duration(milliseconds: 1500)));
    });

    test('the hard stop is capped once the device has history', () async {
      final memory = _memory(_Store());
      await memory.ensureLoaded();
      memory.recordWin('soundcloud', direct: true, elapsedMs: 500);
      final plan = memory.plan(defaultDeadlines: _defaults);
      expect(plan.hardDeadline, lessThanOrEqualTo(SourceMemory.warmHardDeadline));
    });
  });

  group('SourceMemory persistence', () {
    test('what won is remembered across restarts', () async {
      final store = _Store();
      final memory = _memory(store);
      await memory.ensureLoaded();
      memory.recordWin('albumaty', direct: true, elapsedMs: 480);
      memory.recordLoss('soundcloud');
      await memory.persist();

      final reloaded = _memory(store);
      await reloaded.ensureLoaded();
      expect(reloaded.lastWinner, 'albumaty');
      expect(reloaded.lastWinnerWasDirect, isTrue);
      expect(reloaded.recordFor('albumaty')?.wins, 1);
      expect(reloaded.recordFor('soundcloud')?.losses, 1);
      expect(reloaded.plan(defaultDeadlines: _defaults).preferredLabel, 'albumaty');
    });

    test('an unreadable record falls back to the defaults instead of throwing',
        () async {
      final store = _Store()..value = 'not json';
      final memory = _memory(store);
      await memory.ensureLoaded();
      final plan = memory.plan(defaultDeadlines: _defaults);
      expect(plan.hasHistory, isFalse);
      expect(plan.directGrace, SourceMemory.coldGrace);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:jinnling/services/haptic_service.dart';
import 'package:jinnling/utils/word_reveal_buffer.dart';

void main() {
  group('WordRevealBuffer', () {
    test('holds words split across chunks until boundary completes', () {
      final emissions = <String>[];
      final buf = WordRevealBuffer(
        onEmit: (revealed, _) => emissions.add(revealed),
      );

      buf.push('Hel');
      expect(buf.stepOnce(), 0); // partial word held
      buf.push('lo ');
      expect(buf.stepOnce(), 1);
      expect(buf.revealedText, 'Hello ');

      buf.push('wor');
      expect(buf.stepOnce(), 0);
      buf.push('ld');
      buf.markStreamEnded();
      expect(buf.stepOnce(), 1);
      expect(buf.revealedText, 'Hello world');
      buf.dispose();
    });

    test('preserves newlines cleanly', () {
      final buf = WordRevealBuffer(onEmit: (_, _) {});
      buf.push('line1\nline2\n');
      buf.markStreamEnded();

      while (buf.hasPending) {
        buf.stepOnce();
      }
      expect(buf.revealedText, 'line1\nline2\n');
      buf.dispose();
    });

    test('streams text without spaces in rune-safe chunks', () {
      final buf = WordRevealBuffer(
        onEmit: (_, _) {},
        maxUnbrokenChars: 12,
      );
      buf.push('abcdefghijklmnopqrstuvwxyz0123456789');
      final emitted = buf.stepOnce();
      expect(emitted, greaterThan(0));
      expect(buf.revealedText.isNotEmpty, isTrue);
      expect(buf.hasPending, isTrue);

      buf.flush();
      expect(buf.revealedText, 'abcdefghijklmnopqrstuvwxyz0123456789');
      buf.dispose();
    });

    test('adaptive catch-up reveals multiple words when backlog grows', () {
      final buf = WordRevealBuffer(onEmit: (_, _) {});
      final manyWords = List.generate(40, (i) => 'word$i').join(' ');
      buf.push('$manyWords ');

      final count = buf.stepOnce();
      expect(count, greaterThanOrEqualTo(4));
      buf.dispose();
    });

    test('flush emits all remaining text immediately and stops timer', () {
      final buf = WordRevealBuffer(onEmit: (_, _) {});
      buf.push('one two three four');
      buf.flush();

      expect(buf.revealedText, 'one two three four');
      expect(buf.hasPending, isFalse);
      expect(buf.isActive, isFalse);
      buf.dispose();
    });

    test('cancel stops timer and discards unshown buffered text', () {
      final buf = WordRevealBuffer(onEmit: (_, _) {});
      buf.push('shown unshown1 unshown2 ');
      buf.stepOnce();
      expect(buf.revealedText, 'shown ');
      expect(buf.hasPending, isTrue);

      buf.cancel();
      expect(buf.isActive, isFalse);
      expect(buf.hasPending, isFalse);
      expect(buf.revealedText, 'shown ');

      // Pushing after cancel is ignored
      buf.push('late chunk');
      expect(buf.hasPending, isFalse);
      expect(buf.revealedText, 'shown ');
    });
  });

  group('HapticService', () {
    test('platform gate blocks unsupported platforms (e.g. web/desktop)', () {
      var clicks = 0;
      var impacts = 0;
      final svc = HapticService(
        isSupportedOverride: false,
        onSelectionClick: () async => clicks++,
        onLightImpact: () async => impacts++,
      )..isChatVisible = true;

      svc.onWordRevealed();
      svc.onReplyCompleted();

      expect(clicks, 0);
      expect(impacts, 0);
    });

    test('throttles word haptics to at most once per 120ms', () {
      var now = DateTime(2026, 1, 1, 12, 0, 0);
      var clicks = 0;
      final svc = HapticService(
        isSupportedOverride: true,
        minSelectionInterval: const Duration(milliseconds: 120),
        onSelectionClick: () async => clicks++,
        onLightImpact: () async {},
        now: () => now,
      )
        ..enabled = true
        ..isAppForeground = true
        ..isChatVisible = true;

      svc.onWordRevealed();
      now = now.add(const Duration(milliseconds: 50));
      svc.onWordRevealed(); // suppressed
      now = now.add(const Duration(milliseconds: 60));
      svc.onWordRevealed(); // 110ms total, still suppressed
      now = now.add(const Duration(milliseconds: 20));
      svc.onWordRevealed(); // 130ms total, allowed

      expect(clicks, 2);
    });

    test('blocks haptics when disabled, backgrounded, or chat not visible', () {
      var clicks = 0;
      var impacts = 0;
      final svc = HapticService(
        isSupportedOverride: true,
        onSelectionClick: () async => clicks++,
        onLightImpact: () async => impacts++,
      );

      // chat hidden
      svc.isChatVisible = false;
      svc.onWordRevealed();
      svc.onReplyCompleted();
      expect(clicks, 0);
      expect(impacts, 0);

      // backgrounded
      svc.isChatVisible = true;
      svc.isAppForeground = false;
      svc.onWordRevealed();
      svc.onReplyCompleted();
      expect(clicks, 0);
      expect(impacts, 0);

      // toggle off
      svc.isAppForeground = true;
      svc.enabled = false;
      svc.onWordRevealed();
      svc.onReplyCompleted();
      expect(clicks, 0);
      expect(impacts, 0);

      // all gates on -> fires
      svc.enabled = true;
      svc.onWordRevealed();
      svc.onReplyCompleted();
      expect(clicks, 1);
      expect(impacts, 1);
    });
  });
}

import 'package:test/test.dart';
import 'package:kitt/kitt.dart';

NotificationEvent ev(
  String package,
  String title,
  String text, {
  DateTime? at,
}) =>
    NotificationEvent(
      package: package,
      title: title,
      text: text,
      timestamp: at ?? DateTime(2026, 9, 1, 12),
    );

AnnounceRules rulesWith({
  AnnounceConfig? config,
  required DateTime Function() clock,
}) =>
    AnnounceRules(config ?? AnnounceConfig(), clock: clock);

void main() {
  final t12 = () => DateTime(2026, 9, 1, 12);

  group('AnnounceRules', () {
    test('announces full text for allowed package', () {
      final r = rulesWith(clock: t12);
      final d = r.decide(ev('com.viber.voip', 'Mom', 'Dinner at 8? 🍜'));
      expect(d.announce, isTrue);
      expect(d.spoken, 'Message from Mom: Dinner at 8?');
    });

    test('sender-only when screen is on', () {
      final r = rulesWith(clock: t12);
      final d = r.decide(ev('com.viber.voip', 'Mom', 'secret plans'),
          screenOn: true);
      expect(d.announce, isTrue);
      expect(d.spoken, 'Message from Mom: a new message');
    });

    test('suppresses non-allowlisted packages silently', () {
      final r = rulesWith(clock: t12);
      final d = r.decide(ev('com.instagram.android', 'Insta', 'like'));
      expect(d.announce, isFalse);
      expect(d.reason, 'package-not-allowed');
    });

    test('per-chat cooldown suppresses bursts', () {
      var now = DateTime(2026, 9, 1, 12);
      final r = rulesWith(clock: () => now);
      expect(r.decide(ev('com.viber.voip', 'Mom', 'a')).announce, isTrue);
      now = now.add(const Duration(seconds: 30));
      final d = r.decide(ev('com.viber.voip', 'Mom', 'b'));
      expect(d.announce, isFalse);
      expect(d.reason, 'cooldown');

      // different chat still announces
      expect(r.decide(ev('com.viber.voip', 'Dad', 'c')).announce, isTrue);

      // after the cooldown the chat announces again
      now = now.add(const Duration(minutes: 3));
      expect(r.decide(ev('com.viber.voip', 'Mom', 'd')).announce, isTrue);
    });

    test('DND suppresses when respected', () {
      final r = rulesWith(clock: t12);
      final d = r.decide(ev('com.viber.voip', 'Mom', 'hi'), dndActive: true);
      expect(d.announce, isFalse);
      expect(d.reason, 'dnd');
    });

    test('quiet hours: respects, including past-midnight wrap', () {
      final r = rulesWith(
        clock: () => DateTime(2026, 9, 1, 23, 30),
        config: AnnounceConfig(),
      );
      // no quiet hours configured by default
      expect(r.decide(ev('com.viber.voip', 'Mom', 'late')).announce, isTrue);

      final r2 = AnnounceRules(
        AnnounceConfig(quietHours: const QuietHours(22, 7)),
        clock: () => DateTime(2026, 9, 1, 23, 30),
      );
      expect(
          r2.decide(ev('com.viber.voip', 'Mom', 'late')).reason, 'quiet-hours');

      final r3 = AnnounceRules(
        AnnounceConfig(quietHours: const QuietHours(22, 7)),
        clock: () => DateTime(2026, 9, 2, 8, 0),
      );
      expect(r3.decide(ev('com.viber.voip', 'Mom', 'morning')).announce, isTrue);
    });

    test('missed call phrasing', () {
      final r = rulesWith(clock: t12);
      final d = r.decide(ev('com.viber.voip', 'Mom', 'Missed call from Mom'));
      expect(d.announce, isTrue);
      expect(d.spoken, 'Missed call from Mom.');
    });

    test('URLs are replaced and text capped', () {
      final r = rulesWith(clock: t12);
      final long = 'see ${'x' * 300} https://example.com/very/long/path?q=1';
      final d = r.decide(ev('com.viber.voip', 'Mom', long));
      expect(d.spoken, isNot(contains('http')));
      expect(d.spoken.length, lessThan(200));
    });

    test('empty title falls back to generic sender', () {
      final r = rulesWith(clock: t12);
      final d = r.decide(ev('com.facebook.orca', '', 'knock knock'));
      expect(d.spoken, startsWith('Message from your contact'));
    });
  });
}

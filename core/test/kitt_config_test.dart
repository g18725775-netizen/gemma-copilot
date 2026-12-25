import 'dart:convert';

import 'package:test/test.dart';
import 'package:kitt/kitt.dart';

void main() {
  group('KittConfig', () {
    test('json round trip preserves all fields', () {
      final c = KittConfig(
        portalToken: 'tok123',
        allowlist: ['Mom', '+84123456789'],
        announceMode: AnnounceMode.senderOnly,
        announceCooldownSeconds: 60,
        quietHours: [22, 7],
        wakeWord: 'copilot',
        continuousConversation: false,
        followUpWindowSeconds: 10,
        autoSpeakerphone: false,
        model: const LmModelSpec(backend: 'gpu', mtp: true, maxTokens: 2048),
      );

      final c2 = KittConfig.decode(c.encode());

      expect(c2.portalToken, 'tok123');
      expect(c2.allowlist, ['Mom', '+84123456789']);
      expect(c2.announceMode, AnnounceMode.senderOnly);
      expect(c2.announceCooldownSeconds, 60);
      expect(c2.quietHours, [22, 7]);
      expect(c2.wakeWord, 'copilot');
      expect(c2.continuousConversation, isFalse);
      expect(c2.followUpWindowSeconds, 10);
      expect(c2.autoSpeakerphone, isFalse);
      expect(c2.model.backend, 'gpu');
      expect(c2.model.mtp, isTrue);
      expect(c2.model.maxTokens, 2048);
      expect(c2.quietHoursObj!.covers(DateTime(2026, 1, 1, 23)), isTrue);
      expect(c2.quietHoursObj!.covers(DateTime(2026, 1, 1, 12)), isFalse);
    });

    test('decoding defaults when fields are missing', () {
      final c = KittConfig.decode('{}');
      expect(c.portalPort, 8080);
      expect(c.wakeWord, 'copilot');
      expect(c.continuousConversation, isTrue);
      expect(c.followUpWindowSeconds, 8);
      expect(c.autoSpeakerphone, isTrue);
      expect(c.announcedPackages, contains('com.viber.voip'));
      expect(c.model.source, contains('gemma-4-E2B'));
    });

    test('portal base url is derived', () {
      final c = KittConfig(portalHost: '127.0.0.1', portalPort: 8080);
      expect(c.portalBase.toString(), 'http://127.0.0.1:8080');
    });

    test('encode produces valid json', () {
      final c = KittConfig();
      expect(jsonDecode(c.encode()), isA<Map<String, dynamic>>());
    });
  });
}

import 'package:test/test.dart';
import 'package:kitt/kitt.dart';

/// Fake Portal: serves queued a11y trees, records every action. phoneState
/// always reports the macro's app so verifyForeground passes.
class FakePortal implements PortalGateway {
  final List<String> a11yQueue;
  final taps = <String>[];
  final typedTexts = <String>[];
  final startedApps = <String>[];
  final swipes = <List<int>>[];
  final keys = <int>[];
  String foreground;

  FakePortal({required this.a11yQueue, this.foreground = 'com.viber.voip'});

  @override
  Future<String> a11yTree({bool full = false}) async {
    if (a11yQueue.isEmpty) return '{}';
    return a11yQueue.removeAt(0);
  }

  @override
  Future<void> tap(int x, int y) async => taps.add('$x,$y');

  @override
  Future<void> inputText(String text, {bool clear = true}) async =>
      typedTexts.add(text);

  @override
  Future<bool> startApp(String package) async {
    startedApps.add(package);
    return true;
  }

  @override
  Future<PhoneState> phoneState() async =>
      PhoneState(packageName: foreground);

  @override
  Future<void> swipe({
    required int x1,
    required int y1,
    required int x2,
    required int y2,
    int durationMs = 300,
  }) async =>
      swipes.add([x1, y1, x2, y2]);

  @override
  Future<void> pressKey(int keyCode) async => keys.add(keyCode);

  @override
  Future<void> pressGlobal(int action) async => keys.add(action);

  @override
  Future<bool> ping() async => true;
}

/// No real waiting during tests.
Future<void> instantSnooze(Duration d) async {}

String jsonOf(List<Map<String, dynamic>> nodes) => _json(nodes);void main() {
  group('MacroExecutor / viberSendMessage', () {
    test('happy path: search, contact, message field, send', () async {
      final portal = FakePortal(a11yQueue: [
        // after start: home screen with search
        jsonOf([node('Search', clickable: true, editable: true)]),
        // after typing contact: results list
        jsonOf([node('Mom', clickable: true)]),
        // inside chat: message field
        jsonOf([node('Type a message', clickable: true, editable: true)]),
        // message typed: send button
        jsonOf([node('Send', clickable: true)]),
      ]);
      final exec = MacroExecutor(portal: portal, snooze: instantSnooze);

      final r = await exec.run(
        viberSendMessage,
        variables: {'contact': 'Mom', 'message': 'on my way'},
      );

      expect(r.ok, isTrue, reason: r.log.join('\n'));
      expect(portal.startedApps, ['com.viber.voip']);
      expect(portal.typedTexts, ['Mom', 'on my way']);
      expect(portal.taps, hasLength(4));
    });

    test('missing send button fails the macro with a step detail', () async {
      final portal = FakePortal(a11yQueue: [
        jsonOf([node('Search', clickable: true)]),
        jsonOf([node('Mom', clickable: true)]),
        jsonOf([node('Type a message', clickable: true, editable: true)]),
        jsonOf([node('Nothing here')]),
        jsonOf([node('Nothing here')]),
        jsonOf([node('Nothing here')]),
        jsonOf([node('Nothing here')]),
      ]);
      final exec = MacroExecutor(portal: portal, snooze: instantSnooze);

      final r = await exec.run(
        viberSendMessage,
        variables: {'contact': 'Mom', 'message': 'hi'},
      );

      expect(r.ok, isFalse);
      expect(r.detail, contains('Send'));
    });

    test('verifyForeground fails fast on wrong app', () async {
      final portal = FakePortal(
        a11yQueue: [],
        foreground: 'com.android.launcher',
      );
      final exec = MacroExecutor(portal: portal, snooze: instantSnooze);

      final r = await exec.run(
        Macro(
          id: 't',
          label: 't',
          appPackage: 'com.viber.voip',
          steps: const [
            MacroStep(MacroAction.verifyForeground, appPackage: 'com.viber.voip', attempts: 2),
          ],
        ),
      );

      expect(r.ok, isFalse);
      expect(r.detail, contains('foreground'));
    });
  });

  group('answerIncomingCall', () {
    test('uses the Answer button when present', () async {
      final portal = FakePortal(a11yQueue: [
        jsonOf([node('Answer', clickable: true)]),
      ]);
      final exec = MacroExecutor(portal: portal, snooze: instantSnooze);

      final r = await exec.run(answerIncomingCall);

      expect(r.ok, isTrue);
      expect(portal.taps, hasLength(1));
      expect(portal.swipes, isEmpty);
    });

    test('falls back to swipe when only the gesture exists', () async {
      final portal = FakePortal(a11yQueue: [
        jsonOf([node('Incoming call')]), // not clickable
        jsonOf([node('Incoming call')]),
        jsonOf([node('Incoming call')]),
      ]);
      final exec = MacroExecutor(portal: portal, snooze: instantSnooze);

      final r = await exec.run(answerIncomingCall);

      expect(r.ok, isTrue);
      expect(portal.taps, isEmpty);
      expect(portal.swipes, hasLength(1));
    });
  });

  group('label drift', () {
    test('alternative candidates are tried in order', () async {
      final portal = FakePortal(a11yQueue: [
        jsonOf([
          node('Write a message', clickable: true, editable: true),
        ]),
      ]);
      final exec = MacroExecutor(portal: portal, snooze: instantSnooze);

      final r = await exec.run(
        Macro(
          id: 'drift',
          label: 'drift',
          appPackage: 'x',
          steps: const [
            MacroStep(MacroAction.tapLabel, labelCandidates: [
              'Type a message',
              'Write a message',
            ], attempts: 2),
          ],
        ),
      );

      expect(r.ok, isTrue);
      expect(portal.taps, hasLength(1));
    });
  });
}

Map<String, dynamic> node(
  String text, {
  bool clickable = false,
  bool editable = false,
}) =>
    {
      'class_name': 'android.view.View',
      'text': text,
      if (clickable) 'clickable': true,
      if (editable) 'editable': true,
      'bounds': '0,0,1080,200',
    };

String _json(List<Map<String, dynamic>> nodes) =>
    '{"class_name":"Frame","children":[${nodes.map((n) => '{"class_name":"android.view.View","text":"${n['text']}"${n['clickable'] == true ? ',"clickable":true' : ''}${n['editable'] == true ? ',"editable":true' : ''},"bounds":"0,0,1080,200"}').join(',')}]}';

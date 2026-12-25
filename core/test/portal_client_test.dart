import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:kitt/kitt.dart';

void main() {
  group('PortalClient', () {
    test('ping returns true on 200', () async {
      final client = PortalClient(
        token: 'tok',
        client: MockClient((req) async => http.Response('{"ok":true}', 200)),
      );
      expect(await client.ping(), isTrue);
    });

    test('ping returns false when portal is down', () async {
      final client = PortalClient(
        token: 'tok',
        client: MockClient((req) async => throw Exception('refused')),
      );
      expect(await client.ping(), isFalse);
    });

    test('tap posts coordinates with bearer auth', () async {
      Uri? captured;
      final client = PortalClient(
        token: 'sekrit',
        client: MockClient((req) async {
          captured = req.url;
          expect(req.headers['Authorization'], 'Bearer sekrit');
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['x'], 100);
          expect(body['y'], 200);
          return http.Response('{}', 200);
        }),
      );
      await client.tap(100, 200);
      expect(captured!.path, '/tap');
    });

    test('inputText sends base64_text (UTF-8, clear flag)', () async {
      String? sent;
      bool? clear;
      final client = PortalClient(
        token: 't',
        client: MockClient((req) async {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          sent = body['base64_text'] as String;
          clear = body['clear'] as bool;
          return http.Response('{}', 200);
        }),
      );
      await client.inputText('héllo 안녕');
      expect(utf8.decode(base64Decode(sent!)), 'héllo 안녕');
      expect(clear, isTrue);

      await client.inputText('append', clear: false);
      expect(clear, isFalse);
    });

    test('phoneState tolerates currentApp key variant', () async {
      final client = PortalClient(
        token: 't',
        client: MockClient((req) async =>
            http.Response('{"currentApp": "com.viber.voip", "keyboardVisible": true}', 200)),
      );
      final s = await client.phoneState();
      expect(s.packageName, 'com.viber.voip');
      expect(s.keyboardVisible, isTrue);
    });

    test('phoneState unwraps the Portal envelope (verified v0.7.25 shape)',
        () async {
      final client = PortalClient(
        token: 't',
        client: MockClient((req) async => http.Response(
            '{"status":"success","result":"{\\"currentApp\\":\\"Settings\\",\\"packageName\\":\\"com.android.settings\\",\\"activityName\\":\\"com.android.settings.MiuiSettings\\",\\"keyboardVisible\\":false,\\"isEditable\\":false,\\"focusedElement\\":{\\"resourceId\\":\\"\\"}}"}',
            200)),
      );
      final s = await client.phoneState();
      expect(s.packageName, 'com.android.settings');
      expect(s.activity, 'com.android.settings.MiuiSettings');
      expect(s.keyboardVisible, isFalse);
    });

    test('phoneState tolerates currentApp key variant', () async {
      final client = PortalClient(
        token: 't',
        client: MockClient((req) async =>
            http.Response('{"currentApp": "com.viber.voip", "keyboardVisible": true}', 200)),
      );
      final s = await client.phoneState();
      expect(s.packageName, 'com.viber.voip');
      expect(s.keyboardVisible, isTrue);
    });

    test('a11yTree unwraps the envelope (result is a JSON-encoded array)',
        () async {
      final client = PortalClient(
        token: 't',
        client: MockClient((req) async => http.Response(
            '{"status":"success","result":"[{\\"index\\":1,\\"resourceId\\":\\"\\",\\"className\\":\\"TextView\\",\\"text\\":\\"Send\\",\\"bounds\\":\\"0, 0, 1080, 200\\",\\"children\\":[]}]"}',
            200)),
      );
      final raw = await client.a11yTree();
      final tree = parseA11yTree(raw);
      expect(tree, isNotNull);
      expect(findByLabels(tree!, ['send']), isNotNull);
    });

    test('a11y_tree_full route is used when full=true', () async {
      final paths = <String>[];
      final client = PortalClient(
        token: 't',
        client: MockClient((req) async {
          paths.add(req.url.path);
          return http.Response('{"status":"success","result":"[]"}', 200);
        }),
      );
      await client.a11yTree(full: true);
      expect(paths, ['/a11y_tree_full']);
    });

    test('startApp returns false on server error instead of throwing', () async {
      final client = PortalClient(
        token: 't',
        client: MockClient((req) async => http.Response('nope', 500)),
      );
      expect(await client.startApp('com.viber.voip'), isFalse);
    });

    test('error carries status code', () async {
      final client = PortalClient(
        token: 't',
        client: MockClient((req) async => http.Response('denied', 401)),
      );
      await expectLater(
        client.phoneState(),
        throwsA(isA<PortalException>()
            .having((e) => e.statusCode, 'statusCode', 401)),
      );
    });
  });
}

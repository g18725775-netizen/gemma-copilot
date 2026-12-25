// ignore_for_file: avoid_print
/// Live end-to-end probe of the real Portal server using the core client.
///
/// Usage (with `adb forward tcp:18080 tcp:8080` active):
///   dart run tool/portal_probe.dart --base http://127.0.0.1:18080 --token <tok>
import 'dart:io';

import 'package:http/http.dart';
import 'package:kitt/kitt.dart';

Future<void> main(List<String> args) async {
  String base = 'http://127.0.0.1:18080';
  String token = '';
  for (var i = 0; i < args.length - 1; i++) {
    if (args[i] == '--base') base = args[i + 1];
    if (args[i] == '--token') token = args[i + 1];
  }
  if (token.isEmpty) {
    stderr.writeln('usage: portal_probe --base <url> --token <bearer>');
    exit(2);
  }

  final portal = PortalClient(
    token: token,
    client: Client(),
    baseUrl: Uri.parse(base),
    timeout: const Duration(seconds: 10),
  );

  print('[1] ping: ${await portal.ping()}');
  if (!await portal.ping()) exit(1);

  final state = await portal.phoneState();
  print('[2] phone_state: ${state.toJson()}');

  print('[2b] startApp(Settings) via POST /app: '
      '${await portal.startApp('com.android.settings')}');
  await Future<void>.delayed(const Duration(seconds: 2));

  final tree = parseA11yTree(await portal.a11yTree());
  print('[3] tree parsed: ${tree != null}');
  if (tree == null) exit(1);
  final compressed = compressA11y(tree);
  final lines = compressed.split('\n');
  print('    ${lines.length} actionable/content nodes; first 12:');
  for (final l in lines.take(12)) {
    print('      $l');
  }

  const candidates = ['Bluetooth', 'Wi-Fi', 'WLAN', 'About phone', 'Display'];
  A11yNode? target;
  String? matched;
  for (final c in candidates) {
    target = findByLabels(tree, [c]);
    if (target != null) {
      matched = c;
      break;
    }
  }
  if (target == null) {
    print('[4] no known label found on this screen; skipping tap test');
    exit(0);
  }
  final b = target.bounds!;
  print('[4] tapping "$matched" at (${b.centerX}, ${b.centerY})');
  await portal.tap(b.centerX, b.centerY);
  await Future<void>.delayed(const Duration(milliseconds: 1500));

  final after = await portal.phoneState();
  print('[5] phone_state after tap: ${after.toJson()}');
  print(after.packageName != state.packageName || after.activity != state.activity
      ? '[OK] tap changed the screen - core client verified end-to-end'
      : '[warn] screen unchanged (may still be fine for same-activity nav)');

  print('[6] pressGlobal(1)=BACK: status');
  await portal.pressGlobal(1);
  await Future<void>.delayed(const Duration(milliseconds: 1200));
  print('    back to: ${(await portal.phoneState()).toJson()}');
  Client().close();
}

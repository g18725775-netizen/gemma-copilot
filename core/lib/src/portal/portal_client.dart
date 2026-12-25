import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// A screen element extracted from Portal's accessibility tree.
class PhoneState {
  final String packageName;
  final String? activity;
  final String? focusedText;
  final bool keyboardVisible;
  final bool isEditable;

  const PhoneState({
    required this.packageName,
    this.activity,
    this.focusedText,
    this.keyboardVisible = false,
    this.isEditable = false,
  });

  factory PhoneState.fromJson(Map<String, dynamic> j) => PhoneState(
        packageName: (j['packageName'] ??
                j['currentApp'] ??
                j['package'] ??
                'unknown')
            .toString(),
        activity: j['activityName']?.toString() ?? j['activity']?.toString(),
        focusedText: j['focusedText']?.toString(),
        keyboardVisible: j['keyboardVisible'] == true,
        isEditable: j['isEditable'] == true,
      );

  Map<String, dynamic> toJson() => {
        'packageName': packageName,
        if (activity != null && activity!.isNotEmpty) 'activity': activity,
        if (focusedText != null && focusedText!.isNotEmpty)
          'focusedText': focusedText,
        'keyboardVisible': keyboardVisible,
        'isEditable': isEditable,
      };
}

/// Centralized endpoint paths — verified against Portal v0.7.25 on-device
/// (Android, verified 2026-09).
///
/// HTTP (port 8080, Bearer token): every response is an envelope
/// `{"status":"success","result":<...>}`; `result` is often a JSON-encoded
/// string. Tap/swipe/keyboard are HTTP; **app start/stop is WebSocket-only**
/// in 0.7.x — launch apps via a native intent instead.
class PortalRoutes {
  final String ping;
  final String phoneState;
  final String a11yTree;
  final String a11yTreeFull;
  final String tap;
  final String swipe;
  final String inputText;
  final String pressKey;
  final String clearInput;
  final String startApp;
  final String stopApp;
  final String packages;
  final String screenshot;

  const PortalRoutes({
    this.ping = '/ping',
    this.phoneState = '/phone_state',
    this.a11yTree = '/a11y_tree',
    this.a11yTreeFull = '/a11y_tree_full',
    this.tap = '/tap',
    this.swipe = '/swipe',
    this.inputText = '/keyboard/input',
    this.pressKey = '/keyboard/key',
    this.clearInput = '/keyboard/clear',
    // Verified: the launch action is named "app" (v0.7.25 source).
    this.startApp = '/app',
    this.stopApp = '/app/stop',
    this.packages = '/packages',
    this.screenshot = '/screenshot',
  });
}

class PortalException implements Exception {
  final String message;
  final int? statusCode;

  PortalException(this.message, {this.statusCode});

  @override
  String toString() =>
      'PortalException(${statusCode ?? 'no status'}): $message';
}

/// Minimal interface so macros and tools can be tested against a fake.
abstract class PortalGateway {
  Future<bool> ping();
  Future<PhoneState> phoneState();
  Future<String> a11yTree({bool full});
  Future<void> tap(int x, int y);
  Future<void> swipe({
    required int x1,
    required int y1,
    required int x2,
    required int y2,
    int durationMs,
  });
  Future<void> inputText(String text, {bool clear});
  Future<void> pressKey(int keyCode);

  /// AccessibilityService global action: 1=back, 2=home, 3=recents.
  Future<void> pressGlobal(int action);

  Future<bool> startApp(String package);
}

/// HTTP client for the Mobilerun Portal app running on the same phone
/// (default http://127.0.0.1:8080, Bearer token shown in Portal's UI).
class PortalClient implements PortalGateway {
  final http.Client _client;
  final Uri _base;
  final String _token;
  final PortalRoutes routes;
  final Duration timeout;

  PortalClient({
    required String token,
    http.Client? client,
    Uri? baseUrl,
    this.routes = const PortalRoutes(),
    this.timeout = const Duration(seconds: 8),
  })  : _token = token,
        _client = client ?? http.Client(),
        _base = baseUrl ?? Uri.parse('http://127.0.0.1:8080');

  Map<String, String> get _headers => {
        'Authorization': 'Bearer $_token',
        'Content-Type': 'application/json',
      };

  Future<http.Response> _send(Future<http.Response> Function() fn) async {
    try {
      return await fn().timeout(timeout);
    } on PortalException {
      rethrow;
    } catch (e) {
      throw PortalException('portal unreachable: $e');
    }
  }

  Future<Map<String, dynamic>?> _get(String path) async {
    final res = await _send(
        () => _client.get(_base.replace(path: path), headers: _headers));
    return _decode(res);
  }

  Future<Map<String, dynamic>?> _post(String path, Map<String, dynamic> body) async {
    final res = await _send(() => _client.post(
          _base.replace(path: path),
          headers: _headers,
          body: jsonEncode(body),
        ));
    return _decode(res);
  }

  Map<String, dynamic>? _decode(http.Response res) {
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw PortalException(
        'portal returned ${res.statusCode}: ${_bodySnippet(res)}',
        statusCode: res.statusCode,
      );
    }
    if (res.body.isEmpty) return null;
    try {
      final v = jsonDecode(res.body);
      if (v is Map<String, dynamic>) return _unwrapEnvelope(v);
      return {'value': v};
    } catch (_) {
      return {'raw': res.body};
    }
  }

  /// Portal answers `{"status":"success","result":<...>}` where `result` is
  /// often a JSON-encoded string (e.g. the whole phone state or tree).
  /// Unwrap it so callers see the payload; parse `result` strings that are
  /// valid JSON, else expose them as `{'resultText': ...}`.
  static Map<String, dynamic>? _unwrapEnvelope(Map<String, dynamic> v) {
    if (!v.containsKey('result')) return v;
    final r = v['result'];
    if (r is Map<String, dynamic>) return r;
    if (r is String) {
      try {
        final decoded = jsonDecode(r);
        if (decoded is Map<String, dynamic>) return decoded;
        return {'resultValue': decoded};
      } catch (_) {
        return {'resultText': r};
      }
    }
    if (r is List) return {'resultValue': r};
    return {'result': r};
  }

  static String _bodySnippet(http.Response res) {
    final body = res.body;
    return body.length > 200 ? body.substring(0, 200) : body;
  }

  @override
  Future<bool> ping() async {
    try {
      await _get(routes.ping);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<PhoneState> phoneState() async {
    final j = await _get(routes.phoneState);
    return PhoneState.fromJson(j ?? {});
  }

  @override
  Future<String> a11yTree({bool full = false}) async {
    final j = await _get(full ? routes.a11yTreeFull : routes.a11yTree);
    if (j == null) return '';
    if (j.containsKey('resultValue')) return jsonEncode(j['resultValue']);
    if (j.containsKey('resultText')) return j['resultText'] as String;
    return jsonEncode(j);
  }

  @override
  Future<void> tap(int x, int y) async {
    await _post(routes.tap, {'x': x, 'y': y});
  }

  @override
  Future<void> swipe({
    required int x1,
    required int y1,
    required int x2,
    required int y2,
    int durationMs = 300,
  }) async {
    // Field names verified from Portal source: camelCase, duration (ms).
    await _post(routes.swipe, {
      'startX': x1,
      'startY': y1,
      'endX': x2,
      'endY': y2,
      'duration': durationMs,
    });
  }

  @override
  Future<void> inputText(String text, {bool clear = true}) async {
    // Verified: field is base64_text (UTF-8); clear defaults true on the
    // server and wipes the focused field before typing.
    final Uint8List bytes = utf8.encode(text);
    await _post(routes.inputText, {
      'base64_text': base64Encode(bytes),
      'clear': clear,
    });
  }

  @override
  Future<void> pressKey(int keyCode) async {
    // Unicode-oriented (IME) key input; field is key_code. For BACK/HOME/
    // RECENTS use pressGlobal instead.
    await _post(routes.pressKey, {'key_code': keyCode});
  }

  @override
  Future<void> pressGlobal(int action) async {
    // AccessibilityService global actions: 1=back, 2=home, 3=recents.
    await _post('/global', {'action': action});
  }

  @override
  Future<bool> startApp(String package) async {
    try {
      // Verified: the action name is "app" (not "start_app") — HTTP works.
      final j = await _post(routes.startApp, {'package': package});
      return j == null || j['error'] == null;
    } on PortalException {
      return false;
    }
  }

  void close() => _client.close();
}

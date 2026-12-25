import 'dart:convert';

/// A single tool call extracted from model output.
class ParsedToolCall {
  final String name;
  final Map<String, dynamic> args;

  /// The raw text span the call was parsed from; kept for traces/logs.
  final String raw;

  const ParsedToolCall(this.name, this.args, this.raw);

  @override
  String toString() => 'ParsedToolCall($name, $args)';
}

/// Extracts tool calls from Gemma's text output.
///
/// Gemma has no native tool-call format on llama.cpp/LiteRT paths, so calls
/// arrive as plain text in a number of shapes. In order of trust:
///   1. `<tool_call>{...}</tool_call>` tags
///   2. fenced code blocks containing a JSON object
///   3. any balanced `{...}` object in the text
///
/// Recognized object shapes (key variants absorbed):
///   {"name": "sms_send", "args": {...}}
///   {"tool": "sms_send", "arguments": {...}}
///   {"function": {"name": "sms_send", "arguments": "{...json string...}"}}  (OpenAI-style)
///   {"action": "sms_send", "to": "...", "body": "..."}                      (flat)
///
/// Conservative repair is applied before giving up: trailing commas are
/// stripped. Anything else is left to the agent loop's retry feedback.
class ToolCallParser {
  static final _tagRegex = RegExp(
    r'<tool_call>\s*([\s\S]*?)\s*</tool_call>',
    caseSensitive: false,
  );
  static final _fenceRegex = RegExp(r'```(?:json|tool_code|tool)?\s*([\s\S]*?)```');

  /// Returns the first tool call in [text], or null.
  static ParsedToolCall? parse(String text) {
    final all = parseAll(text);
    return all.isEmpty ? null : all.first;
  }

  /// Returns every tool call found, in document order.
  static List<ParsedToolCall> parseAll(String text) {
    final results = <ParsedToolCall>[];

    void tryCandidate(String candidate, String raw) {
      final decoded = _tryDecode(candidate);
      if (decoded == null) return;
      final call = _normalize(decoded, raw);
      if (call != null) results.add(call);
    }

    for (final m in _tagRegex.allMatches(text)) {
      tryCandidate(m.group(1)!, m.group(0)!);
    }
    if (results.isNotEmpty) return results;

    for (final m in _fenceRegex.allMatches(text)) {
      tryCandidate(m.group(1)!, m.group(0)!);
    }
    if (results.isNotEmpty) return results;

    for (final obj in balancedJsonObjects(text)) {
      tryCandidate(obj, obj);
      if (results.isNotEmpty) return results; // act on one call at a time
    }
    return results;
  }

  /// Heuristic used by the agent loop to distinguish "the model tried and
  /// failed to emit a tool call" (worth one retry with feedback) from "the
  /// model is just talking" (a legitimate final answer).
  static bool looksLikeBrokenToolCall(String text) {
    final hasBrace = text.contains('{');
    final hasNameKey =
        text.contains('"name"') || text.contains("'name'") || text.contains('tool');
    final noTag = !text.contains('<tool_call>');
    return hasBrace && hasNameKey && noTag;
  }

  static Map<String, dynamic>? _tryDecode(String s) {
    final trimmed = s.trim();
    final candidates = <String>[
      trimmed,
      // strip trailing commas before } or ]
      trimmed.replaceAllMapped(RegExp(r',\s*([}\]])'), (m) => m.group(1)!),
    ];
    for (final c in candidates) {
      try {
        final v = jsonDecode(c);
        if (v is Map<String, dynamic>) return v;
      } catch (_) {
        // keep trying
      }
    }
    return null;
  }

  static ParsedToolCall? _normalize(Map<String, dynamic> decoded, String raw) {
    String? name;
    Map<String, dynamic>? args;

    final function = decoded['function'];
    if (function is Map) {
      name = _asNonEmptyString(function['name']);
      args = _extractArgs(function);
    }

    if (name == null) {
      for (final k in const ['name', 'tool', 'tool_name', 'function_name', 'action_name']) {
        final v = _asNonEmptyString(decoded[k]);
        if (v != null) {
          name = v;
          break;
        }
      }
      args = _extractArgs(decoded);
    }

    // Flat style: {"action": "sms_send", "to": "...", "body": "..."}
    if (name == null) {
      final action = _asNonEmptyString(decoded['action']);
      final hasExplicitArgs = decoded.containsKey('args') ||
          decoded.containsKey('arguments') ||
          decoded.containsKey('parameters');
      if (action != null && !hasExplicitArgs) {
        name = action;
        args = Map<String, dynamic>.from(decoded)..remove('action');
      }
    }

    if (name == null) return null;
    return ParsedToolCall(name.trim(), args ?? <String, dynamic>{}, raw);
  }

  static Map<String, dynamic>? _extractArgs(Map<dynamic, dynamic> m) {
    for (final k in const ['args', 'arguments', 'parameters', 'params', 'input']) {
      final v = m[k];
      if (v == null) continue;
      if (v is Map<String, dynamic>) return v;
      if (v is Map) return v.map((key, value) => MapEntry(key.toString(), value));
      if (v is String) {
        if (v.trim().isEmpty) return <String, dynamic>{};
        final decodedArgs = _tryDecode(v);
        if (decodedArgs != null) return decodedArgs;
      }
    }
    return null;
  }

  static String? _asNonEmptyString(Object? v) {
    if (v is String && v.trim().isNotEmpty) return v.trim();
    return null;
  }
}

/// Yields balanced top-level `{...}` substrings. String-aware: braces and
/// quotes inside JSON strings are ignored, escape sequences respected.
Iterable<String> balancedJsonObjects(String text) sync* {
  var depth = 0;
  var start = -1;
  var inString = false;
  var escaped = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      continue;
    }
    if (ch == '"') {
      inString = true;
    } else if (ch == '{') {
      if (depth == 0) start = i;
      depth++;
    } else if (ch == '}') {
      if (depth > 0) {
        depth--;
        if (depth == 0 && start >= 0) {
          yield text.substring(start, i + 1);
          start = -1;
        }
      }
    }
  }
}

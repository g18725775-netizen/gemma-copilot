import 'dart:convert';

/// Outcome of running one tool. [output] is the text fed back to the model.
class ToolResult {
  final bool ok;
  final String output;

  const ToolResult.ok(this.output) : ok = true;
  const ToolResult.error(this.output) : ok = false;

  @override
  String toString() => 'ToolResult(${ok ? 'ok' : 'error'}, $output)';
}

typedef ToolHandler = Future<Object?> Function(Map<String, dynamic> args);

/// One declared tool parameter.
class ToolParam {
  final String name;
  final String type; // string | int | number | boolean | array | object
  final bool required;
  final String description;

  const ToolParam(this.name, this.type, {this.required = true, this.description = ''});
}

/// Declaration of a tool the model may call.
class ToolSpec {
  final String name;
  final String description;
  final List<ToolParam> params;

  /// Dangerous tools (send SMS, place calls, send chat messages) require
  /// explicit user confirmation or an allowlisted recipient.
  final bool dangerous;

  const ToolSpec({
    required this.name,
    required this.description,
    this.params = const [],
    this.dangerous = false,
  });

  /// Returns an error string if [args] are invalid, else null.
  String? validate(Map<String, dynamic> args) {
    for (final p in params) {
      final v = args[p.name];
      if (v == null) {
        if (p.required) return 'missing required argument "${p.name}"';
        continue;
      }
      if (!_typeOk(p.type, v)) return 'argument "${p.name}" must be a ${p.type}';
    }
    return null;
  }

  static bool _typeOk(String type, Object? v) {
    switch (type) {
      case 'string':
        return v is String;
      case 'int':
        return v is int;
      case 'number':
        return v is num;
      case 'boolean':
        return v is bool;
      case 'array':
        return v is List;
      case 'object':
        return v is Map;
      default:
        return true;
    }
  }

  /// Compact schema embedded into the system prompt.
  String toPromptSchema() {
    final paramList = params.map((p) {
      final opt = p.required ? '' : ', optional';
      final desc = p.description.isEmpty ? '' : ' - ${p.description}';
      return '"${p.name}" (${p.type}$opt)$desc';
    }).join(', ');
    final flag = dangerous ? ' [dangerous: confirm with user first]' : '';
    final argsPart = paramList.isEmpty ? '' : ' Args: $paramList.';
    return '- $name$flag: $description.$argsPart';
  }

  /// OpenAPI / JSON-Schema map suitable for native function-calling runtimes.
  Map<String, dynamic> toJsonSchemaMap() {
    final properties = <String, dynamic>{};
    final required = <String>[];
    for (final p in params) {
      final jsonType = p.type == 'int' ? 'integer' : (p.type == 'bool' ? 'boolean' : p.type);
      properties[p.name] = {
        'type': jsonType,
        if (p.description.isNotEmpty) 'description': p.description,
      };
      if (p.required) required.add(p.name);
    }
    return {
      'name': name,
      'description': description,
      'parameters': {
        'type': 'object',
        'properties': properties,
        if (required.isNotEmpty) 'required': required,
      },
    };
  }
}

/// Registry of executable tools. The agent loop looks specs up for
/// validation/guardrails and runs handlers here so every call is logged in
/// one place.
class ToolRegistry {
  final Map<String, ToolSpec> _specs = {};
  final Map<String, ToolHandler> _handlers = {};

  void register(ToolSpec spec, ToolHandler handler) {
    _specs[spec.name] = spec;
    _handlers[spec.name] = handler;
  }

  bool contains(String name) => _specs.containsKey(name);
  ToolSpec? spec(String name) => _specs[name];
  List<ToolSpec> get specs => _specs.values.toList(growable: false);

  /// The tool block appended to the system prompt.
  String promptBlock() => specs.map((s) => s.toPromptSchema()).join('\n');

  /// JSON-encoded native function-calling schemas for engines that support them.
  List<String> jsonSchemas() =>
      specs.map((s) => jsonEncode(s.toJsonSchemaMap())).toList(growable: false);

  Future<ToolResult> execute(String name, Map<String, dynamic> args) async {
    final spec = _specs[name];
    final handler = _handlers[name];
    if (spec == null || handler == null) {
      return ToolResult.error('unknown tool "$name"');
    }
    final err = spec.validate(args);
    if (err != null) return ToolResult.error(err);
    try {
      final out = await handler(args);
      if (out is String) return ToolResult.ok(out);
      return ToolResult.ok(jsonEncode(out ?? {'ok': true}));
    } catch (e) {
      return ToolResult.error('tool "$name" failed: $e');
    }
  }
}

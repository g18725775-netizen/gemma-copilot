/// Role-tagged chat message.
class LmMessage {
  final String role; // system | user | assistant | tool
  final String content;

  const LmMessage(this.role, this.content);

  Map<String, dynamic> toJson() => {'role': role, 'content': content};

  @override
  String toString() => '$role: $content';
}

/// Which model to load and how.
class LmModelSpec {
  final String name;

  /// Path on device or Hugging Face repo id (`litert-community/gemma-4-E2B-it-litert-lm`).
  final String source;

  /// cpu | gpu (LiteRT-LM backend; GPU means OpenCL with OpenGL fallback).
  final String backend;

  /// Multi-token prediction (speculative decoding). GPU-only per Gilbeot:
  /// on CPU the drafter overhead makes it slower.
  final bool mtp;
  final int maxTokens;
  final double temperature;

  const LmModelSpec({
    this.name = 'gemma-4-E2B-it',
    this.source = 'litert-community/gemma-4-E2B-it-litert-lm',
    this.backend = 'cpu',
    this.mtp = false,
    this.maxTokens = 2048,
    this.temperature = 1.0,
  });

  /// Fast default preset (Gemma 4 E2B).
  factory LmModelSpec.e2b({String backend = 'cpu', bool mtp = false}) => LmModelSpec(
        name: 'gemma-4-E2B-it',
        source: 'litert-community/gemma-4-E2B-it-litert-lm',
        backend: backend,
        mtp: mtp,
        maxTokens: 2048,
        temperature: 1.0,
      );

  /// Higher-quality conversational preset for 12 GB devices (Gemma 4 E4B).
  factory LmModelSpec.e4b({String backend = 'cpu', bool mtp = false}) => LmModelSpec(
        name: 'gemma-4-E4B-it',
        source: 'litert-community/gemma-4-E4B-it-litert-lm',
        backend: backend,
        mtp: mtp,
        maxTokens: 2048,
        temperature: 1.0,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'source': source,
        'backend': backend,
        'mtp': mtp,
        'maxTokens': maxTokens,
        'temperature': temperature,
      };

  static LmModelSpec fromJson(Map<String, dynamic> j) => LmModelSpec(
        name: j['name'] as String? ?? 'gemma-4-E2B-it',
        source: j['source'] as String? ?? 'litert-community/gemma-4-E2B-it-litert-lm',
        backend: j['backend'] as String? ?? 'cpu',
        mtp: j['mtp'] as bool? ?? false,
        maxTokens: j['maxTokens'] as int? ?? 2048,
        temperature: (j['temperature'] as num?)?.toDouble() ?? 1.0,
      );
}

/// Abstraction over the on-device LLM runtime so the agent loop and the whole
/// test suite run against a stub, while the app wires in LiteRT-LM via the
/// forked flutter_gemma plugin.
abstract class LmEngine {
  String get backend; // 'cpu' | 'gpu' | 'stub' | ...
  bool get mtpEnabled;
  bool get loaded;
  String? get loadError;

  Future<void> load(LmModelSpec spec);

  /// One completion over [messages]. Tool declarations are already embedded in
  /// the system message by the agent loop (Gemma is prompt-based tool
  /// calling); [toolSchemas] is informational for engines that can do native
  /// function calling.
  Future<String> chat(
    List<LmMessage> messages, {
    List<String> toolSchemas = const [],
    double? temperature,
    void Function(String token)? onToken,
  });

  Future<void> close();
}

/// Records backend/meta reported by the runtime - the M0 benchmark screen
/// surfaces this plus measured tok/s.
class EngineInfo {
  final String backend;
  final bool mtp;
  final double? prefillTokensPerSec;
  final double? decodeTokensPerSec;
  final int? rssMb;

  const EngineInfo({
    required this.backend,
    required this.mtp,
    this.prefillTokensPerSec,
    this.decodeTokensPerSec,
    this.rssMb,
  });

  Map<String, dynamic> toJson() => {
        'backend': backend,
        'mtp': mtp,
        'prefillTokensPerSec': prefillTokensPerSec,
        'decodeTokensPerSec': decodeTokensPerSec,
        'rssMb': rssMb,
      };
}

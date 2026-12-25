import 'dart:collection';

import 'lm_engine.dart';

/// Deterministic engine for tests and emulator smoke runs: returns scripted
/// replies in order and records every request it sees.
class ScriptedEngine implements LmEngine {
  final Queue<String> _replies;
  final List<List<LmMessage>> requests = [];
  String? _loadError;

  ScriptedEngine(List<String> replies) : _replies = Queue<String>.from(replies);

  /// Convenience factory for the common two-phase shape: act, then speak.
  ScriptedEngine.toolThenReply(String toolJson, String reply)
      : this([toolJson, reply]);

  @override
  String get backend => 'stub';

  @override
  bool get mtpEnabled => false;

  @override
  bool get loaded => true;

  @override
  String? get loadError => _loadError;

  @override
  Future<void> load(LmModelSpec spec) async {}

  @override
  Future<String> chat(
    List<LmMessage> messages, {
    List<String> toolSchemas = const [],
    double? temperature,
    void Function(String token)? onToken,
  }) async {
    requests.add(List.unmodifiable(messages));
    if (_replies.isEmpty) {
      throw StateError('ScriptedEngine has no more scripted replies');
    }
    return _replies.removeFirst();
  }

  @override
  Future<void> close() async {}

  /// The system prompt the agent loop last sent (tool schemas included).
  String? get lastSystemPrompt {
    if (requests.isEmpty) return null;
    for (final m in requests.last) {
      if (m.role == 'system') return m.content;
    }
    return null;
  }
}

/// Engine that always fails to load - used to test graceful degradation paths
/// (voice loop must still announce notifications when the model is down).
class FailingEngine implements LmEngine {
  @override
  String get backend => 'stub';

  @override
  bool get mtpEnabled => false;

  @override
  bool get loaded => false;

  @override
  String? get loadError => 'simulated load failure';

  @override
  Future<void> load(LmModelSpec spec) async {
    throw StateError('simulated load failure');
  }

  @override
  Future<String> chat(
    List<LmMessage> messages, {
    List<String> toolSchemas = const [],
    double? temperature,
    void Function(String token)? onToken,
  }) async {
    throw StateError('engine not loaded');
  }

  @override
  Future<void> close() async {}
}

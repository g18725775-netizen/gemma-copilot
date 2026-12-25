import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';

import 'package:kitt/kitt.dart';

/// LiteRT-LM engine behind the flutter_edge_ai plugin.
///
/// Upgraded from discontinued flutter_gemma 1.7.0 -> flutter_edge_ai 2.9.x
/// + flutter_edge_ai_litertlm 1.25.x. Supports both Gemma 4 E2B and E4B
/// `.litertlm` bundles dynamically from [LmModelSpec].
class FlutterGemmaEngine implements LmEngine {
  InferenceModel? _model;
  InferenceChat? _chat;
  LmModelSpec? _spec;
  String? _loadError;
  String _backend = 'cpu';
  bool _mtp = false;
  bool _loaded = false;

  /// Contents already pushed into the current chat; the plugin's chat is
  /// incremental, so only the delta of each `messages` list is appended.
  final List<String> _sentContents = <String>[];

  @override
  String get backend => _backend;

  @override
  bool get mtpEnabled => _mtp;

  @override
  bool get loaded => _loaded;

  @override
  String? get loadError => _loadError;

  @override
  Future<void> load(LmModelSpec spec) async {
    _loadError = null;
    _spec = spec;
    try {
      _backend = spec.backend;
      _mtp = spec.mtp;

      final baseName = spec.name.endsWith('.litertlm')
          ? spec.name.substring(0, spec.name.length - '.litertlm'.length)
          : spec.name;
      final gpuFile = '$baseName-gpu.litertlm';
      final cpuFile = '$baseName.litertlm';
      const dirs = [
        '/storage/emulated/0/Android/data/com.gemmakitt.butler/files',
        '/storage/emulated/0/Download',
      ];
      final names = _backend == 'gpu' ? [gpuFile, cpuFile] : [cpuFile];
      String? local;
      String localName = '';
      for (final name in names) {
        for (final d in dirs) {
          final c = '$d/$name';
          final exists = File(c).existsSync();
          debugPrint('KITT/engine: candidate $c exists=$exists');
          if (exists) {
            local = c;
            localName = name;
            break;
          }
        }
        if (local != null) break;
      }
      debugPrint(
        'KITT/engine: chosen bundle=${localName.isEmpty ? 'network($cpuFile)' : localName} backend=$_backend',
      );
      final type = _modelTypeFor(spec.name);
      final fileType = spec.source.contains('litert')
          ? ModelFileType.litertlm
          : ModelFileType.task;
      var installed = false;
      if (local != null) {
        if (localName.contains('gpu')) _backend = 'gpu';
        try {
          await FlutterEdgeAi.installModel(
            modelType: type,
            fileType: fileType,
          ).fromFile(local).install();
          installed = true;
        } catch (e) {
          debugPrint('KITT/engine: local install failed, falling back to network: $e');
        }
      }
      if (!installed) {
        _backend = 'cpu';
        await FlutterEdgeAi.installModel(
          modelType: type,
          fileType: fileType,
        )
            .fromNetwork(
              'https://huggingface.co/${spec.source}/resolve/main/$cpuFile',
            )
            .install();
      }

      _model = await FlutterEdgeAi.getActiveModel(
        // Headroom: 4096 tokens handles system prompt + native tool schemas +
        // 5 turns of driving conversation comfortably in 7.5–12 GB RAM.
        maxTokens: spec.maxTokens < 4096 ? 4096 : spec.maxTokens,
        preferredBackend: _backend == 'gpu'
            ? PreferredBackend.gpu
            : PreferredBackend.cpu,
      );
      _chat = null;
      _sentContents.clear();
      _loaded = true;
    } catch (e) {
      _loaded = false;
      _loadError = e.toString();
      rethrow;
    }
  }

  static ModelType _modelTypeFor(String name) =>
      name.toLowerCase().contains('gemma-4') || name.toLowerCase().contains('gemma4')
          ? ModelType.gemma4
          : ModelType.gemmaIt;

  @override
  Future<String> chat(
    List<LmMessage> messages, {
    List<String> toolSchemas = const [],
    double? temperature,
    void Function(String token)? onToken,
  }) async {
    final model = _model;
    if (model == null) throw StateError('engine not loaded');

    // New turn (or first call): the list does not extend what we already
    // sent -> recreate the chat with native Gemma 4 function-calling tools.
    final extendsPrev = messages.length >= _sentContents.length &&
        _startsWith(messages, _sentContents);
    if (_chat == null || !extendsPrev) {
      await _chat?.close();
      final spec = _spec ?? const LmModelSpec();
      final nativeTools = _parseNativeTools(toolSchemas);
      final hasSystem = messages.isNotEmpty && messages.first.role == 'system';
      String? sysInstruction = hasSystem ? messages.first.content : null;
      // When passing native function-calling Tool schemas, strip the
      // duplicated text "AVAILABLE TOOLS:" section from the prompt so we
      // don't double-count ~1,000 tokens and blow the context window.
      if (sysInstruction != null && nativeTools.isNotEmpty) {
        final marker = sysInstruction.indexOf('\n\nAVAILABLE TOOLS:');
        if (marker > 0) {
          sysInstruction = sysInstruction.substring(0, marker).trim();
        }
      }
      _chat = await model.openChat(
        temperature: temperature ?? spec.temperature,
        topK: 64,
        topP: 0.95,
        modelType: _modelTypeFor(spec.name),
        tools: nativeTools,
        supportsFunctionCalls: nativeTools.isNotEmpty ? true : null,
        toolChoice: ToolChoice.auto,
        systemInstruction: sysInstruction,
      );
      _sentContents.clear();
      // Mark the system message consumed if passed via systemInstruction.
      if (hasSystem) {
        _sentContents.add(messages.first.content);
      }
    }

    for (var i = _sentContents.length; i < messages.length; i++) {
      final m = messages[i];
      final text =
          m.role == 'tool' ? 'Tool result: ${m.content}' : m.content;
      await _chat!.addQueryChunk(Message.text(text: text, isUser: m.role != 'assistant'));
      _sentContents.add(m.content);
    }
    // Rough prefill size telemetry (chars/4 ≈ tokens)
    var approxTokens = 0;
    for (final m in messages) {
      approxTokens += (m.content.length / 4).ceil();
    }
    debugPrint('KITT/engine: prefill ≈$approxTokens tokens over ${messages.length} messages (nativeTools=${toolSchemas.length})');

    if (onToken == null) {
      final response = await _chat!.generateChatResponse();
      return _stringFrom(response);
    }

    // Stream tokens live so Copilot can begin speaking Sentence 1 while
    // Sentence 2 is still generating.
    final buf = StringBuffer();
    String? toolJson;
    await for (final r in _chat!.generateChatResponseAsync()) {
      if (r is TextResponse) {
        buf.write(r.token);
        onToken(r.token);
      } else if (r is FunctionCallResponse) {
        toolJson = jsonEncode({'name': r.name, 'args': r.args});
      } else if (r is ParallelFunctionCallResponse && r.calls.isNotEmpty) {
        toolJson = jsonEncode({
          'name': r.calls.first.name,
          'args': r.calls.first.args,
        });
      } else if (r is ThinkingResponse) {
        buf.write(r.content);
      }
    }
    if (toolJson != null) return toolJson;
    return buf.toString();
  }

  static List<Tool> _parseNativeTools(List<String> schemas) {
    final out = <Tool>[];
    for (final s in schemas) {
      try {
        final j = jsonDecode(s);
        if (j is Map<String, dynamic> && j['name'] is String) {
          out.add(Tool(
            name: j['name'] as String,
            description: (j['description'] ?? '').toString(),
            parameters: j['parameters'] is Map<String, dynamic>
                ? j['parameters'] as Map<String, dynamic>
                : const {},
          ));
        }
      } catch (_) {}
    }
    return out;
  }

  /// Bridges the sealed ModelResponse into plain text. Native function calls
  /// are serialized as JSON so ToolCallParser handles them uniformly with
  /// prompt-based calls.
  static String _stringFrom(ModelResponse r) {
    if (r is TextResponse) return r.token;
    if (r is FunctionCallResponse) {
      return jsonEncode({'name': r.name, 'args': r.args});
    }
    if (r is ParallelFunctionCallResponse) {
      return jsonEncode({
        'name': r.calls.first.name,
        'args': r.calls.first.args,
      });
    }
    if (r is ThinkingResponse) return r.content;
    return r.toString();
  }

  static bool _startsWith(List<LmMessage> messages, List<String> prefix) {
    for (var i = 0; i < prefix.length; i++) {
      if (i >= messages.length || messages[i].content != prefix[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  Future<void> close() async {
    _loaded = false;
    await _chat?.close();
    _chat = null;
    await _model?.close();
    _model = null;
  }
}

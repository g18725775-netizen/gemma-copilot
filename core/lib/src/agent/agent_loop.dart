import 'dart:convert';

import '../engine/lm_engine.dart';
import '../tools/tool_call_parser.dart';
import '../tools/tool_registry.dart';
import 'guardrails.dart';

/// One iteration of the loop, kept for the trace/log console.
class AgentStep {
  final int index;
  final String kind; // final | tool | malformed | unknown-tool | bad-args | declined
  final String rawModelOutput;
  final ParsedToolCall? toolCall;
  final ToolResult? toolResult;

  const AgentStep({
    required this.index,
    required this.kind,
    required this.rawModelOutput,
    this.toolCall,
    this.toolResult,
  });
}

class AgentTurnResult {
  /// What the butler should speak aloud.
  final String spoken;
  final List<AgentStep> steps;
  final bool usedTools;

  const AgentTurnResult({
    required this.spoken,
    required this.steps,
    required this.usedTools,
  });

  bool get ok => spoken.trim().isNotEmpty;
}

/// The butler's reasoning loop.
///
/// Contract with the model: a turn is either plain words (final answer, spoken
/// aloud) or exactly one JSON tool call. Gemma frequently violates that, so
/// the loop:
///   * parses tool calls from plain text (ToolCallParser),
///   * feeds validation/execution errors back for a retry (bounded by
///     [maxSteps]),
///   * routes dangerous tools through [ConfirmPolicy] + recipient allowlist,
///   * guarantees a speakable final string.
class AgentLoop {
  final LmEngine engine;
  final ToolRegistry tools;
  final String systemPrompt;
  final ConfirmPolicy? confirmPolicy;
  final Guardrails? guardrails;
  final int maxSteps;

  /// Optional observer for the UI log console.
  final void Function(String line)? onTrace;

  /// Optional live sentence callback so TTS can start speaking before the
  /// full reply finishes generating.
  final void Function(String sentence)? onSentence;

  AgentLoop({
    required this.engine,
    required this.tools,
    required this.systemPrompt,
    this.confirmPolicy,
    this.guardrails,
    this.maxSteps = 6,
    this.onTrace,
    this.onSentence,
  });

  String get _systemWithTools => '$systemPrompt\n\n'
      'AVAILABLE TOOLS:\n${tools.promptBlock()}\n\n'
      'TOOL CALL FORMAT: reply with exactly one JSON object '
      '{"name": "<tool>", "args": {..}} and nothing else, then wait for the '
      'tool result. Do NOT use [tool(...)] brackets. Do NOT say "Navigating '
      'now", "Opening now", or "Playing now" until the tool has already run.\n'
      'EXAMPLES:\n'
      'User: navigate to downtown\n'
      'Assistant: {"name": "navigate_to", "args": {"destination": "downtown"}}\n'
      'User: play music\n'
      'Assistant: {"name": "media_control", "args": {"action": "play"}}\n'
      'User: open spotify\n'
      'Assistant: {"name": "open_app", "args": {"package": "spotify"}}\n'
      'User: close spotify\n'
      'Assistant: {"name": "close_app", "args": {"package": "spotify"}}\n'
      'User: what time is it\n'
      'Assistant: {"name": "current_time", "args": {}}\n'
      'When you do not need a tool, answer in plain words only '
      '(no JSON, no brackets; the answer is spoken aloud). After a tool '
      'result, answer in plain words. Never invent tools.';

  Future<AgentTurnResult> run(
    String utterance, {
    List<LmMessage> history = const [],
  }) async {
    final messages = <LmMessage>[
      LmMessage('system', _systemWithTools),
      ...history,
      LmMessage('user', utterance),
    ];
    final steps = <AgentStep>[];

    void feedback(String modelRaw, String text) {
      messages.add(LmMessage('assistant', modelRaw));
      messages.add(LmMessage('user', text));
    }

    final toolSchemas = tools.jsonSchemas();
    for (var i = 0; i < maxSteps; i++) {
      final sentenceBuf = StringBuffer();
      var streamedAnySentence = false;
      var suppressedForTool = false;
      final sentenceCb = onSentence;

      final raw = await engine.chat(
        messages,
        toolSchemas: toolSchemas,
        onToken: sentenceCb == null
            ? null
            : (tok) {
                if (suppressedForTool) return;
                sentenceBuf.write(tok);
                final current = sentenceBuf.toString();
                final lead = current.trimLeft();
                if (lead.startsWith('{') ||
                    lead.startsWith('<tool_call') ||
                    lead.startsWith('```') ||
                    lead.startsWith('[')) {
                  suppressedForTool = true;
                  return;
                }
                final m = RegExp(r'^([\s\S]+?[.!?])(\s+|\n)').firstMatch(current);
                if (m != null) {
                  final s = m.group(1)!.trim();
                  if (s.length >= 6) {
                    streamedAnySentence = true;
                    sentenceCb(s);
                    sentenceBuf.clear();
                    sentenceBuf.write(current.substring(m.end));
                  }
                }
              },
      );
      final call = ToolCallParser.parse(raw);

      // ---- plain words: the turn is over -------------------------------
      if (call == null) {
        final broken = ToolCallParser.looksLikeBrokenToolCall(raw) &&
            i < maxSteps - 1;
        if (broken) {
          steps.add(AgentStep(index: i, kind: 'malformed', rawModelOutput: raw));
          _trace('step $i malformed tool call, retrying');
          feedback(
            raw,
            'That was not a valid tool call. Either answer in plain words, '
            'or reply with exactly {"name": "<tool>", "args": {..}}.',
          );
          continue;
        }
        if (sentenceCb != null && streamedAnySentence && !suppressedForTool) {
          final tail = sentenceBuf.toString().trim();
          if (tail.isNotEmpty) sentenceCb(tail);
        }
        steps.add(AgentStep(index: i, kind: 'final', rawModelOutput: raw));
        return AgentTurnResult(
          spoken: raw.trim(),
          steps: steps,
          usedTools: steps.any((s) => s.toolCall != null),
        );
      }

      // ---- unknown tool -------------------------------------------------
      final spec = tools.spec(call.name);
      if (spec == null) {
        steps.add(AgentStep(
            index: i, kind: 'unknown-tool', rawModelOutput: raw, toolCall: call));
        _trace('step $i unknown tool "${call.name}"');
        feedback(raw, 'There is no tool named "${call.name}". Available: '
            '${tools.specs.map((s) => s.name).join(", ")}.');
        continue;
      }

      // ---- invalid arguments --------------------------------------------
      final invalid = spec.validate(call.args);
      if (invalid != null) {
        steps.add(AgentStep(
            index: i, kind: 'bad-args', rawModelOutput: raw, toolCall: call));
        _trace('step $i bad args for "${call.name}": $invalid');
        feedback(raw, 'Your call to "${call.name}" was invalid: $invalid. '
            'Fix it and send the JSON object again, or answer in plain words.');
        continue;
      }

      // ---- dangerous: confirmation + allowlist ---------------------------
      if (spec.dangerous) {
        final recipient = (call.args['contact'] ??
                call.args['recipient'] ??
                call.args['to'] ??
                call.args['number'] ??
                '')
            .toString();
        if (guardrails != null &&
            recipient.isNotEmpty &&
            !guardrails!.recipientAllowed(recipient)) {
          if (confirmPolicy == null) {
            steps.add(AgentStep(
                index: i, kind: 'declined', rawModelOutput: raw, toolCall: call));
            feedback(raw,
                '"$recipient" is not on the allowed list and no confirmation is '
                'possible. Tell the user you need their approval in the app first.');
            continue;
          }
          final ok = await confirmPolicy!.confirm(call.name, call.args);
          if (!ok) {
            steps.add(AgentStep(
                index: i, kind: 'declined', rawModelOutput: raw, toolCall: call));
            feedback(raw,
                'The user declined. Say a short polite acknowledgement in plain words.');
            continue;
          }
        }
      }

      // ---- execute -------------------------------------------------------
      final result = await tools.execute(call.name, call.args);
      steps.add(AgentStep(
        index: i,
        kind: 'tool',
        rawModelOutput: raw,
        toolCall: call,
        toolResult: result,
      ));
      _trace('step $i ${call.name}(${call.args.keys.join(",")}) -> '
          '${result.ok ? 'ok' : 'error'}');
      feedback(
        raw,
        jsonEncode({'tool': call.name, 'ok': result.ok, 'result': result.output}),
      );
    }

    // Budget exhausted without a plain-words answer.
    _trace('max steps reached; using fallback reply');
    return AgentTurnResult(
      spoken: 'I could not finish that. Please try again.',
      steps: steps,
      usedTools: steps.any((s) => s.toolCall != null),
    );
  }

  void _trace(String line) {
    onTrace?.call(line);
  }
}

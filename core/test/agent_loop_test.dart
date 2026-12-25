import 'package:test/test.dart';
import 'package:kitt/kitt.dart';

ToolRegistry buildRegistry() {
  final reg = ToolRegistry();
  final log = <String>[];
  reg.register(
    const ToolSpec(
      name: 'echo',
      description: 'echoes text back',
      params: [ToolParam('text', 'string', description: 'text to echo')],
    ),
    (args) async {
      log.add('echo:${args['text']}');
      return {'echoed': args['text']};
    },
  );
  reg.register(
    const ToolSpec(
      name: 'sms_send',
      description: 'send an SMS',
      dangerous: true,
      params: [ToolParam('to', 'string'), ToolParam('body', 'string')],
    ),
    (args) async {
      log.add('sms:${args['to']}:${args['body']}');
      return 'sent';
    },
  );
  return reg;
}

void main() {
  group('AgentLoop', () {
    test('tool call then final answer', () async {
      final engine = ScriptedEngine([
        '{"name": "echo", "args": {"text": "hello"}}',
        'I echoed your text.',
      ]);
      final loop = AgentLoop(engine: engine, tools: buildRegistry(), systemPrompt: 'You are KITT.');
      final r = await loop.run('say hello to yourself');

      expect(r.usedTools, isTrue);
      expect(r.spoken, 'I echoed your text.');
      expect(engine.lastSystemPrompt, contains('AVAILABLE TOOLS'));
      expect(engine.lastSystemPrompt, contains('- echo'));
      expect(engine.lastSystemPrompt, contains('sms_send [dangerous'));
    });

    test('unknown tool gets feedback, loop recovers', () async {
      final engine = ScriptedEngine([
        '{"name": "fly_to_moon", "args": {}}',
        'Sorry, I cannot do that.',
      ]);
      final loop = AgentLoop(engine: engine, tools: buildRegistry(), systemPrompt: 'sys');
      final r = await loop.run('fly to the moon');

      expect(r.spoken, 'Sorry, I cannot do that.');
      final secondRequest = engine.requests[1];
      expect(secondRequest.any((m) => m.content.contains('no tool named')), isTrue);
    });

    test('invalid arguments get feedback, retry succeeds', () async {
      final engine = ScriptedEngine([
        '{"name": "echo", "args": {"wrong": 1}}',
        '{"name": "echo", "args": {"text": "fixed"}}',
        'done',
      ]);
      final loop = AgentLoop(engine: engine, tools: buildRegistry(), systemPrompt: 'sys');
      final r = await loop.run('echo fixed');

      expect(r.spoken, 'done');
      expect(r.steps.any((s) => s.kind == 'bad-args'), isTrue);
    });

    test('malformed tool call triggers one retry with feedback', () async {
      final engine = ScriptedEngine([
        '{"name": "echo", args: {text: broken',
        'Never mind, all good.',
      ]);
      final loop = AgentLoop(engine: engine, tools: buildRegistry(), systemPrompt: 'sys');
      final r = await loop.run('whatever');

      expect(r.spoken, 'Never mind, all good.');
      expect(r.steps.first.kind, 'malformed');
    });

    test('allowlisted dangerous tool executes without confirmation', () async {
      final engine = ScriptedEngine([
        '{"name": "sms_send", "args": {"to": "Mom", "body": "omw"}}',
        'Sent it.',
      ]);
      final confirmed = <String>[];
      final loop = AgentLoop(
        engine: engine,
        tools: buildRegistry(),
        systemPrompt: 'sys',
        guardrails: Guardrails(allowlist: {'Mom'}),
        confirmPolicy: ConfirmPolicy((name, args) async {
          confirmed.add(name);
          return true;
        }),
      );
      final r = await loop.run('text mom omw');

      expect(r.spoken, 'Sent it.');
      expect(confirmed, isEmpty); // allowlisted: no confirmation needed
    });

    test('non-allowlisted dangerous tool requires confirmation; decline is honored', () async {
      final engine = ScriptedEngine([
        '{"name": "sms_send", "args": {"to": "0812345678", "body": "spam"}}',
        'Okay, I did not send it.',
      ]);
      var asked = false;
      final loop = AgentLoop(
        engine: engine,
        tools: buildRegistry(),
        systemPrompt: 'sys',
        guardrails: Guardrails(allowlist: {'Mom'}),
        confirmPolicy: ConfirmPolicy((name, args) async {
          asked = true;
          return false;
        }),
      );
      final r = await loop.run('text that number');

      expect(asked, isTrue);
      expect(r.spoken, 'Okay, I did not send it.');
      expect(r.steps.first.kind, 'declined');
    });

    test('confirmation accepted sends the message', () async {
      final engine = ScriptedEngine([
        '{"name": "sms_send", "args": {"to": "0812345678", "body": "hi"}}',
        'Sent.',
      ]);
      final loop = AgentLoop(
        engine: engine,
        tools: buildRegistry(),
        systemPrompt: 'sys',
        guardrails: Guardrails(allowlist: {'Mom'}),
        confirmPolicy: ConfirmPolicy((name, args) async => true),
      );
      final r = await loop.run('text that number hi');

      expect(r.spoken, 'Sent.');
      expect(r.steps.first.kind, 'tool');
    });

    test('history is passed through', () async {
      final engine = ScriptedEngine(['Done.']);
      final loop = AgentLoop(engine: engine, tools: buildRegistry(), systemPrompt: 'sys');
      await loop.run('again', history: const [LmMessage('user', 'first'), LmMessage('assistant', 'no')]);

      final req = engine.requests.last;
      final contents = req.map((m) => m.content).toList();
      expect(contents, contains('first'));
    });

    test('max steps exhausted returns fallback speech', () async {
      final engine = ScriptedEngine([
        '{"name": "nope1"}',
        '{"name": "nope2"}',
        '{"name": "nope3"}',
      ]);
      final loop = AgentLoop(
        engine: engine,
        tools: buildRegistry(),
        systemPrompt: 'sys',
        maxSteps: 3,
      );
      final r = await loop.run('do it');

      expect(r.ok, isTrue);
      expect(r.spoken, contains('could not finish'));
    });
  });
}

import 'package:test/test.dart';
import 'package:kitt/kitt.dart';

void main() {
  group('ToolCallParser', () {
    test('parses bare JSON tool call', () {
      final c = ToolCallParser.parse(
          '{"name": "sms_send", "args": {"to": "Mom", "body": "hi"}}')!;
      expect(c.name, 'sms_send');
      expect(c.args['body'], 'hi');
    });

    test('parses <tool_call> tags with prose around them', () {
      final c = ToolCallParser.parse(
          'Sure, let me check.\n<tool_call>{"name": "battery", "args": {}}</tool_call>')!;
      expect(c.name, 'battery');
      expect(c.args, isEmpty);
    });

    test('parses fenced json block', () {
      final c = ToolCallParser.parse(
          '```\n{"tool": "open_app", "args": {"package": "com.viber.voip"}}\n```')!;
      expect(c.name, 'open_app');
    });

    test('parses flat action style', () {
      final c = ToolCallParser.parse('{"action": "sms_send", "to": "Mom", "body": "hi"}')!;
      expect(c.name, 'sms_send');
      expect(c.args['to'], 'Mom');
      expect(c.args.containsKey('action'), isFalse);
    });

    test('parses OpenAI-style nested function with string arguments', () {
      final c = ToolCallParser.parse(
        '{"function": {"name": "sms_send", "arguments": "{\\"to\\": \\"Dad\\", \\"body\\": \\"ok\\"}"}}',
      )!;
      expect(c.name, 'sms_send');
      expect(c.args['to'], 'Dad');
    });

    test('repairs trailing commas', () {
      final c = ToolCallParser.parse(
          '{"name": "sms_send", "args": {"to": "Mom", "body": "hi",}}')!;
      expect(c.name, 'sms_send');
    });

    test('extracts object from surrounding prose', () {
      final c = ToolCallParser.parse(
          'I will send that now. {"name": "sms_send", "args": {"to": "Mom", "body": "hi"}} Hope that works!')!;
      expect(c.name, 'sms_send');
    });

    test('returns null for plain prose', () {
      expect(ToolCallParser.parse('It will be done right away.'), isNull);
    });

    test('returns null for unmatched braces garbage', () {
      expect(ToolCallParser.parse('{"name": broken'), isNull);
    });

    test('prefers <tool_call> over later prose objects', () {
      final c = ToolCallParser.parse(
          '<tool_call>{"name": "a1", "args": {}}</tool_call> {"name": "a2"}')!;
      expect(c.name, 'a1');
    });

    test('arguments given as JSON-encoded string are decoded', () {
      final c = ToolCallParser.parse(
          '{"name": "t", "arguments": "{\\"x\\": 1}"}')!;
      expect(c.args['x'], 1);
    });

    group('looksLikeBrokenToolCall', () {
      test('flags broken json with name key', () {
        expect(
            ToolCallParser.looksLikeBrokenToolCall(
                '{"name": "sms_send", args: {to: Mom'),
            isTrue);
      });

      test('does not flag plain prose', () {
        expect(ToolCallParser.looksLikeBrokenToolCall('On my way.'), isFalse);
      });

      test('does not flag proper tagged calls', () {
        expect(
            ToolCallParser.looksLikeBrokenToolCall(
                '<tool_call>{"name": "t"}</tool_call>'),
            isFalse);
      });
    });
  });
}

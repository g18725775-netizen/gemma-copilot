import 'dart:convert';

import 'package:test/test.dart';
import 'package:kitt/kitt.dart';

const sampleTree = '''
{
  "class_name": "android.widget.FrameLayout",
  "children": [
    {"class_name": "LinearLayout", "children": [
      {"class_name": "android.widget.TextView", "text": "Chats", "bounds": "0,0,1080,120"},
      {"class_name": "android.widget.EditText", "text": "Search", "clickable": true,
       "editable": true, "bounds": {"left": 40, "top": 140, "width": 1000, "height": 90}},
      {"class_name": "android.view.View", "content_description": "Mom", "clickable": true,
       "contentDescription": "Mom", "bounds": "0,260,1080,420"}
    ]},
    {"class_name": "android.widget.ImageView", "contentDescription": "New chat",
     "clickable": true, "bounds": "920,140,1060,230"},
    {"class_name": "android.view.View", "text": "Type a message", "clickable": true,
     "bounds": "20,2100,900,2200"}
  ]
}
''';

void main() {
  group('a11y tree', () {
    test('parses and compresses to numbered lines', () {
      final tree = parseA11yTree(sampleTree)!;
      final compressed = compressA11y(tree);
      final lines = compressed.split('\n');

      expect(lines, hasLength(5));
      expect(lines[0], contains("'Chats'"));
      expect(lines[1], contains('Search'));
      expect(lines[1], contains('edit'));
      expect(lines[2], contains("desc:'Mom'"));
      expect(lines[3], contains('New chat'));
      // width/height bounds resolved to a center point
      expect(lines[1], contains('(540,185)'));
    });

    test('string bounds parse to centers', () {
      final tree = parseA11yTree(sampleTree)!;
      final chats = findByLabels(tree, ['Chats'], clickableOnly: false)!;
      expect(chats.bounds!.centerX, 540);
      expect(chats.bounds!.centerY, 60);
    });

    test('findByLabels prefers exact over partial match', () {
      final tree = parseA11yTree(sampleTree)!;
      final node = findByLabels(tree, ['message']);
      // "Type a message" is exact; "New chat" doesn't contain it. "message"
      // as a partial also matches nothing earlier. Exact wins:
      expect(node!.text, 'Type a message');
    });

    test('findByLabels respects clickableOnly', () {
      final tree = parseA11yTree(sampleTree)!;
      expect(findByLabels(tree, ['Chats'], clickableOnly: true), isNull);
      expect(findByLabels(tree, ['Chats'], clickableOnly: false), isNotNull);
    });

    test('findByLabels falls back to description match', () {
      final tree = parseA11yTree(sampleTree)!;
      expect(findByLabels(tree, ['new chat'])!.description, 'New chat');
    });

    test('null/empty payloads are handled', () {
      expect(parseA11yTree(''), isNull);
      expect(parseA11yTree('not json'), isNull);
      expect(parseA11yTree(jsonEncode({})), isNull);
    });

    test('tolerates list-rooted trees and camelCase keys', () {
      final raw = jsonEncode([
        {
          'className': 'View',
          'children': [
            {'text': 'Answer', 'is_clickable': true, 'bounds': '0,1800,1080,2000'},
          ],
        }
      ]);
      final tree = parseA11yTree(raw)!;
      final answer = findByLabels(tree, ['answer'])!;
      expect(answer.clickable, isTrue);
      expect(answer.bounds!.centerY, 1900);
    });
  });
}

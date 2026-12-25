import 'dart:convert';

/// Bounds of a screen node in pixels.
class A11yBounds {
  final int left, top, right, bottom;

  const A11yBounds(this.left, this.top, this.right, this.bottom);

  int get centerX => (left + right) ~/ 2;
  int get centerY => (top + bottom) ~/ 2;

  bool get isValid => right > left && bottom > top;

  static A11yBounds? tryParse(dynamic v) {
    if (v is Map) {
      final l = _int(v['left'] ?? v['x']);
      final t = _int(v['top'] ?? v['y']);
      if (l == null || t == null) return null;
      // Either right/bottom edges, or left/top + width/height.
      int? r = _int(v['right']);
      int? b = _int(v['bottom']);
      final w = _int(v['width']);
      final h = _int(v['height']);
      if (r == null && w != null) r = l + w;
      if (b == null && h != null) b = t + h;
      if (r == null || b == null) return null;
      final bounds = A11yBounds(l, t, r, b);
      return bounds.isValid ? bounds : null;
    }
    if (v is String) {
      final parts = v.split(RegExp(r'[,\s]+')).where((s) => s.isNotEmpty).toList();
      if (parts.length == 4) {
        final l = _int(parts[0]), t = _int(parts[1]), r = _int(parts[2]), b = _int(parts[3]);
        if (l != null && t != null && r != null && b != null) {
          final bounds = A11yBounds(l, t, r, b);
          return bounds.isValid ? bounds : null;
        }
      }
    }
    return null;
  }

  static int? _int(dynamic v) => v is int ? v : (v is String ? int.tryParse(v) : (v is num ? v.toInt() : null));
}

/// A node of the accessibility tree, tolerant of Portal's schema drift
/// (snake_case vs camelCase, bounds as "l,t,r,b" string or map, etc.).
class A11yNode {
  final String role;
  final String text;
  final String description;
  final String? viewId;
  final bool clickable;
  final bool editable;
  final bool scrollable;
  final A11yBounds? bounds;
  final List<A11yNode> children;

  const A11yNode({
    required this.role,
    this.text = '',
    this.description = '',
    this.viewId,
    this.clickable = false,
    this.editable = false,
    this.scrollable = false,
    this.bounds,
    this.children = const [],
  });

  bool get isLeafWithContent =>
      text.isNotEmpty || description.isNotEmpty || viewId != null;

  /// Case-insensitive "contains" match over text and content description.
  bool matchesLabel(String label) {
    final l = label.toLowerCase().trim();
    if (l.isEmpty) return false;
    return text.toLowerCase().contains(l) ||
        description.toLowerCase().contains(l);
  }

  /// Accepts a parsed JSON map or list (Portal root may be either).
  static A11yNode? fromJson(dynamic j) {
    if (j is List) {
      final kids = j.map(fromJson).whereType<A11yNode>().toList();
      if (kids.isEmpty) return null;
      return A11yNode(role: 'root', children: kids);
    }
    if (j is! Map) return null;
    final kids = _childrenOf(j).map(fromJson).whereType<A11yNode>().toList();
    final role = (j['class_name'] ??
            j['className'] ??
            j['role'] ??
            'View')
        .toString();
    final text = (j['text'] ?? '').toString();
    final desc = (j['content_description'] ??
            j['contentDescription'] ??
            j['desc'] ??
            '')
        .toString();
    final viewId = (j['view_id'] ?? j['viewId'] ?? j['viewIdResourceName'])?.toString();
    if (text.isEmpty && desc.isEmpty && kids.isEmpty && viewId == null) {
      return null; // prune invisible containers
    }
    return A11yNode(
      role: role,
      text: text,
      description: desc,
      viewId: (viewId == null || viewId.isEmpty || viewId == 'null') ? null : viewId,
      clickable: _flag(j, ['clickable', 'is_clickable']),
      editable: _flag(j, ['editable', 'is_editable', 'editable_text']),
      scrollable: _flag(j, ['scrollable', 'is_scrollable']),
      bounds: A11yBounds.tryParse(j['bounds'] ?? j['bounds_in_screen']),
      children: kids,
    );
  }

  static Iterable<dynamic> _childrenOf(Map j) {
    final c = j['children'];
    if (c is List) return c;
    return const [];
  }

  static bool _flag(Map j, List<String> keys) {
    for (final k in keys) {
      final v = j[k];
      if (v is bool) return v;
      if (v is String) return v == 'true';
    }
    return false;
  }
}

/// Parses a raw a11y tree payload (JSON string, map, or list) into a root
/// node. Returns null when nothing usable is present.
A11yNode? parseA11yTree(String raw) {
  if (raw.trim().isEmpty) return null;
  dynamic decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return null;
  }
  return A11yNode.fromJson(decoded);
}

/// Flattens the tree into numbered, token-lean lines the model can reason
/// over. Nodes without text/description are skipped unless they carry
/// children with content.
String compressA11y(A11yNode root, {bool clickableOnly = false}) {
  final out = StringBuffer();
  var index = 0;
  void walk(A11yNode n) {
    final actionable = n.clickable || n.editable || n.scrollable;
    // Portal fills `text` with the class name on unlabeled views; hide it.
    final text = n.text == n.role ? '' : n.text;
    if ((text.isNotEmpty || n.description.isNotEmpty || n.viewId != null) &&
        (!clickableOnly || actionable)) {
      final parts = <String>[
        '#$index',
        if (text.isNotEmpty) "'${_clip(text)}'",
        if (n.description.isNotEmpty && n.description != text)
          "desc:'${_clip(n.description)}'",
        if (n.viewId != null) 'id:${n.viewId}',
        if (n.clickable) 'tap',
        if (n.editable) 'edit',
        if (n.scrollable) 'scroll',
        if (n.bounds != null && n.bounds!.isValid)
          '(${n.bounds!.centerX},${n.bounds!.centerY})',
      ];
      out.writeln(parts.join(' '));
      index++;
    }
    for (final c in n.children) {
      walk(c);
    }
  }

  walk(root);
  return out.toString().trimRight();
}

String _clip(String s, [int max = 120]) {
  s = s.replaceAll('\n', ' ').trim();
  return s.length <= max ? s : '${s.substring(0, max)}…';
}

/// Depth-first search for the first node matching any of [labels]. Prefers
/// exact matches over substring matches.
///
/// Portal's tree format carries no clickable flags, so [clickableOnly]
/// defaults to false: taps are coordinate-based and a label's center usually
/// lands on its tappable parent anyway. Only set it to true for formats that
/// do expose the flag.
A11yNode? findByLabels(
  A11yNode root,
  Iterable<String> labels, {
  bool clickableOnly = false,
}) {
  final candidates = labels.map((l) => l.toLowerCase().trim()).toList();
  A11yNode? exact;
  A11yNode? partial;
  void walk(A11yNode n) {
    for (final label in candidates) {
      final t = n.text.toLowerCase();
      final d = n.description.toLowerCase();
      final isExact = t == label || d == label;
      final isPartial = t.contains(label) || d.contains(label);
      if (isExact) {
        exact ??= n;
        return;
      }
      if (isPartial) partial ??= n;
    }
    for (final c in n.children) {
      walk(c);
      if (exact != null) return;
    }
  }

  walk(root);
  A11yNode? pick(A11yNode? n) {
    if (n == null) return null;
    if (!clickableOnly || n.clickable || n.editable || n.scrollable) return n;
    return null;
  }

  return pick(exact) ?? pick(partial);
}

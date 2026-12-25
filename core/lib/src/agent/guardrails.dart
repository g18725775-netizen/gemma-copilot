/// Recipient allowlist for dangerous communication tools (SMS, calls, chat
/// macros). A recipient passes if it matches an entry after normalization:
/// phone numbers compare on digits, names on lowercase letters/digits.
/// The wildcard `*` disables the gate entirely (not recommended).
class Guardrails {
  final Set<String> allowlist;
  final bool enabled;

  Guardrails({required this.allowlist, this.enabled = true});

  bool recipientAllowed(String recipient) {
    if (!enabled || allowlist.contains('*')) return true;
    final norm = normalize(recipient);
    if (norm.isEmpty) return false;
    for (final a in allowlist) {
      final an = normalize(a);
      if (an.isEmpty) continue;
      if (an == norm) return true;
      // Suffix match so "+84 90 xxx" allowlist entries accept local formats,
      // and short nicknames don't need exact case/punctuation.
      if (an.length >= 7 && norm.endsWith(an)) return true;
      if (norm.length >= 7 && an.endsWith(norm)) return true;
    }
    return false;
  }

  static String normalize(String s) {
    final digits = s.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 5) return digits;
    return s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  }
}

/// Confirmation callback for dangerous actions. The voice loop implements
/// this with a spoken "Send it? Say yes or no" prompt; tests pass fakes.
typedef ConfirmCallback = Future<bool> Function(
  String toolName,
  Map<String, dynamic> args,
);

class ConfirmPolicy {
  final ConfirmCallback confirm;

  /// When false, dangerous tools are auto-confirmed (used only for tests).
  final bool enabled;

  const ConfirmPolicy(this.confirm, {this.enabled = true});
}

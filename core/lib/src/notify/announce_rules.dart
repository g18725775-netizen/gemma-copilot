/// Decides which notifications get spoken aloud, and exactly what is said.
/// Pure logic, fully unit-tested; the app feeds it events from the native
/// NotificationListenerService.

enum AnnounceMode { senderOnly, fullText }

class QuietHours {
  final int startHour; // inclusive, 0-23
  final int endHour; // exclusive, 0-23; may wrap past midnight

  const QuietHours(this.startHour, this.endHour);

  bool covers(DateTime t) {
    final h = t.hour;
    if (startHour == endHour) return false;
    if (startHour < endHour) return h >= startHour && h < endHour;
    return h >= startHour || h < endHour; // e.g. 22 -> 7
  }
}

class NotificationEvent {
  final String package; // e.g. com.viber.voip
  final String title; // usually sender or chat name
  final String text; // message body (may be empty for some apps)
  final DateTime timestamp;

  const NotificationEvent({
    required this.package,
    required this.title,
    required this.text,
    required this.timestamp,
  });

  /// Cooldown key: one chat/app pair.
  String get conversationKey => '$package|$title';

  bool get looksLikeMissedCall =>
      text.toLowerCase().contains('missed call') ||
      title.toLowerCase().contains('missed call');
}

class AnnounceConfig {
  final Set<String> allowedPackages;
  final AnnounceMode mode;
  final Duration perChatCooldown;
  final QuietHours? quietHours;
  final bool respectDnd;

  const AnnounceConfig({
    this.allowedPackages = const {
      'com.viber.voip',
      'com.facebook.orca',
      'com.google.android.messaging',
      'com.android.messaging',
      'com.samsung.android.messaging',
    },
    this.mode = AnnounceMode.fullText,
    this.perChatCooldown = const Duration(minutes: 2),
    this.quietHours,
    this.respectDnd = true,
  });
}

class AnnounceDecision {
  final bool announce;
  final String spoken;
  final String reason;

  const AnnounceDecision(this.announce, this.spoken, this.reason);

  const AnnounceDecision.silent(this.reason)
      : announce = false,
        spoken = '';
}

class AnnounceRules {
  final AnnounceConfig config;
  final DateTime Function() _clock;
  final Map<String, DateTime> _lastAnnounced = {};

  AnnounceRules(this.config, {DateTime Function()? clock})
      : _clock = clock ?? (() => DateTime.now());

  AnnounceDecision decide(
    NotificationEvent e, {
    bool dndActive = false,
    bool screenOn = false,
  }) {
    final now = _clock();

    if (!config.allowedPackages.contains(e.package)) {
      return AnnounceDecision.silent('package-not-allowed');
    }
    if (config.respectDnd && dndActive) {
      return AnnounceDecision.silent('dnd');
    }
    final quiet = config.quietHours;
    if (quiet != null && quiet.covers(now)) {
      return AnnounceDecision.silent('quiet-hours');
    }
    // On-screen interruptions: announce sender only, never read a full
    // private message over whatever the user is looking at.
    final mode =
        screenOn && config.mode == AnnounceMode.fullText
            ? AnnounceMode.senderOnly
            : config.mode;

    final last = _lastAnnounced[e.conversationKey];
    if (last != null && now.difference(last) < config.perChatCooldown) {
      return AnnounceDecision.silent('cooldown');
    }
    _lastAnnounced[e.conversationKey] = now;

    final sender = _senderOf(e);
    final body = mode == AnnounceMode.fullText && e.text.trim().isNotEmpty
        ? _spokenText(e.text.trim())
        : 'a new message';

    final spoken = e.looksLikeMissedCall
        ? 'Missed call from $sender.'
        : 'Message from $sender: $body';
    return AnnounceDecision(true, spoken, 'announced');
  }

  String _senderOf(NotificationEvent e) {
    final t = e.title.trim();
    if (t.isEmpty || t.toLowerCase() == _prettyApp(e.package).toLowerCase()) {
      return 'your contact';
    }
    return t;
  }

  /// Collapse emojis/URLs so TTS doesn't read junk, and cap the length.
  static String _spokenText(String s, [int max = 160]) {
    var out = s
        .replaceAll(RegExp(r'https?://\S+'), 'a link')
        .replaceAll(RegExp(r'[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE0F}]', unicode: true), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (out.length > max) out = '${out.substring(0, max)}…';
    return out;
  }

  static String _prettyApp(String package) {
    switch (package) {
      case 'com.viber.voip':
        return 'Viber';
      case 'com.facebook.orca':
        return 'Messenger';
      default:
        return package.split('.').last;
    }
  }

  /// Recent history for "what did I miss?" - kept by the caller.
  static String historyLine(NotificationEvent e) =>
      '${e.timestamp.toIso8601String()} ${e.package} | ${e.title} | ${e.text}';
}

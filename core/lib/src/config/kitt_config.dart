import 'dart:convert';
import 'dart:io';

import '../engine/lm_engine.dart';
import '../notify/announce_rules.dart';

/// Serialized butler settings. The Flutter app persists this via
/// path_provider; core only needs a file path.
class KittConfig {
  String portalToken;
  String portalHost;
  int portalPort;

  /// Allowlist for dangerous actions (contacts/numbers).
  List<String> allowlist;

  AnnounceMode announceMode;
  List<String> announcedPackages;
  int announceCooldownSeconds;
  bool respectDnd;
  List<int> quietHours; // [start, end] or empty for none

  LmModelSpec model;
  String wakeWord;
  bool useWiredHeadsetMic;

  /// When true, Copilot automatically re-opens the mic for a follow-up turn
  /// after speaking, enabling natural back-and-forth driving conversation.
  bool continuousConversation;

  /// Seconds to wait for the driver's follow-up reply before returning to
  /// wake-word standby.
  int followUpWindowSeconds;

  /// Default to speakerphone when placing or answering calls.
  bool autoSpeakerphone;

  KittConfig({
    this.portalToken = '',
    this.portalHost = '127.0.0.1',
    this.portalPort = 8080,
    List<String>? allowlist,
    this.announceMode = AnnounceMode.fullText,
    List<String>? announcedPackages,
    this.announceCooldownSeconds = 120,
    this.respectDnd = true,
    List<int>? quietHours,
    LmModelSpec? model,
    this.wakeWord = 'copilot',
    this.useWiredHeadsetMic = true,
    this.continuousConversation = true,
    this.followUpWindowSeconds = 8,
    this.autoSpeakerphone = true,
  })  : allowlist = allowlist ?? [],
        announcedPackages = announcedPackages ??
            [
              'com.viber.voip',
              'com.facebook.orca',
              'com.google.android.messaging',
              'com.android.messaging',
              'com.samsung.android.messaging',
            ],
        quietHours = quietHours ?? [],
        model = model ?? LmModelSpec();

  QuietHours? get quietHoursObj {
    if (quietHours.length != 2) return null;
    return QuietHours(quietHours[0], quietHours[1]);
  }

  Uri get portalBase => Uri.parse('http://$portalHost:$portalPort');

  Map<String, dynamic> toJson() => {
        'portalToken': portalToken,
        'portalHost': portalHost,
        'portalPort': portalPort,
        'allowlist': allowlist,
        'announceMode': announceMode.name,
        'announcedPackages': announcedPackages,
        'announceCooldownSeconds': announceCooldownSeconds,
        'respectDnd': respectDnd,
        'quietHours': quietHours,
        'model': model.toJson(),
        'wakeWord': wakeWord,
        'useWiredHeadsetMic': useWiredHeadsetMic,
        'continuousConversation': continuousConversation,
        'followUpWindowSeconds': followUpWindowSeconds,
        'autoSpeakerphone': autoSpeakerphone,
      };

  static KittConfig fromJson(Map<String, dynamic> j) => KittConfig(
        portalToken: j['portalToken'] as String? ?? '',
        portalHost: j['portalHost'] as String? ?? '127.0.0.1',
        portalPort: j['portalPort'] as int? ?? 8080,
        allowlist: (j['allowlist'] as List?)?.cast<String>() ?? [],
        announceMode: AnnounceMode.values.firstWhere(
          (m) => m.name == (j['announceMode'] as String?),
          orElse: () => AnnounceMode.fullText,
        ),
        announcedPackages: (j['announcedPackages'] as List?)?.cast<String>() ??
            const [
              'com.viber.voip',
              'com.facebook.orca',
              'com.google.android.messaging',
              'com.android.messaging',
              'com.samsung.android.messaging',
            ],
        announceCooldownSeconds: j['announceCooldownSeconds'] as int? ?? 120,
        respectDnd: j['respectDnd'] as bool? ?? true,
        quietHours: (j['quietHours'] as List?)?.cast<int>() ?? [],
        model: j['model'] is Map<String, dynamic>
            ? LmModelSpec.fromJson(j['model'] as Map<String, dynamic>)
            : LmModelSpec(),
        wakeWord: j['wakeWord'] as String? ?? 'copilot',
        useWiredHeadsetMic: j['useWiredHeadsetMic'] as bool? ?? true,
        continuousConversation: j['continuousConversation'] as bool? ?? true,
        followUpWindowSeconds: j['followUpWindowSeconds'] as int? ?? 8,
        autoSpeakerphone: j['autoSpeakerphone'] as bool? ?? true,
      );

  String encode() => jsonEncode(toJson());

  static KittConfig decode(String s) => KittConfig.fromJson(jsonDecode(s) as Map<String, dynamic>);

  Future<void> save(String path) => File(path).writeAsString(encode());

  static Future<KittConfig> load(String path) async {
    final f = File(path);
    if (!await f.exists()) return KittConfig();
    return decode(await f.readAsString());
  }
}

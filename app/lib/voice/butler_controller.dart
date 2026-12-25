import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:kitt/kitt.dart';

import '../tools_kitt.dart';

const MethodChannel _tts = MethodChannel('kitt/tts');
const MethodChannel _device = MethodChannel('kitt/device');
const EventChannel _voiceEvents = EventChannel('kitt/voice');
const EventChannel _notifEvents = EventChannel('kitt/notifications');

/// Owns the whole pipeline: config -> engine -> agent loop -> TTS, plus the
/// native bridges for wake word (EventChannel 'kitt/voice') and notification
/// readout (EventChannel 'kitt/notifications').
class ButlerController extends ChangeNotifier {
  ButlerController({
    required this.config,
    required this.configPath,
    required this.engine,
  });

  final KittConfig config;
  final String configPath;
  final LmEngine engine;

  PortalClient? portal;
  AgentLoop? loop;
  AnnounceRules? announce;
  MacroExecutor? macroExec;
  ToolRegistry? tools;

  final List<String> logs = <String>[];
  String status = 'starting';
  String voicePhase = 'standby'; // standby | listening | followup | thinking | speaking
  String lastUserText = '';
  String lastAssistantText = '';
  String? systemPrompt;
  bool _streamedThisTurn = false;

  /// Rolling conversation memory fed back into the loop.
  final List<LmMessage> history = <LmMessage>[];

  /// Notification history for "what did I miss?".
  final List<String> notificationLog = <String>[];

  Completer<bool>? _confirmCompleter;
  bool _voiceRunning = false;
  bool _isThinking = false;
  bool _awaitFollowUp = false;
  bool _isConfirmPrompt = false;

  bool get voiceRunning => _voiceRunning;
  bool get engineLoaded => engine.loaded;

  Future<void> init() async {
    log('Copilot starting; portal ${config.portalBase}');

    systemPrompt = await rootBundle.loadString('assets/prompts/system.md');

    portal = PortalClient(
      token: config.portalToken,
      baseUrl: config.portalBase,
    );
    tools = buildToolRegistry(this);
    macroExec = MacroExecutor(
      portal: portal!,
      // App launch is WS-only in Portal 0.7.x - use the native intent path.
      appLauncher: (package) async {
        final r = await _device.invokeMethod('launchApp', {'package': package});
        return r is Map && r['ok'] != false;
      },
    );
    loop = AgentLoop(
      engine: engine,
      tools: tools!,
      systemPrompt: systemPrompt ?? 'You are Copilot, an on-device driving companion.',
      guardrails: Guardrails(allowlist: config.allowlist.toSet()),
      confirmPolicy: ConfirmPolicy(confirmDangerous),
      onTrace: log,
      onSentence: _onStreamedSentence,
    );
    announce = AnnounceRules(
      AnnounceConfig(
        allowedPackages: config.announcedPackages.toSet(),
        mode: config.announceMode,
        perChatCooldown: Duration(seconds: config.announceCooldownSeconds),
        quietHours: config.quietHoursObj,
        respectDnd: config.respectDnd,
      ),
    );

    _voiceEvents.receiveBroadcastStream().listen(_onVoiceEvent,
        onError: (dynamic e) => log('voice stream error: $e'));
    _notifEvents.receiveBroadcastStream().listen(_onNotificationEvent,
        onError: (dynamic e) => log('notification stream error: $e'));

    // The native voice service may already be running from before this
    // engine existed (activity recreation restarts the engine inside the
    // same process) — reflect the real state instead of assuming stopped.
    try {
      _voiceRunning = await _device.invokeMethod('isVoiceRunning') == true;
      if (_voiceRunning) log('voice service already running');
    } catch (_) {}

    final portalOk = await pingPortal();
    log('portal ping: $portalOk');

    status = engine.loaded
        ? 'ready (engine ${engine.backend}, mtp=${engine.mtpEnabled})'
        : 'model not loaded yet (${engine.loadError ?? 'idle'})';
    notifyListeners();

    // The model is installed once and stays installed; auto-load so every
    // fresh process (reboot, OOM restart) comes up fully armed with no touch.
    unawaited(loadModel());
  }

  // ---------------------------------------------------------------------------
  // Model
  // ---------------------------------------------------------------------------

  Future<void> loadModel() async {
    status = 'loading model...';
    notifyListeners();
    try {
      await engine.load(config.model);
      status = 'ready (engine ${engine.backend}, mtp=${engine.mtpEnabled})';
    } catch (e) {
      status = 'model load failed: $e';
    }
    log(status);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Voice pipeline
  // ---------------------------------------------------------------------------

  Future<void> startVoice() async {
    try {
      await _device.invokeMethod('startVoice', {
        'wakeWord': config.wakeWord,
        'preferWired': config.useWiredHeadsetMic,
      });
      _voiceRunning = true;
      log('voice service started (wake word: "${config.wakeWord}")');
    } catch (e) {
      log('startVoice failed: $e');
    }
    notifyListeners();
  }

  Future<void> stopVoice() async {
    try {
      await _device.invokeMethod('stopVoice');
      _voiceRunning = false;
      log('voice service stopped');
    } catch (e) {
      log('stopVoice failed: $e');
    }
    notifyListeners();
  }

  Future<void> captureCommand({int? initialTimeoutMs, bool followUp = false}) async {
    try {
      await _device.invokeMethod('captureCommand', {
        if (initialTimeoutMs != null) 'initialTimeoutMs': initialTimeoutMs,
        'followUp': followUp,
      });
    } catch (e) {
      log('captureCommand failed: $e');
    }
  }

  void _onStreamedSentence(String sentence) {
    final s = sentence.trim();
    if (s.isEmpty) return;
    _streamedThisTurn = true;
    lastAssistantText = lastAssistantText.isEmpty ? s : '$lastAssistantText $s';
    voicePhase = 'speaking';
    unawaited(speak(s));
    notifyListeners();
  }

  void _onVoiceEvent(dynamic raw) {
    final m = Map<String, dynamic>.from(raw as Map);
    switch (m['event']) {
      case 'listening':
        voicePhase = 'standby';
        log('voice: recognizer armed (wake word "${config.wakeWord}")');
        break;
      case 'cmdopen':
        final followUp = m['followUp'] == true;
        voicePhase = followUp ? 'followup' : 'listening';
        log(followUp ? 'follow-up window open — keep talking' : 'command window open — speak now');
        break;
      case 'cmdpartial':
        final p = ((m['text'] as String?) ?? '').trim();
        if (p.isNotEmpty) {
          lastUserText = p;
          log('hearing: "$p"');
        }
        break;
      case 'cmdclose':
        final t = ((m['text'] as String?) ?? '').trim();
        final followUp = m['followUp'] == true;
        if (t.isEmpty && !followUp) voicePhase = 'standby';
        log(t.isEmpty
            ? (followUp ? 'follow-up closed: back to standby' : 'command window closed: nothing heard')
            : 'command captured: "$t"');
        break;
      case 'ttsDone':
        if (_isConfirmPrompt && _voiceRunning) {
          _isConfirmPrompt = false;
          voicePhase = 'followup';
          unawaited(captureCommand(initialTimeoutMs: 10000, followUp: true));
        } else if (_awaitFollowUp && config.continuousConversation && _voiceRunning) {
          _awaitFollowUp = false;
          voicePhase = 'followup';
          unawaited(captureCommand(
            initialTimeoutMs: config.followUpWindowSeconds * 1000,
            followUp: true,
          ));
        } else {
          voicePhase = 'standby';
          unawaited(_device.invokeMethod('resumeMediaAfterCopilot'));
          unawaited(_updateCoverStatus('Copilot · Standby', 'Say "${config.wakeWord}" anytime'));
        }
        break;
      case 'micinfo':
        log('mic: ${m['device']}');
        break;
      case 'wakeprobe':
        final conf = (m['conf'] as num?) ?? 0.0;
        log('heard "${m['text']}" (conf ${conf.toStringAsFixed(2)})');
        break;
      case 'wake':
        log('wake word heard');
        break;
      case 'transcript':
        final text = (m['text'] as String?) ?? '';
        if (text.isNotEmpty) handleUtterance(text);
        break;
      case 'ptt':
        log('push-to-talk pressed');
        captureCommand();
        break;
      case 'error':
        log('voice error: ${m['message']}');
        break;
    }
  }

  // ---------------------------------------------------------------------------
  // Agent turns
  // ---------------------------------------------------------------------------

  bool _isConversationExit(String text) {
    final t = text.trim().toLowerCase().replaceAll(RegExp(r'[.,!?]+$'), '');
    return const {
      'stop',
      'never mind',
      'nevermind',
      'goodbye',
      'bye',
      'good bye',
      "that's all",
      'thats all',
      'thanks copilot',
      'thank you copilot',
      'no thanks',
      'quiet',
      'standby',
    }.contains(t);
  }

  /// Deterministic fast-path for unambiguous driving commands.
  /// Runs the real Android tool in <200 ms with 0% hallucination instead of
  /// waiting 5–10 s for CPU inference. Returns the spoken reply, or null to
  /// hand the utterance to Gemma 4.
  Future<String?> _tryFastDrivingCommand(String raw) async {
    final clean = raw.trim().replaceAll(RegExp(r'[.,!?]+$'), '');
    final t = clean.toLowerCase();
    final registry = tools;
    if (registry == null) return null;

    // 1. Direct navigation: "navigate to ...", "take me to ...", "directions to ..."
    for (final prefix in const [
      'navigate to ',
      'directions to ',
      'take me to ',
      'drive to ',
      'route to ',
      'go to ',
    ]) {
      if (t.startsWith(prefix) && clean.length > prefix.length) {
        final dest = clean.substring(prefix.length).trim();
        final res = await registry.execute('navigate_to', {'destination': dest});
        if (res.ok) return 'Starting navigation to $dest.';
        return 'Sorry, I could not start navigation to $dest.';
      }
    }

    // 2. Open app: "open spotify", "launch maps", etc.
    for (final prefix in const ['open ', 'launch ']) {
      if (t.startsWith(prefix) && clean.length > prefix.length) {
        final app = clean.substring(prefix.length).trim();
        final res = await registry.execute('open_app', {'package': app});
        final ok = res.ok && !res.output.contains('"ok":false');
        if (ok) return 'Opening $app.';
        return 'I could not find an app called $app.';
      }
    }

    // 2b. Close app: "close spotify", "exit maps", "quit chrome", etc.
    for (final prefix in const ['close ', 'exit ', 'quit ', 'shut down ']) {
      if (t.startsWith(prefix) && clean.length > prefix.length) {
        final app = clean.substring(prefix.length).trim();
        if (app == 'copilot' || app == 'app' && t == 'close app') continue;
        final res = await registry.execute('close_app', {'package': app});
        final ok = res.ok && !res.output.contains('"ok":false');
        if (ok) return 'Closing $app.';
        return 'I could not find an app called $app.';
      }
    }

    // 3. Media & volume controls
    const mediaPhrases = <String, MapEntry<String, String>>{
      'play music': MapEntry('play', 'Playing music.'),
      'play some music': MapEntry('play', 'Playing music.'),
      'resume music': MapEntry('play', 'Resuming music.'),
      'resume': MapEntry('play', 'Resuming.'),
      'play': MapEntry('play', 'Playing.'),
      'pause music': MapEntry('pause', 'Paused.'),
      'stop music': MapEntry('pause', 'Stopped music.'),
      'pause': MapEntry('pause', 'Paused.'),
      'next song': MapEntry('next', 'Skipping to the next song.'),
      'next track': MapEntry('next', 'Next track.'),
      'skip song': MapEntry('next', 'Skipping.'),
      'skip track': MapEntry('next', 'Skipping.'),
      'skip': MapEntry('next', 'Skipping.'),
      'previous song': MapEntry('previous', 'Going back to the previous song.'),
      'previous track': MapEntry('previous', 'Previous track.'),
      'volume up': MapEntry('volume_up', 'Turning the volume up.'),
      'louder': MapEntry('volume_up', 'Turning it up.'),
      'turn it up': MapEntry('volume_up', 'Turning it up.'),
      'volume down': MapEntry('volume_down', 'Turning the volume down.'),
      'quieter': MapEntry('volume_down', 'Turning it down.'),
      'turn it down': MapEntry('volume_down', 'Turning it down.'),
      'mute': MapEntry('mute', 'Muted.'),
      'unmute': MapEntry('unmute', 'Unmuted.'),
    };
    final media = mediaPhrases[t];
    if (media != null) {
      if (media.key == 'pause' || media.key == 'mute') {
        // User explicitly wants music paused/muted -> do not auto-resume after speaking.
        await _device.invokeMethod('cancelMediaAutoResume');
        final res = await registry.execute('media_control', {'action': media.key});
        return res.ok ? media.value : 'Could not control media right now.';
      }
      if (media.key == 'play') {
        // Start music AFTER Copilot finishes speaking its confirmation so they never mix.
        await _device.invokeMethod('markMediaToResume');
        _awaitFollowUp = false;
        return media.value;
      }
      final res = await registry.execute('media_control', {'action': media.key});
      return res.ok ? media.value : 'Could not control media right now.';
    }

    // 4. Exact time & date
    if (t == 'what time is it' ||
        t == "what's the time" ||
        t == 'whats the time' ||
        t == 'time' ||
        t == 'what day is it' ||
        t == "what's the date") {
      final res = await registry.execute('current_time', {});
      if (res.ok) {
        final matchTime = RegExp(r'"time"\s*:\s*"([^"]+)"').firstMatch(res.output);
        final matchDate = RegExp(r'"date"\s*:\s*"([^"]+)"').firstMatch(res.output);
        final time = matchTime?.group(1);
        final date = matchDate?.group(1);
        if (time != null && date != null) {
          return "It's $time on $date.";
        }
      }
    }

    // 5. Battery status
    if (t == 'battery' ||
        t == 'battery level' ||
        t == 'battery status' ||
        t == 'how much battery' ||
        t == "what's my battery") {
      final res = await registry.execute('battery', {});
      if (res.ok) {
        final level = RegExp(r'"level"\s*:\s*(\d+)').firstMatch(res.output)?.group(1);
        final charging = res.output.contains('"charging":true');
        if (level != null) {
          return charging
              ? 'Battery is at $level percent and charging.'
              : 'Battery is at $level percent.';
        }
      }
    }

    return null;
  }

  Future<void> _updateCoverStatus(String title, String text) async {
    if (!_voiceRunning) return;
    try {
      await _device.invokeMethod('updateStatus', {
        'title': title,
        'text': text,
      });
    } catch (_) {}
  }

  Future<void> handleUtterance(String text) async {
    if (text.trim().isEmpty || loop == null) return;

    // A pending dangerous-action confirmation consumes the utterance.
    final answer = confirmationAnswer(text);
    if (answer != null) return;

    // Prevent overlapping turns from closing the active LLM chat session.
    if (_isThinking) {
      log('ignoring utterance while thinking: "$text"');
      return;
    }

    // Let the driver end a hands-free conversation naturally.
    if (_isConversationExit(text)) {
      _awaitFollowUp = false;
      log('you: $text (ending conversation)');
      await speak('Alright, I am right here if you need me.');
      status = 'listening';
      notifyListeners();
      return;
    }

    _isThinking = true;
    _streamedThisTurn = false;
    lastUserText = text;
    lastAssistantText = '';
    voicePhase = 'thinking';
    log('you: $text');
    status = 'thinking';
    unawaited(_updateCoverStatus('Copilot · Thinking…', text));
    notifyListeners();
    try {
      // Mute mic during thinking so wake word / road noise cannot interrupt
      // the active inference session.
      await _device.invokeMethod('setMicMuted', {'muted': true});

      final fastReply = await _tryFastDrivingCommand(text);
      if (fastReply != null) {
        log('fast-path executed for "$text"');
        lastAssistantText = fastReply;
        history.add(LmMessage('user', text));
        history.add(LmMessage('assistant', fastReply));
        while (history.length > 10 || _historyChars() > 3600) {
          if (history.length <= 2) break;
          history.removeAt(0);
          history.removeAt(0);
        }
        final t = text.trim().toLowerCase().replaceAll(RegExp(r'[.,!?]+$'), '');
        final startsMusic = const {
          'play',
          'play music',
          'play some music',
          'resume',
          'resume music',
        }.contains(t);
        _awaitFollowUp = !startsMusic && config.continuousConversation;
        await speak(fastReply);
        return;
      }

      final result = await loop!.run(text, history: List.of(history));
      lastAssistantText = result.spoken;
      history.add(LmMessage('user', text));
      history.add(LmMessage('assistant', result.spoken));
      // Keep up to 5 turns (10 messages) within a safe ~3600-char (~900 token)
      // budget so driving conversations feel natural without blowing prefill.
      while (history.length > 10 || _historyChars() > 3600) {
        if (history.length <= 2) break;
        history.removeAt(0);
        history.removeAt(0);
      }
      _awaitFollowUp = config.continuousConversation;
      if (!_streamedThisTurn) {
        await speak(result.spoken);
      }
    } catch (e) {
      log('turn error: $e');
      _awaitFollowUp = false;
      await speak('Something went wrong. Try again.');
    } finally {
      _isThinking = false;
      _streamedThisTurn = false;
      status = 'listening';
      notifyListeners();
    }
  }

  int _historyChars() =>
      history.fold<int>(0, (sum, m) => sum + m.content.length);

  Future<void> speak(String text) async {
    log('copilot: $text');
    voicePhase = 'speaking';
    lastAssistantText = text;
    final preview = text.length > 80 ? '${text.substring(0, 77)}…' : text;
    unawaited(_updateCoverStatus('Copilot · Speaking', preview));
    try {
      // Ensure music is paused and exclusive focus is held before TTS starts.
      await _device.invokeMethod('pauseMediaForCopilot');
      // Mute recognition while Copilot talks — the mic hears the speaker and
      // a self-talk loop otherwise re-triggers the agent on its own answers.
      await _device.invokeMethod('setMicMuted', {'muted': true});
      await _tts.invokeMethod('speak', {'text': text});
      // Safety fallback unmute in case the TTS engine never fires ttsDone.
      unawaited(Future.delayed(const Duration(seconds: 25), () async {
        try {
          await _device.invokeMethod('setMicMuted', {'muted': false});
        } catch (_) {}
      }));
    } catch (e) {
      log('tts failed: $e');
      _awaitFollowUp = false;
      _isConfirmPrompt = false;
      try {
        await _device.invokeMethod('setMicMuted', {'muted': false});
      } catch (_) {}
    }
  }

  /// Confirmation flow for dangerous tools: speak the prompt, open a 10 s
  /// follow-up window automatically, and resolve with yes/no.
  Future<bool> confirmDangerous(String tool, Map<String, dynamic> args) async {
    final target = (args['contact'] ?? args['to'] ?? args['recipient'] ?? '')
        .toString();
    final body =
        (args['message'] ?? args['body'] ?? '').toString();
    _awaitFollowUp = false;
    _isConfirmPrompt = true;
    await speak(body.isEmpty
        ? 'Contact $target. Say yes or no.'
        : 'Send "$body" to $target? Say yes or no.');

    _confirmCompleter = Completer<bool>();
    try {
      return await _confirmCompleter!.future
          .timeout(const Duration(seconds: 12), onTimeout: () => false);
    } finally {
      _isConfirmPrompt = false;
      _confirmCompleter = null;
    }
  }

  /// Returns true/false when the utterance answers a pending confirmation;
  /// null when nothing is pending or the utterance is not yes/no.
  bool? confirmationAnswer(String text) {
    final c = _confirmCompleter;
    if (c == null || c.isCompleted) return null;
    final t = text.trim().toLowerCase().replaceAll(RegExp(r'[.,!?]+$'), '');
    const yesWords = {
      'yes',
      'yes please',
      'yeah',
      'yep',
      'sure',
      'ok',
      'okay',
      'confirm',
      'send it',
      'go ahead',
      'do it',
    };
    const noWords = {
      'no',
      'no thanks',
      'nope',
      'nah',
      'cancel',
      'stop',
      "don't",
      'dont',
      'never mind',
      'nevermind',
    };
    if (yesWords.contains(t) || t.startsWith('yes ')) {
      c.complete(true);
      return true;
    }
    if (noWords.contains(t) || t.startsWith('no ')) {
      c.complete(false);
      return false;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Notifications
  // ---------------------------------------------------------------------------

  void _onNotificationEvent(dynamic raw) {
    final m = Map<String, dynamic>.from(raw as Map);
    final event = NotificationEvent(
      package: (m['package'] ?? '').toString(),
      title: (m['title'] ?? '').toString(),
      text: (m['text'] ?? '').toString(),
      timestamp: DateTime.now(),
    );
    notificationLog.add(AnnounceRules.historyLine(event));
    if (notificationLog.length > 200) notificationLog.removeAt(0);

    final d = announce!.decide(event);
    log('notif [${event.package}] ${event.title} -> ${d.reason}');
    if (d.announce) speak(d.spoken);
  }

  // ---------------------------------------------------------------------------
  // Misc
  // ---------------------------------------------------------------------------

  Future<void> saveAllowlist(String commaSeparated) async {
    config.allowlist = commaSeparated
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    await config.save(configPath);
    loop = AgentLoop(
      engine: engine,
      tools: tools!,
      systemPrompt: systemPrompt ?? 'You are Copilot, an on-device driving companion.',
      guardrails: Guardrails(allowlist: config.allowlist.toSet()),
      confirmPolicy: ConfirmPolicy(confirmDangerous),
      onTrace: log,
      onSentence: _onStreamedSentence,
    );
    log('allowlist saved: ${config.allowlist.join(", ")}');
    notifyListeners();
  }

  Future<void> setContinuousConversation(bool enabled) async {
    config.continuousConversation = enabled;
    await config.save(configPath);
    log('continuous conversation: ${enabled ? "on" : "off"}');
    notifyListeners();
  }

  Future<void> setAutoSpeakerphone(bool enabled) async {
    config.autoSpeakerphone = enabled;
    await config.save(configPath);
    log('auto speakerphone: ${enabled ? "on" : "off"}');
    notifyListeners();
  }

  Future<void> selectModelVariant(String variant) async {
    config.model = variant == 'e4b'
        ? LmModelSpec.e4b(backend: config.model.backend, mtp: config.model.mtp)
        : LmModelSpec.e2b(backend: config.model.backend, mtp: config.model.mtp);
    await config.save(configPath);
    log('selected model: ${config.model.name}');
    notifyListeners();
  }

  Future<bool> pingPortal() => portal?.ping() ?? Future.value(false);

  Future<void> requestPermissions() async {
    try {
      await _device.invokeMethod('requestPermissions');
      log('requested runtime permissions');
    } catch (e) {
      log('requestPermissions failed: $e');
    }
  }

  Future<void> openNotificationSettings() async {
    try {
      await _device.invokeMethod('openNotificationListenerSettings');
    } catch (e) {
      log('openNotificationListenerSettings failed: $e');
    }
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    try {
      await _device.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (e) {
      log('requestIgnoreBatteryOptimizations failed: $e');
    }
  }

  Future<Map<String, String>> loadFavoriteApps() async {
    try {
      final raw = await _device.invokeMethod<Map<Object?, Object?>>('getFavoriteApps');
      if (raw == null) return {};
      return raw.map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (e) {
      log('loadFavoriteApps failed: $e');
      return {};
    }
  }

  Future<void> saveFavoriteApps(Map<String, String> favorites) async {
    try {
      await _device.invokeMethod('saveFavoriteApps', {'favorites': favorites});
      log('favorite apps saved (${favorites.length} entries)');
    } catch (e) {
      log('saveFavoriteApps failed: $e');
    }
  }

  void log(String line) {
    debugPrint('KITT: $line');
    final ts = DateTime.now().toIso8601String().substring(11, 19);
    logs.add('$ts $line');
    if (logs.length > 400) logs.removeAt(0);
    // Notifications during build are avoided: schedule.
    scheduleMicrotask(notifyListeners);
  }
}

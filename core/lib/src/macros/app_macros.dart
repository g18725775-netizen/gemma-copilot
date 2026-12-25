import '../portal/a11y_tree.dart';
import '../portal/portal_client.dart';

/// One declarative step of an app macro.
enum MacroAction {
  startApp,
  verifyForeground,
  tapLabel,
  type,
  pressKey,
  swipeUp,
  wait,
}

class MacroStep {
  final MacroAction action;

  /// Candidate labels, tried in order (case-insensitive contains). App UI
  /// labels drift between versions, so every tap step carries several.
  final List<String> labelCandidates;

  /// Text to type; supports `{var}` substitution.
  final String? text;
  final String? appPackage;
  final int? keyCode;

  /// Attempts for label resolution before the step fails.
  final int attempts;

  /// Pause after the step completes (UI settle time).
  final Duration settle;

  /// Optional steps may fail without failing the macro (e.g. a swipe fallback
  /// that only applies to some app versions).
  final bool optional;

  /// With [fallbackOnly], the step is skipped entirely when the immediately
  /// preceding step succeeded. Use for "tap the button; else swipe" pairs so
  /// a successful tap is never followed by a redundant gesture.
  final bool fallbackOnly;

  const MacroStep(
    this.action, {
    this.labelCandidates = const [],
    this.text,
    this.appPackage,
    this.keyCode,
    this.attempts = 4,
    this.settle = const Duration(milliseconds: 700),
    this.optional = false,
    this.fallbackOnly = false,
  });
}

class Macro {
  final String id;
  final String label;
  final String appPackage;
  final List<MacroStep> steps;

  const Macro({
    required this.id,
    required this.label,
    required this.appPackage,
    required this.steps,
  });
}

class MacroRunResult {
  final bool ok;
  final String detail;
  final List<String> log;

  const MacroRunResult(this.ok, this.detail, this.log);

  @override
  String toString() => ok ? 'MacroRunResult(ok)' : 'MacroRunResult(fail: $detail)';
}

/// Executes scripted UI flows through Portal. Design rule ("model localizes,
/// code decides"): the LLM only extracts intent (contact, message); the
/// executor drives the UI deterministically and verifies each step against
/// the live a11y tree.
class MacroExecutor {
  final PortalGateway portal;

  /// Native launcher injected by the host app. Portal *can* start apps
  /// (POST /app in 0.7.25), but a direct intent is faster and survives
  /// Portal server restarts.
  final Future<bool> Function(String package)? appLauncher;

  /// Injectable pause so tests run instantly.
  final Future<void> Function(Duration) snooze;

  MacroExecutor({
    required this.portal,
    this.appLauncher,
    Future<void> Function(Duration)? snooze,
  }) : snooze = snooze ?? ((d) => Future.delayed(d));

  Future<MacroRunResult> run(
    Macro macro, {
    Map<String, String> variables = const {},
  }) async {
    final log = <String>[];
    var previousSucceeded = false;
    for (var i = 0; i < macro.steps.length; i++) {
      final step = macro.steps[i];
      if (step.fallbackOnly && previousSucceeded) {
        log.add('skip $i (fallback not needed)');
        continue;
      }
      final desc = _describe(i, step, variables);
      try {
        await _runStep(step, variables, log);
        log.add('ok  $desc');
        previousSucceeded = true;
      } catch (e) {
        log.add('ERR $desc -> $e');
        previousSucceeded = false;
        if (step.optional) continue;
        return MacroRunResult(
          false,
          'step $i (${step.action.name}) failed: $e',
          log,
        );
      }
      if (step.settle > Duration.zero) {
        await snooze(step.settle);
      }
    }
    return MacroRunResult(true, 'done', log);
  }

  String _describe(int i, MacroStep s, Map<String, String> vars) {
    switch (s.action) {
      case MacroAction.startApp:
        return '${i}:startApp ${s.appPackage}';
      case MacroAction.verifyForeground:
        return '${i}:verifyForeground ${s.appPackage}';
      case MacroAction.tapLabel:
        return '${i}:tapLabel ${s.labelCandidates.map((c) => _subst(c, vars)).join('|')}';
      case MacroAction.type:
        return '${i}:type "${_subst(s.text ?? '', vars)}"';
      case MacroAction.pressKey:
        return '${i}:pressKey ${s.keyCode}';
      case MacroAction.swipeUp:
        return '${i}:swipeUp';
      case MacroAction.wait:
        return '${i}:wait';
    }
  }

  Future<void> _runStep(
    MacroStep step,
    Map<String, String> vars,
    List<String> log,
  ) async {
    switch (step.action) {
      case MacroAction.startApp:
        final ok = appLauncher != null
            ? await appLauncher!(step.appPackage!)
            : await portal.startApp(step.appPackage!);
        if (!ok) throw 'could not start ${step.appPackage}';
        return;

      case MacroAction.verifyForeground:
        for (var a = 0; a < step.attempts; a++) {
          final state = await portal.phoneState();
          if (state.packageName.contains(step.appPackage!)) return;
          await snooze(const Duration(milliseconds: 500));
        }
        throw 'foreground app is not ${step.appPackage}';

      case MacroAction.tapLabel:
        final labels =
            step.labelCandidates.map((c) => _subst(c, vars)).toList();
        for (var a = 0; a < step.attempts; a++) {
          final tree = parseA11yTree(await portal.a11yTree());
          if (tree != null) {
            // Portal trees have no clickable flags; coordinate taps work.
            final node = findByLabels(tree, labels);
            if (node != null && node.bounds != null) {
              await portal.tap(node.bounds!.centerX, node.bounds!.centerY);
              return;
            }
          }
          await snooze(const Duration(milliseconds: 500));
        }
        throw 'label not found: ${labels.join("|")}';

      case MacroAction.type:
        await portal.inputText(_subst(step.text ?? '', vars));
        return;

      case MacroAction.pressKey:
        await portal.pressKey(step.keyCode!);
        return;

      case MacroAction.swipeUp:
        // Generic upward swipe from the lower third; used as the fallback
        // answer gesture for incoming-call screens.
        final state = await portal.phoneState();
        final screenH = 2200; // safe default; Portal swipe is relative
        await portal.swipe(
          x1: 540,
          y1: screenH - 400,
          x2: 540,
          y2: 600,
          durationMs: 350,
        );
        if (state.packageName.isEmpty) throw 'no foreground app';
        return;

      case MacroAction.wait:
        await snooze(step.settle);
        return;
    }
  }

  static String _subst(String s, Map<String, String> vars) {
    var out = s;
    vars.forEach((k, v) {
      out = out.replaceAll('{$k}', v);
    });
    return out;
  }
}

// ---------------------------------------------------------------------------
// Catalog: Viber / Messenger macros. Candidates cover common label variants;
// update after on-device testing (the executor logs which ones matched).
// ---------------------------------------------------------------------------

const String kViberPackage = 'com.viber.voip';
const String kMessengerPackage = 'com.facebook.orca';

final Macro viberSendMessage = Macro(
  id: 'viber_send_message',
  label: 'Send a Viber message',
  appPackage: kViberPackage,
  steps: [
    const MacroStep(MacroAction.startApp, appPackage: kViberPackage,
        settle: Duration(milliseconds: 2500)),
    const MacroStep(MacroAction.verifyForeground, appPackage: kViberPackage),
    const MacroStep(MacroAction.tapLabel,
        labelCandidates: ['Search'], settle: Duration(milliseconds: 1200)),
    const MacroStep(MacroAction.type, text: '{contact}',
        settle: Duration(milliseconds: 1500)),
    const MacroStep(MacroAction.tapLabel, labelCandidates: ['{contact}'],
        settle: Duration(milliseconds: 1500)),
    const MacroStep(MacroAction.tapLabel, labelCandidates: [
      'Type a message',
      'Free message',
      'Write a message',
      'Message',
    ], settle: Duration(milliseconds: 800)),
    const MacroStep(MacroAction.type, text: '{message}'),
    const MacroStep(MacroAction.tapLabel, labelCandidates: ['Send'],
        settle: Duration(milliseconds: 800)),
  ],
);

final Macro viberCallContact = Macro(
  id: 'viber_call',
  label: 'Call a contact on Viber',
  appPackage: kViberPackage,
  steps: [
    const MacroStep(MacroAction.startApp, appPackage: kViberPackage,
        settle: Duration(milliseconds: 2500)),
    const MacroStep(MacroAction.verifyForeground, appPackage: kViberPackage),
    const MacroStep(MacroAction.tapLabel,
        labelCandidates: ['Search'], settle: Duration(milliseconds: 1200)),
    const MacroStep(MacroAction.type, text: '{contact}',
        settle: Duration(milliseconds: 1500)),
    const MacroStep(MacroAction.tapLabel, labelCandidates: ['{contact}'],
        settle: Duration(milliseconds: 1500)),
    const MacroStep(MacroAction.tapLabel, labelCandidates: [
      'Free call',
      'Viber call',
      'Call',
    ]),
  ],
);

final Macro messengerSendMessage = Macro(
  id: 'messenger_send_message',
  label: 'Send a Messenger message',
  appPackage: kMessengerPackage,
  steps: [
    const MacroStep(MacroAction.startApp, appPackage: kMessengerPackage,
        settle: Duration(milliseconds: 2500)),
    const MacroStep(MacroAction.verifyForeground, appPackage: kMessengerPackage),
    const MacroStep(MacroAction.tapLabel,
        labelCandidates: ['Search'], settle: Duration(milliseconds: 1200)),
    const MacroStep(MacroAction.type, text: '{contact}',
        settle: Duration(milliseconds: 1500)),
    const MacroStep(MacroAction.tapLabel, labelCandidates: ['{contact}'],
        settle: Duration(milliseconds: 1500)),
    const MacroStep(MacroAction.tapLabel, labelCandidates: [
      'Type a message',
      'Write a message',
      'Aa',
      'Message',
    ], settle: Duration(milliseconds: 800)),
    const MacroStep(MacroAction.type, text: '{message}'),
    const MacroStep(MacroAction.tapLabel, labelCandidates: ['Send'],
        settle: Duration(milliseconds: 800)),
  ],
);

/// Answer an incoming call (works for cellular and VoIP screens): prefer the
/// labeled Answer/Accept button; fall back to the classic upward swipe.
final Macro answerIncomingCall = Macro(
  id: 'answer_call',
  label: 'Answer an incoming call',
  appPackage: '',
  steps: [
    const MacroStep(MacroAction.tapLabel, labelCandidates: [
      'Answer',
      'Accept',
      'icon will answer',
    ], attempts: 3, optional: true, settle: Duration(milliseconds: 400)),
    const MacroStep(MacroAction.swipeUp, optional: true, fallbackOnly: true),
  ],
);

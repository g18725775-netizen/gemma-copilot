import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:kitt/kitt.dart';

import 'voice/butler_controller.dart';

const MethodChannel _device = MethodChannel('kitt/device');

/// Every tool the model may call, wired to Portal, native Android channels,
/// or app macros. Specs double as the prompt schema; `dangerous` tools are
/// gated by the agent loop's confirmation + allowlist machinery.
ToolRegistry buildToolRegistry(ButlerController c) {
  final reg = ToolRegistry();

  PortalGateway portal() => c.portal!;

  Future<Object?> device(String method, [Map<String, dynamic>? args]) async {
    try {
      return await _device.invokeMethod(method, args);
    } on PlatformException catch (e) {
      return {'ok': false, 'error': e.message ?? e.code};
    }
  }

  // ---- Portal: screen state and control ------------------------------------

  reg.register(
    const ToolSpec(
      name: 'portal_state',
      description: 'Foreground app package, focused text, keyboard visibility.',
    ),
    (_) async => (await portal().phoneState()).toJson(),
  );

  reg.register(
    const ToolSpec(
      name: 'portal_tree',
      description:
          'Numbered list of tappable/editable elements on the current screen, '
          'with labels and centers. Read this before acting.',
    ),
    (_) async {
      final tree = parseA11yTree(await portal().a11yTree());
      if (tree == null) return 'screen is empty or unreadable';
      final compressed = compressA11y(tree);
      return compressed.isEmpty ? 'no actionable elements found' : compressed;
    },
  );

  reg.register(
    const ToolSpec(
      name: 'portal_tap_element',
      description: 'Tap an element by its label from portal_tree.',
      params: [ToolParam('label', 'string', description: 'exact label text')],
    ),
    (args) async {
      final tree = parseA11yTree(await portal().a11yTree());
      // No clickable flags in Portal trees; coordinate taps work on labels.
      final node = tree == null ? null : findByLabels(tree, [args['label'] as String]);
      if (node?.bounds == null) {
        return {'ok': false, 'error': 'label "${args['label']}" not found'};
      }
      await portal().tap(node!.bounds!.centerX, node.bounds!.centerY);
      return {'ok': true, 'tapped': args['label']};
    },
  );

  reg.register(
    const ToolSpec(
      name: 'portal_tap',
      description: 'Tap raw screen coordinates (use portal_tap_element instead '
          'when a label is known).',
      params: [ToolParam('x', 'int'), ToolParam('y', 'int')],
    ),
    (args) async {
      await portal().tap(args['x'] as int, args['y'] as int);
      return {'ok': true};
    },
  );

  reg.register(
    const ToolSpec(
      name: 'portal_type',
      description: 'Type text into the focused input field.',
      params: [ToolParam('text', 'string')],
    ),
    (args) async {
      await portal().inputText(args['text'] as String);
      return {'ok': true};
    },
  );

  reg.register(
    const ToolSpec(
      name: 'portal_swipe',
      description: 'Swipe between two points.',
      params: [
        ToolParam('x1', 'int'),
        ToolParam('y1', 'int'),
        ToolParam('x2', 'int'),
        ToolParam('y2', 'int'),
      ],
    ),
    (args) async {
      await portal().swipe(
        x1: args['x1'] as int,
        y1: args['y1'] as int,
        x2: args['x2'] as int,
        y2: args['y2'] as int,
      );
      return {'ok': true};
    },
  );

  reg.register(
    const ToolSpec(
      name: 'portal_key',
      description: 'Press a key: 4=back, 66=enter, 3=home.',
      params: [ToolParam('keycode', 'int')],
    ),
    (args) async {
      await portal().pressKey(args['keycode'] as int);
      return {'ok': true};
    },
  );

  reg.register(
    const ToolSpec(
      name: 'open_app',
      description:
          'Launch an app by friendly name (e.g. maps, weather, chrome, camera, settings, spotify) or package name (e.g. com.viber.voip).',
      params: [
        ToolParam(
          'package',
          'string',
          description:
              'App name or package identifier, e.g. maps, weather, chrome, settings, spotify, or com.viber.voip.',
        ),
      ],
    ),
    (args) => device('launchApp', {'package': args['package']}),
  );

  reg.register(
    const ToolSpec(
      name: 'close_app',
      description:
          'Close/exit an app by friendly name (e.g. spotify, maps, chrome, camera, youtube music) or package name. Stops media playback if it is a music app.',
      params: [
        ToolParam(
          'package',
          'string',
          description: 'App name or package identifier to close.',
        ),
      ],
    ),
    (args) => device('closeApp', {'package': args['package']}),
  );

  reg.register(
    const ToolSpec(
      name: 'tasker_run',
      description:
          'Trigger an automation task in Tasker, e.g. Weather, Maps, or a custom device routine.',
      params: [
        ToolParam('task', 'string', description: 'Name of the Tasker task to run'),
        ToolParam('param1', 'string', description: 'Optional first parameter / query (%par1)', required: false),
        ToolParam('param2', 'string', description: 'Optional second parameter (%par2)', required: false),
      ],
    ),
    (args) => device('taskerRun', {
      'task': args['task'],
      'param1': args['param1'] ?? '',
      'param2': args['param2'] ?? '',
    }),
  );

  // ---- Driving: navigation, media, clock, speakerphone ---------------------

  reg.register(
    const ToolSpec(
      name: 'navigate_to',
      description: 'Start turn-by-turn driving navigation in Google Maps.',
      params: [
        ToolParam(
          'destination',
          'string',
          description: 'Place name or street address to navigate to.',
        ),
      ],
    ),
    (args) => device('navigateTo', {'destination': args['destination']}),
  );

  reg.register(
    const ToolSpec(
      name: 'media_control',
      description: 'Control music playback and media volume hands-free.',
      params: [
        ToolParam(
          'action',
          'string',
          description:
              'One of: play, pause, toggle, next, previous, volume_up, volume_down, mute, unmute.',
        ),
      ],
    ),
    (args) => device('mediaControl', {'action': args['action']}),
  );

  reg.register(
    const ToolSpec(
      name: 'current_time',
      description: 'Get the exact local time and date.',
    ),
    (_) => device('currentTime'),
  );

  reg.register(
    const ToolSpec(
      name: 'speakerphone',
      description: 'Turn speakerphone on or off during a call.',
      params: [ToolParam('enabled', 'bool')],
    ),
    (args) => device('setSpeakerphone', {'enabled': args['enabled'] == true}),
  );

  // ---- Native device: SMS, contacts, telephony -----------------------------

  reg.register(
    const ToolSpec(
      name: 'sms_list',
      description: 'Recent SMS messages, optionally filtered by sender.',
      params: [ToolParam('query', 'string', required: false)],
    ),
    (args) => device('smsList', {'query': args['query'] ?? ''}),
  );

  reg.register(
    const ToolSpec(
      name: 'sms_send',
      description: 'Send an SMS.',
      dangerous: true,
      params: [ToolParam('to', 'string'), ToolParam('body', 'string')],
    ),
    (args) => device('smsSend', {'to': args['to'], 'body': args['body']}),
  );

  reg.register(
    const ToolSpec(
      name: 'contacts_find',
      description: 'Look up a contact by name; returns numbers.',
      params: [ToolParam('name', 'string')],
    ),
    (args) => device('contactsFind', {'name': args['name']}),
  );

  reg.register(
    const ToolSpec(
      name: 'call',
      description: 'Place a phone call (uses speakerphone by default in driving mode).',
      dangerous: true,
      params: [
        ToolParam('number', 'string'),
        ToolParam('speakerphone', 'bool', required: false),
      ],
    ),
    (args) => device('dial', {
      'number': args['number'],
      'speakerphone': args['speakerphone'] ?? c.config.autoSpeakerphone,
    }),
  );

  reg.register(
    const ToolSpec(
      name: 'answer_call',
      description: 'Answer an incoming call (cellular or VoIP).',
    ),
    (_) async {
      final results = <String>[];
      // Official Telecom path first (works for cellular on most ROMs).
      final telecom = await device('answerCall', {
        'speakerphone': c.config.autoSpeakerphone,
      });
      results.add('telecom: ${jsonEncode(telecom)}');
      // Then the gesture fallback for VoIP screens that are still ringing.
      await c.macroExec!.run(answerIncomingCall);
      results.add('gesture fallback executed');
      return {'ok': true, 'detail': results.join('; ')};
    },
  );

  reg.register(
    const ToolSpec(name: 'battery', description: 'Battery level and charging state.'),
    (_) => device('battery'),
  );

  // ---- App macros: Viber / Messenger ---------------------------------------

  Future<Map<String, dynamic>> runMacro(
    Macro macro,
    Map<String, String> vars,
  ) async {
    final r = await c.macroExec!.run(macro, variables: vars);
    return {
      'ok': r.ok,
      'detail': r.detail,
      'log': r.log.take(12).join(' | '),
    };
  }

  reg.register(
    const ToolSpec(
      name: 'viber_send',
      description: 'Send a Viber message to a contact.',
      dangerous: true,
      params: [ToolParam('contact', 'string'), ToolParam('message', 'string')],
    ),
    (args) => runMacro(viberSendMessage,
        {'contact': args['contact'] as String, 'message': args['message'] as String}),
  );

  reg.register(
    const ToolSpec(
      name: 'viber_call',
      description: 'Start a Viber call with a contact.',
      dangerous: true,
      params: [ToolParam('contact', 'string')],
    ),
    (args) => runMacro(viberCallContact, {'contact': args['contact'] as String}),
  );

  reg.register(
    const ToolSpec(
      name: 'messenger_send',
      description: 'Send a Facebook Messenger message to a contact.',
      dangerous: true,
      params: [ToolParam('contact', 'string'), ToolParam('message', 'string')],
    ),
    (args) => runMacro(messengerSendMessage,
        {'contact': args['contact'] as String, 'message': args['message'] as String}),
  );

  return reg;
}

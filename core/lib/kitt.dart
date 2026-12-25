/// kitt_core - agent core for the gemma-kitt butler.
///
/// The butler runs on-device on Android phones inside a Flutter app that embeds
/// LiteRT-LM (Gemma 4 E2B/E4B `.litertlm`). Everything in this package is the
/// model-independent brain: parsing tool calls out of Gemma's often-messy
/// output, executing tools through Mobilerun Portal or native Android
/// channels, and deciding which notifications to speak aloud.
library kitt;

export 'src/agent/agent_loop.dart';
export 'src/agent/guardrails.dart';
export 'src/config/kitt_config.dart';
export 'src/engine/lm_engine.dart';
export 'src/engine/stub_engine.dart';
export 'src/macros/app_macros.dart';
export 'src/notify/announce_rules.dart';
export 'src/portal/a11y_tree.dart';
export 'src/portal/portal_client.dart';
export 'src/tools/tool_call_parser.dart';
export 'src/tools/tool_registry.dart';

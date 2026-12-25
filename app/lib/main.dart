import 'package:flutter/material.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_litertlm/flutter_edge_ai_litertlm.dart';
import 'package:path_provider/path_provider.dart';

import 'package:kitt/kitt.dart';

import 'engine/flutter_gemma_engine.dart';
import 'ui/home_screen.dart';
import 'voice/butler_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FlutterEdgeAi.initialize(
    inferenceEngines: [LiteRtLmEngine()],
  );
  final dir = await getApplicationDocumentsDirectory();
  final configPath = '${dir.path}/kitt.json';
  final config = await KittConfig.load(configPath);

  final controller = ButlerController(
    config: config,
    configPath: configPath,
    engine: FlutterGemmaEngine(),
  );
  await controller.init();

  runApp(CopilotApp(controller));
}

class CopilotApp extends StatelessWidget {
  final ButlerController controller;

  const CopilotApp(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Copilot',
      theme: ThemeData.dark(useMaterial3: true),
      home: HomeScreen(controller: controller),
    );
  }
}

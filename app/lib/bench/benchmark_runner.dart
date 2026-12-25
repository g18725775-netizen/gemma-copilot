import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:kitt/kitt.dart';

import '../voice/butler_controller.dart';

/// M0 benchmark: measures real decode throughput on this device so the
/// backend decision (cpu vs gpu+MTP) is data, not hope.
///
/// Method: fixed prompts, N runs each, wall-clock timing around engine.chat.
/// Token counts are approximated from characters (1 token ~ 4 chars) unless
/// the engine exposes exact counts; see bench/BENCH_PLAN.md for the full
/// matrix to run (cpu / gpu / mtp on-off).
class BenchmarkScreen extends StatefulWidget {
  final ButlerController controller;

  const BenchmarkScreen(this.controller, {super.key});

  @override
  State<BenchmarkScreen> createState() => _BenchmarkScreenState();
}

class _BenchmarkScreenState extends State<BenchmarkScreen> {
  late final ButlerController c = widget.controller;
  bool _running = false;
  final List<Map<String, dynamic>> _results = [];

  static const _prompts = [
    'Answer in one short sentence: what is a butler?',
    'Reply with exactly this JSON and nothing else: {"name": "battery", "args": {}}',
    'Write one sentence describing this app.',
  ];

  Future<void> _run() async {
    setState(() => _running = true);
    _results.clear();
    try {
      for (var i = 0; i < _prompts.length; i++) {
        final sw = Stopwatch()..start();
        final out = await c.engine.chat(
          [
            LmMessage('system', c.systemPrompt ?? 'You are KITT.'),
            LmMessage('user', _prompts[i]),
          ],
        );
        sw.stop();
        final approxTokens = (out.length / 4).ceil();
        _results.add({
          'prompt': i + 1,
          'seconds': sw.elapsedMilliseconds / 1000,
          'approxTokens': approxTokens,
          'tokensPerSec':
              (approxTokens / (sw.elapsedMilliseconds / 1000)).toStringAsFixed(1),
          'backend': c.engine.backend,
          'mtp': c.engine.mtpEnabled,
          'output': out.length > 80 ? '${out.substring(0, 80)}…' : out,
        });
        setState(() {});
      }
      await _persist();
    } catch (e) {
      _results.add({'error': '$e'});
      setState(() {});
    }
    if (mounted) setState(() => _running = false);
  }

  Future<void> _persist() async {
    try {
      String deviceLabel = 'Android';
      try {
        final info = await const MethodChannel('kitt/device')
            .invokeMethod<Map<Object?, Object?>>('deviceInfo');
        if (info != null) {
          deviceLabel = '${info['manufacturer']} ${info['model']} (Android ${info['release']})';
        }
      } catch (_) {}
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/bench_${DateTime.now().millisecondsSinceEpoch}.json');
      await f.writeAsString(jsonEncode({
        'device': deviceLabel,
        'model': c.config.model.toJson(),
        'results': _results,
      }));
    } catch (_) {
      // benchmark results are best-effort
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('M0 Benchmark')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          FilledButton(
            onPressed: _running || !c.engineLoaded ? null : _run,
            child: Text(_running
                ? 'running...'
                : c.engineLoaded
                    ? 'Run benchmark'
                    : 'Load the model first'),
          ),
          const SizedBox(height: 12),
          for (final r in _results)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Text(const JsonEncoder.withIndent('  ').convert(r),
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              ),
            ),
        ],
      ),
    );
  }
}

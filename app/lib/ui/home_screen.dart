import 'package:flutter/material.dart';

import '../bench/benchmark_runner.dart';
import '../voice/butler_controller.dart';
import 'driving_screen.dart';

/// One-screen ops console: status, onboarding fields, voice controls, a
/// text input for keyboard-driven testing (useful during one-time setup
/// with the OTG mouse), and the live log.
class HomeScreen extends StatefulWidget {
  final ButlerController controller;

  const HomeScreen({super.key, required this.controller});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final ButlerController c = widget.controller;
  final _utterance = TextEditingController();
  final _token = TextEditingController();
  final _allowlist = TextEditingController();

  @override
  void initState() {
    super.initState();
    c.addListener(_onChange);
    _token.text = c.config.portalToken;
    _allowlist.text = c.config.allowlist.join(', ');
  }

  @override
  void dispose() {
    c.removeListener(_onChange);
    _utterance.dispose();
    _token.dispose();
    _allowlist.dispose();
    super.dispose();
  }

  void _onChange() => setState(() {});

  Future<void> _editFavorites() async {
    final map = await c.loadFavoriteApps();
    if (!mounted) return;
    final aliasCtrl = TextEditingController();
    final pkgCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Favorite Apps'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Map spoken nicknames to exact package IDs (e.g. "music" → com.spotify.music).',
                    style: TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  for (final entry in map.entries)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(entry.key),
                      subtitle: Text(entry.value, style: const TextStyle(fontSize: 11)),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () {
                          map.remove(entry.key);
                          setDlg(() {});
                        },
                      ),
                    ),
                  const Divider(),
                  TextField(
                    controller: aliasCtrl,
                    decoration: const InputDecoration(labelText: 'Spoken nickname'),
                  ),
                  TextField(
                    controller: pkgCtrl,
                    decoration: const InputDecoration(labelText: 'Package ID (e.g. com.waze)'),
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () {
                        final k = aliasCtrl.text.trim().toLowerCase();
                        final v = pkgCtrl.text.trim();
                        if (k.isNotEmpty && v.isNotEmpty) {
                          map[k] = v;
                          aliasCtrl.clear();
                          pkgCtrl.clear();
                          setDlg(() {});
                        }
                      },
                      child: const Text('Add'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                await c.saveFavoriteApps(map);
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    aliasCtrl.dispose();
    pkgCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Copilot'),
        actions: [
          IconButton(
            tooltip: 'Driving Mode',
            icon: const Icon(Icons.directions_car),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => DrivingScreen(controller: c)),
            ),
          ),
          IconButton(
            tooltip: 'Benchmark',
            icon: const Icon(Icons.speed),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => BenchmarkScreen(c)),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text('Status: ${c.status}',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: c.engineLoaded ? null : c.loadModel,
                child: Text(c.engineLoaded ? 'model loaded' : 'Load model'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: c.voiceRunning ? c.stopVoice : c.startVoice,
              child: Text(c.voiceRunning ? 'Stop voice' : 'Start voice'),
            ),
          ]),
          const SizedBox(height: 8),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Continuous conversation'),
            subtitle: const Text('Listen for follow-up replies after speaking'),
            value: c.config.continuousConversation,
            onChanged: c.setContinuousConversation,
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Auto speakerphone on calls'),
            value: c.config.autoSpeakerphone,
            onChanged: c.setAutoSpeakerphone,
          ),
          Row(children: [
            const Text('Model: '),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('Gemma 4 E2B (8 GB+)'),
              selected: !c.config.model.name.toLowerCase().contains('e4b'),
              onSelected: (_) => c.selectModelVariant('e2b'),
            ),
            const SizedBox(width: 8),
            ChoiceChip(
              label: const Text('E4B (12 GB+)'),
              selected: c.config.model.name.toLowerCase().contains('e4b'),
              onSelected: (_) => c.selectModelVariant('e4b'),
            ),
          ]),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: c.requestPermissions,
                child: const Text('Permissions'),
              ),
              OutlinedButton(
                onPressed: c.openNotificationSettings,
                child: const Text('Notif access'),
              ),
              OutlinedButton(
                onPressed: c.requestIgnoreBatteryOptimizations,
                child: const Text('No battery sleep'),
              ),
              OutlinedButton(
                onPressed: _editFavorites,
                child: const Text('Favorite apps'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () async {
                  final ok = await c.pingPortal();
                  await c.speak(ok
                      ? 'Portal is online.'
                      : 'Portal is not reachable. Check the app and token.');
                },
                child: const Text('Ping Portal'),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () => c.speak('What did I miss?'),
              child: const Text('Announce test'),
            ),
          ]),
          const Divider(height: 24),
          TextField(
            controller: _token,
            decoration: const InputDecoration(
              labelText: 'Portal token',
              hintText: 'shown in the Portal app',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _allowlist,
            decoration: const InputDecoration(
              labelText: 'Allowlist (comma-separated contacts/numbers)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () async {
                c.config.portalToken = _token.text.trim();
                await c.saveAllowlist(_allowlist.text);
              },
              child: const Text('Save'),
            ),
          ),
          const Divider(height: 24),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _utterance,
                decoration: const InputDecoration(
                  labelText: 'Say something (text input for setup)',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (v) {
                  c.handleUtterance(v);
                  _utterance.clear();
                },
              ),
            ),
            IconButton(
              icon: const Icon(Icons.mic),
              tooltip: 'Push to talk',
              onPressed: c.captureCommand,
            ),
          ]),
          const Divider(height: 24),
          Text('Log', style: Theme.of(context).textTheme.titleSmall),
          ...c.logs.reversed.map(
            (l) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Text(l,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }
}

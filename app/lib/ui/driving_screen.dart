import 'package:flutter/material.dart';

import '../voice/butler_controller.dart';

/// High-contrast OLED-friendly driving interface with large tap targets,
/// live voice state indicator, and instant quick actions.
class DrivingScreen extends StatefulWidget {
  final ButlerController controller;

  const DrivingScreen({super.key, required this.controller});

  @override
  State<DrivingScreen> createState() => _DrivingScreenState();
}

class _DrivingScreenState extends State<DrivingScreen> {
  late final ButlerController c = widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChange);
  }

  @override
  void dispose() {
    c.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() => setState(() {});

  (Color, String, IconData) _phaseStyle() {
    if (!c.voiceRunning) {
      return (Colors.grey.shade700, 'TAP START TO ARM VOICE', Icons.mic_off);
    }
    switch (c.voicePhase) {
      case 'listening':
        return (Colors.cyanAccent.shade400, 'LISTENING…', Icons.mic);
      case 'followup':
        return (Colors.tealAccent.shade400, 'KEEP TALKING…', Icons.record_voice_over);
      case 'thinking':
        return (Colors.amberAccent.shade400, 'THINKING…', Icons.psychology);
      case 'speaking':
        return (Colors.lightGreenAccent.shade400, 'SPEAKING', Icons.volume_up);
      default:
        return (Colors.blueAccent.shade200, 'SAY "COPILOT"', Icons.graphic_eq);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (accent, label, icon) = _phaseStyle();
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('COPILOT · DRIVE', style: TextStyle(letterSpacing: 1.5)),
        actions: [
          IconButton(
            tooltip: 'Console & Settings',
            icon: const Icon(Icons.tune),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              // Large tap-to-talk orb
              Expanded(
                flex: 5,
                child: GestureDetector(
                  onTap: () {
                    if (!c.voiceRunning) {
                      c.startVoice();
                    } else {
                      c.captureCommand();
                    }
                  },
                  child: Center(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      width: 210,
                      height: 210,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: accent.withValues(alpha: 0.14),
                        border: Border.all(color: accent, width: 4),
                        boxShadow: [
                          BoxShadow(
                            color: accent.withValues(alpha: 0.35),
                            blurRadius: 28,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(icon, size: 64, color: accent),
                          const SizedBox(height: 10),
                          Text(
                            label,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: accent,
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                              letterSpacing: 1.2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // Live transcript panel
              Expanded(
                flex: 3,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade900,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.grey.shade800),
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (c.lastUserText.isNotEmpty) ...[
                          Text(
                            'YOU: ${c.lastUserText}',
                            style: const TextStyle(color: Colors.white70, fontSize: 15),
                          ),
                          const SizedBox(height: 8),
                        ],
                        Text(
                          c.lastAssistantText.isEmpty
                              ? (c.engineLoaded
                                  ? 'Ready. Tap the circle or say "Copilot".'
                                  : c.status)
                              : c.lastAssistantText,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              // Big thumb-friendly quick driving controls
              Row(
                children: [
                  _BigBtn(
                    icon: Icons.play_arrow,
                    label: 'Play',
                    onTap: () => c.handleUtterance('play music'),
                  ),
                  const SizedBox(width: 10),
                  _BigBtn(
                    icon: Icons.pause,
                    label: 'Pause',
                    onTap: () => c.handleUtterance('pause music'),
                  ),
                  const SizedBox(width: 10),
                  _BigBtn(
                    icon: Icons.skip_next,
                    label: 'Next',
                    onTap: () => c.handleUtterance('next song'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  _BigBtn(
                    icon: Icons.stop,
                    label: 'Stop Music',
                    color: Colors.orangeAccent,
                    onTap: () => c.handleUtterance('close spotify'),
                  ),
                  const SizedBox(width: 10),
                  _BigBtn(
                    icon: Icons.music_note,
                    label: 'Spotify',
                    onTap: () => c.handleUtterance('open spotify'),
                  ),
                  const SizedBox(width: 10),
                  _BigBtn(
                    icon: Icons.navigation,
                    label: 'Maps',
                    onTap: () => c.handleUtterance('open maps'),
                  ),
                  const SizedBox(width: 10),
                  _BigBtn(
                    icon: c.voiceRunning ? Icons.mic_off : Icons.mic,
                    label: c.voiceRunning ? 'Mute' : 'Arm',
                    color: c.voiceRunning ? Colors.redAccent : Colors.greenAccent,
                    onTap: c.voiceRunning ? c.stopVoice : c.startVoice,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BigBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;

  const _BigBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final fg = color ?? Colors.white;
    return Expanded(
      child: SizedBox(
        height: 64,
        child: FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Colors.grey.shade900,
            foregroundColor: fg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: color?.withValues(alpha: 0.6) ?? Colors.grey.shade700),
            ),
          ),
          onPressed: onTap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 22),
              const SizedBox(height: 2),
              Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }
}

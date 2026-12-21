import 'package:flutter/cupertino.dart';

import '../services/ppg_mode_controller.dart';

class PPGSourceSelector extends StatelessWidget {
  const PPGSourceSelector({
    super.key,
    required this.controller,
    required this.enabled,
    required this.onSelected,
  });
  final PPGModeController controller;
  final bool enabled;
  final Future<void> Function(PPGMode) onSelected;

  @override
  Widget build(BuildContext context) {
    const muted = Color(0xFFB0C4DE);
    final ready = controller.ready;
    final mode = controller.activeMode;
    final canSelect = enabled && ready;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF142B48),
        border: Border.all(color: const Color(0xFF29415F)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'PPG Data Source',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Color(0xFFF1F5FF),
            ),
          ),
          const SizedBox(height: 12),
          IgnorePointer(
            ignoring: !canSelect,
            child: Opacity(
              opacity: canSelect ? 1 : 0.55,
              child: CupertinoSlidingSegmentedControl<PPGMode>(
                groupValue: mode,
                children: const {
                  PPGMode.dataset: Text('Dataset'),
                  PPGMode.hardware: Text('Real Sensor'),
                },
                onValueChanged: (value) {
                  if (value != null && canSelect) onSelected(value);
                },
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (controller.switching) const CupertinoActivityIndicator(),
          Text(
            controller.switching
                ? 'Switching source…'
                : !controller.attached
                ? 'Connect BLE to select a source.'
                : !ready
                ? 'Source not confirmed.'
                : mode == PPGMode.hardware
                ? 'MAX30102 active · 100 → 125 Hz'
                : 'Flash dataset active · 125 Hz',
            style: const TextStyle(color: muted, fontSize: 13),
          ),
          if (controller.error != null)
            Text(
              controller.error!,
              style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 13),
            ),
          if (enabled && controller.attached && !ready && !controller.switching)
            CupertinoButton(
              onPressed: controller.refresh,
              child: const Text('Refresh source status'),
            ),
          if (ready && !enabled)
            const Text(
              'Source selection locked during recording or connection changes.',
              style: TextStyle(color: muted, fontSize: 12),
            ),
        ],
      ),
    );
  }
}

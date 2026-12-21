import 'package:flutter/cupertino.dart';

class PulseWearBrand extends StatelessWidget {
  const PulseWearBrand({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: Image.asset(
            'assets/images/pulsewear_icon.png',
            width: 100,
            height: 100,
            fit: BoxFit.cover,
          ),
        ),

        const SizedBox(height: 14),

        const Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: 'PulseWear ',
                style: TextStyle(color: Color(0xFFF1F5FF)),
              ),
              TextSpan(
                text: 'AI',
                style: TextStyle(color: Color(0xFF34D399)),
              ),
            ],
          ),
          style: TextStyle(
            fontSize: 32,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
          ),
        ),

        const SizedBox(height: 8),

        const Text(
          'AI-Powered Wearable Cardiac Monitoring',
          textAlign: TextAlign.center,
          style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 13),
        ),

        const SizedBox(height: 12),

        const Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            _FeatureLabel(label: 'Wearable PPG'),
            _FeatureLabel(label: 'Edge AI'),
            _FeatureLabel(label: 'ECG Research'),
          ],
        ),

        const SizedBox(height: 10),

        const Text(
          'Research Prototype',
          style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 11),
        ),
      ],
    );
  }
}

class _FeatureLabel extends StatelessWidget {
  const _FeatureLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF142B48),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF29415F)),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Color(0xFF60A5FA),
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

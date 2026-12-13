import 'package:flutter/material.dart';

import '../services/demo.dart';

/// Shown on every screen while the demo is on.
class DemoBanner extends StatelessWidget {
  const DemoBanner({super.key, required this.navigator});

  /// The banner sits above the navigator: its dialog opens in it.
  final GlobalKey<NavigatorState> navigator;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Material(
      color: c.tertiaryContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
          child: Row(
            children: [
              Icon(Icons.science_outlined, size: 18, color: c.onTertiaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Demo: sample papers, search and AI answers. Nothing leaves this device.',
                  style: TextStyle(color: c.onTertiaryContainer, fontSize: 13),
                ),
              ),
              TextButton(
                onPressed: () {
                  final c = navigator.currentContext;
                  if (c != null) confirmLeaveDemo(c);
                },
                child: const Text('Leave demo'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Starts the demo after a short explanation.
Future<void> startDemo(BuildContext context) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.science_outlined),
      title: const Text('Try the demo?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: const Text(
          'The app opens with a sample library, search results and AI answers, so you can try '
          'everything without a Mendeley account or API keys. The abstracts are short summaries written for '
          'the demo; the sample PDF is an open-access article (CC BY 4.0). Your own settings and library are '
          'kept aside and come back when you leave the demo.',
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Start demo')),
      ],
    ),
  );
  if (yes == true) await Demo.set(true);
}

Future<void> confirmLeaveDemo(BuildContext context) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Leave the demo?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: const Text('The sample data is removed, and your own settings and library come back.'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Stay')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Leave demo')),
      ],
    ),
  );
  if (yes == true) await Demo.set(false);
}

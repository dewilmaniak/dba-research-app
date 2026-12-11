import 'package:flutter/material.dart';

import '../services/speaker.dart';

const speeds = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

/// Controls for reading aloud (back, pause, forward, speed — tap to change — and stop), shown at the bottom of every screen while a paper is being read.
class ListenBar extends StatelessWidget {
  const ListenBar({super.key, required this.speaker});

  final Speaker speaker;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: speaker,
        builder: (context, _) {
          if (speaker.state == ListenState.idle) return const SizedBox.shrink();
          final playing = speaker.state == ListenState.playing;
          final t = Theme.of(context).textTheme;
          return Material(
            elevation: 6,
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            child: SafeArea(
              top: false,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                LinearProgressIndicator(value: speaker.progress, minHeight: 2),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                  child: Row(children: [
                    const Icon(Icons.headphones, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text(speaker.title ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyMedium),
                        Text(
                          '${speaker.what == ListenWhat.abstract ? 'Abstract' : 'Whole article'} · '
                          '${speaker.index + 1 > speaker.pieces.length ? speaker.pieces.length : speaker.index + 1} of ${speaker.pieces.length}'
                          '${speaker.preparing ? ' · preparing voice…' : speaker.neural != null ? ' · ${speaker.neural!.title}' : ''}',
                          style: t.bodySmall,
                        ),
                      ]),
                    ),
                    IconButton(icon: const Icon(Icons.skip_previous), onPressed: () => speaker.skip(-1)),
                    IconButton.filled(
                      icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                      onPressed: playing ? speaker.pause : speaker.resume,
                    ),
                    IconButton(icon: const Icon(Icons.skip_next), onPressed: () => speaker.skip(1)),
                    // a plain button: the bar sits above the app's navigator, where menus and
                    // tooltips cannot open
                    TextButton(
                      onPressed: () => speaker.setSpeed(speeds[(speeds.indexOf(speaker.speed) + 1) % speeds.length]),
                      child: Text('${speaker.speed}x'),
                    ),
                    IconButton(icon: const Icon(Icons.close), onPressed: speaker.stop),
                  ]),
                ),
              ]),
            ),
          );
        },
      );
}

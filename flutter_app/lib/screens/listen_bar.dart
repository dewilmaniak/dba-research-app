import 'package:flutter/material.dart';

import '../services/speaker.dart';

const speeds = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

/// Controls for reading aloud, shown at the bottom of every screen while a paper is read: a bar to
/// drag (or tap) to any point, the chapter and the sentence being read, chapters to jump to,
/// pause, speed and stop.
///
/// The bar sits above the app's navigator, where menus, tooltips and sliders cannot open their
/// overlays: everything here is plain widgets.
class ListenBar extends StatefulWidget {
  const ListenBar({super.key, required this.speaker});

  final Speaker speaker;

  @override
  State<ListenBar> createState() => _ListenBarState();
}

class _ListenBarState extends State<ListenBar> {
  double? _drag; // 0…1 while the position bar is dragged
  bool _chapters = false; // the chapter list is open

  Speaker get s => widget.speaker;

  int _pieceAt(double f) => (f * (s.pieces.length - 1)).round().clamp(0, s.pieces.length - 1);

  double _fraction(int piece) => s.pieces.length < 2 ? 0 : piece / (s.pieces.length - 1);

  void _seekTo(double f) {
    setState(() => _drag = null);
    s.seek(_pieceAt(f));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: s,
        builder: (context, _) {
          if (s.state == ListenState.idle) return const SizedBox.shrink();
          final playing = s.state == ListenState.playing;
          final scheme = Theme.of(context).colorScheme;
          final t = Theme.of(context).textTheme;
          final at = _drag == null ? s.index : _pieceAt(_drag!);
          final chapter = s.chapterOf(at);
          final percent = s.pieces.isEmpty ? 0 : (100 * at / s.pieces.length).round();
          final where = [
            switch (s.what) {
              ListenWhat.abstract => 'Abstract',
              ListenWhat.highlights => chapter >= 0 ? 'Highlights · ${s.chapters[chapter].title}' : 'Highlights',
              ListenWhat.article => chapter >= 0 ? s.chapters[chapter].title : 'Whole article',
              ListenWhat.selection => 'Selection',
            },
            '$percent%',
            if (_drag == null && s.preparing) 'preparing voice…',
          ].join(' · ');
          final sentence = at < s.pieces.length ? s.pieces[at] : '';
          return Material(
            color: scheme.surface,
            shape: Border(top: BorderSide(color: scheme.outlineVariant)),
            child: SafeArea(
              top: false,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                _PositionBar(
                  value: _drag ?? _fraction(s.index),
                  marks: [for (final c in s.chapters.where((c) => c.level == 1 && c.piece > 0)) _fraction(c.piece)],
                  dragging: _drag != null,
                  onDrag: (f) => setState(() => _drag = f),
                  onDone: _seekTo,
                ),
                if (_chapters && s.chapters.isNotEmpty) _chapterList(context, chapter),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 10),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text(s.title ?? '',
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: t.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
                        InkWell(
                          onTap: s.chapters.isEmpty ? null : () => setState(() => _chapters = !_chapters),
                          child: Row(children: [
                            Flexible(
                              child: Text(where,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.labelMedium?.copyWith(color: scheme.primary, fontWeight: FontWeight.w600)),
                            ),
                            if (s.chapters.isNotEmpty)
                              Icon(_chapters ? Icons.expand_more : Icons.expand_less, size: 16, color: scheme.primary),
                          ]),
                        ),
                        const SizedBox(height: 2),
                        // the sentence being read (while dragging: the one it would go on with)
                        Text(sentence,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: t.bodyMedium?.copyWith(color: scheme.onSurfaceVariant, height: 1.35)),
                      ]),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: s.paragraphs.length < 2 ? 'Back one sentence' : 'Previous paragraph',
                      icon: const Icon(Icons.skip_previous_rounded),
                      onPressed: s.previousParagraph,
                    ),
                    IconButton.filled(
                      tooltip: playing ? 'Pause' : 'Play',
                      iconSize: 28,
                      // the theme's muted icon colour is for plain icon buttons: here the icon must stand out
                      style: IconButton.styleFrom(
                        shape: const CircleBorder(),
                        fixedSize: const Size(48, 48),
                        backgroundColor: scheme.primary,
                        foregroundColor: scheme.onPrimary,
                      ),
                      icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                      onPressed: playing ? s.pause : s.resume,
                    ),
                    IconButton(
                      tooltip: s.paragraphs.length < 2 ? 'Forward one sentence' : 'Next paragraph',
                      icon: const Icon(Icons.skip_next_rounded),
                      onPressed: s.nextParagraph,
                    ),
                    const SizedBox(width: 4),
                    Tooltip(
                      message: 'Reading speed',
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                            minimumSize: const Size(56, 36), padding: const EdgeInsets.symmetric(horizontal: 10)),
                        onPressed: () => s.setSpeed(speeds[(speeds.indexOf(s.speed) + 1) % speeds.length]),
                        child: Text('${s.speed}×'),
                      ),
                    ),
                    IconButton(tooltip: 'Stop reading', icon: const Icon(Icons.close_rounded), onPressed: s.stop),
                  ]),
                ),
              ]),
            ),
          );
        },
      );

  Widget _chapterList(BuildContext context, int current) {
    final t = Theme.of(context).textTheme;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.4),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 4),
        children: [
          for (var k = 0; k < s.chapters.length; k++)
            InkWell(
              onTap: () {
                setState(() => _chapters = false);
                s.seek(s.chapters[k].piece);
              },
              child: Padding(
                padding: EdgeInsets.fromLTRB(s.chapters[k].level == 1 ? 16 : 32, 8, 16, 8),
                child: Text(
                  s.chapters[k].title,
                  style: (s.chapters[k].level == 1 ? t.bodyMedium : t.bodySmall)
                      ?.copyWith(fontWeight: k == current ? FontWeight.bold : null),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A thin progress bar with chapter marks that can be tapped or dragged to a point.
class _PositionBar extends StatelessWidget {
  const _PositionBar({
    required this.value,
    required this.marks,
    required this.dragging,
    required this.onDrag,
    required this.onDone,
  });

  final double value;
  final List<double> marks;
  final bool dragging;
  final ValueChanged<double> onDrag;
  final ValueChanged<double> onDone;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        double at(Offset p) => (p.dx / box.maxWidth).clamp(0.0, 1.0);
        var last = value;
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => onDone(at(d.localPosition)),
            onHorizontalDragStart: (d) => onDrag(last = at(d.localPosition)),
            onHorizontalDragUpdate: (d) => onDrag(last = at(d.localPosition)),
            onHorizontalDragEnd: (_) => onDone(last),
            child: SizedBox(
              height: 20,
              width: double.infinity,
              child: CustomPaint(
                painter: _BarPainter(value.clamp(0.0, 1.0), marks, dragging, Theme.of(context).colorScheme),
              ),
            ),
          ),
        );
      });
}

class _BarPainter extends CustomPainter {
  _BarPainter(this.value, this.marks, this.dragging, this.scheme);

  final double value;
  final List<double> marks;
  final bool dragging;
  final ColorScheme scheme;

  @override
  void paint(Canvas canvas, Size size) {
    const inset = 8.0; // room for the knob at both ends
    final w = size.width - 2 * inset;
    final y = size.height / 2;
    final track = Paint()
      ..color = scheme.outlineVariant
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(inset, y), Offset(inset + w, y), track);
    canvas.drawLine(Offset(inset, y), Offset(inset + w * value, y), track..color = scheme.primary);
    final mark = Paint()
      ..color = scheme.surface
      ..strokeWidth = 2;
    for (final m in marks) {
      canvas.drawLine(Offset(inset + w * m, y - 2), Offset(inset + w * m, y + 2), mark);
    }
    canvas.drawCircle(Offset(inset + w * value, y), dragging ? 8 : 5, Paint()..color = scheme.primary);
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.value != value || old.dragging != dragging || old.marks.length != marks.length || old.scheme != scheme;
}

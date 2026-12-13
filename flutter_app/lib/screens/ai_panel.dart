import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/ai.dart';
import '../app_state.dart';
import '../data/annotations.dart';
import '../services/ai_tasks.dart';
import '../services/article.dart';

enum _Task {
  highlights('Highlights', Icons.format_color_fill),
  screening('Screening', Icons.rule),
  extraction('Extraction', Icons.table_rows_outlined),
  summary('Summary', Icons.notes);

  const _Task(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// The AI tools for one paper: highlights, screening, data extraction and a summary.
class AiPanel extends StatefulWidget {
  const AiPanel({
    super.key,
    required this.app,
    required this.paperId,
    required this.title,
    required this.pdfPath,
    this.onHighlight,
    this.canNote = false,
  });

  final AppState app;
  final String paperId;
  final String title;
  final String pdfPath;

  /// Puts the passages in the PDF as highlights; returns how many were found in it. Null when the
  /// paper is not in the Mendeley library (no highlights can be saved).
  final Future<int> Function(List<AiPassage>)? onHighlight;

  /// The summary can be saved as the paper's note in Mendeley.
  final bool canNote;

  @override
  State<AiPanel> createState() => _AiPanelState();
}

class _AiPanelState extends State<AiPanel> {
  var _task = _Task.highlights;
  final _busy = <_Task>{};
  final _errors = <_Task, String>{};
  late Map<String, dynamic> _results = widget.app.aiResults.of(widget.paperId);
  final _skipped = <int>{}; // passages the person unticked
  var _added = false;
  Future<String>? _paper;

  AppState get app => widget.app;

  Future<String> _text() => _paper ??= readArticle(widget.pdfPath).then((a) {
        if (a.text.length < 200) throw const AiException('This PDF has no readable text (it may be a scan).');
        return a.text;
      });

  Future<void> _run(_Task task) async {
    setState(() {
      _busy.add(task);
      _errors.remove(task);
    });
    try {
      final client = await app.ai();
      final paper = await _text();
      final profile = app.researchProfile;
      final request = switch (task) {
        _Task.highlights => highlightRequest(profile, paper),
        _Task.screening => screeningRequest(profile, paper),
        _Task.extraction => extractionRequest(profile, paper),
        _Task.summary => summaryRequest(profile, paper),
      };
      var answer = await client.ask(request);
      if (task == _Task.extraction) answer = parseExtraction(answer, profile.fieldList);
      await app.aiResults.put(widget.paperId, task.name, answer, title: widget.title);
      if (!mounted) return;
      setState(() {
        _results = app.aiResults.of(widget.paperId);
        if (task == _Task.highlights) {
          _skipped.clear();
          _added = false;
        }
      });
    } on AiException catch (e) {
      if (mounted) setState(() => _errors[task] = e.message);
    } catch (e) {
      if (mounted) setState(() => _errors[task] = 'Something went wrong: $e');
    } finally {
      if (mounted) setState(() => _busy.remove(task));
    }
  }

  void _snack(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final profile = app.researchProfile;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Row(children: [
          const Icon(Icons.auto_awesome, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text('AI · ${app.aiProvider.label}', style: t.titleMedium)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<_Task>(
            showSelectedIcon: false,
            segments: [
              for (final v in _Task.values) ButtonSegment(value: v, icon: Icon(v.icon, size: 18), label: Text(v.label)),
            ],
            selected: {_task},
            onSelectionChanged: (v) => setState(() => _task = v.first),
          ),
        ),
      ),
      if (profile.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text('Tip: describe your research topic and questions in Settings → AI, so the AI knows what matters to you.',
              style: t.bodySmall),
        ),
      const SizedBox(height: 8),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: _body(context)),
      ),
    ]);
  }

  List<Widget> _body(BuildContext context) {
    final task = _task;
    final result = _results[task.name];
    final busy = _busy.contains(task);
    final error = _errors[task];
    final s = Theme.of(context).colorScheme;
    final start = switch (task) {
      _Task.highlights => 'Find the important passages',
      _Task.screening => 'Screen this paper',
      _Task.extraction => 'Fill in the extraction form',
      _Task.summary => 'Summarise this paper',
    };
    return [
      if (task == _Task.screening && app.researchProfile.criteria.isEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('Add your inclusion and exclusion criteria in Settings → AI first.',
              style: TextStyle(color: s.error)),
        ),
      if (busy)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Column(children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Reading the paper… this can take a minute.'),
          ]),
        )
      else
        Align(
          alignment: Alignment.centerLeft,
          child: result == null
              ? FilledButton.icon(onPressed: () => _run(task), icon: const Icon(Icons.auto_awesome), label: Text(start))
              : TextButton.icon(onPressed: () => _run(task), icon: const Icon(Icons.refresh), label: const Text('Ask again')),
        ),
      if (error != null)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text(error, style: TextStyle(color: s.error))),
      const SizedBox(height: 8),
      if (result is Map && !busy)
        ...switch (task) {
          _Task.highlights => _highlights(context, result.cast<String, dynamic>()),
          _Task.screening => _screening(context, result.cast<String, dynamic>()),
          _Task.extraction => _extraction(context, result.cast<String, dynamic>()),
          _Task.summary => _summary(context, result.cast<String, dynamic>()),
        },
    ];
  }

  List<Widget> _highlights(BuildContext context, Map<String, dynamic> result) {
    final passages = parsePassages(result);
    final t = Theme.of(context).textTheme;
    final chosen = [for (var i = 0; i < passages.length; i++) if (!_skipped.contains(i)) passages[i]];
    final add = widget.onHighlight;
    return [
      if (add != null)
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonalIcon(
            onPressed: chosen.isEmpty || _added
                ? null
                : () async {
                    final found = await add(chosen);
                    if (!mounted) return;
                    setState(() => _added = true);
                    final missing = chosen.length - found;
                    _snack('$found passage${found == 1 ? '' : 's'} highlighted'
                        '${missing > 0 ? '; $missing not found in the PDF (the AI may have changed the wording)' : ''}.');
                  },
            icon: const Icon(Icons.format_color_fill),
            label: Text(_added ? 'Highlighted' : 'Highlight ${chosen.length} in the PDF'),
          ),
        )
      else
        Text('Highlights can be saved for papers in your Mendeley library.', style: t.bodySmall),
      const SizedBox(height: 8),
      Row(children: [
        _dot(aiHighlightColor.color),
        const SizedBox(width: 6),
        Expanded(
          child: Text('AI highlights are violet, here and in Mendeley. Your own highlights never use violet.',
              style: t.labelSmall),
        ),
      ]),
      const SizedBox(height: 8),
      for (var i = 0; i < passages.length; i++)
        Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: CheckboxListTile(
            value: !_skipped.contains(i),
            onChanged: _added ? null : (on) => setState(() => on == true ? _skipped.remove(i) : _skipped.add(i)),
            controlAffinity: ListTileControlAffinity.leading,
            secondary: _dot(passages[i].kind.colour.color),
            title: Text('“${passages[i].quote}”', style: t.bodyMedium),
            subtitle: Text('${passages[i].kind.label} · ${passages[i].why}', style: t.bodySmall),
          ),
        ),
    ];
  }

  Widget _dot(Color c) => Container(
        width: 14,
        height: 14,
        decoration: BoxDecoration(color: c, shape: BoxShape.circle, border: Border.all(color: Colors.black26)),
      );

  List<Widget> _screening(BuildContext context, Map<String, dynamic> r) {
    final t = Theme.of(context).textTheme;
    final decision = '${r['decision']}';
    final (colour, label) = switch (decision) {
      'include' => (Colors.green.shade700, 'Include'),
      'exclude' => (Colors.red.shade700, 'Exclude'),
      _ => (Colors.orange.shade800, 'Unclear'),
    };
    return [
      Row(children: [
        Chip(
          label: Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
          backgroundColor: colour,
          side: BorderSide.none,
        ),
        const SizedBox(width: 8),
        Text('suggested by the AI: the decision is yours', style: t.bodySmall),
      ]),
      const SizedBox(height: 4),
      Text('${r['reason'] ?? ''}', style: t.bodyMedium),
      const SizedBox(height: 12),
      for (final c in (r['criteria'] as List?) ?? const [])
        if (c is Map)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(switch (c['met']) {
              'yes' => Icons.check_circle_outline,
              'no' => Icons.cancel_outlined,
              _ => Icons.help_outline,
            }),
            title: Text('${c['criterion']}'),
            subtitle: Text('${c['evidence']}'),
          ),
    ];
  }

  List<Widget> _extraction(BuildContext context, Map<String, dynamic> r) {
    final t = Theme.of(context).textTheme;
    final text = [for (final e in r.entries) '${e.key}: ${e.value}'].join('\n');
    return [
      for (final e in r.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(e.key, style: t.labelLarge),
            SelectableText('${e.value}'.isEmpty ? '—' : '${e.value}', style: t.bodyMedium),
          ]),
        ),
      Wrap(spacing: 8, children: [
        TextButton.icon(
          icon: const Icon(Icons.copy),
          label: const Text('Copy'),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: text));
            _snack('Copied.');
          },
        ),
      ]),
      Text('All papers you extract can be exported as one table in Settings → AI.', style: t.bodySmall),
    ];
  }

  List<Widget> _summary(BuildContext context, Map<String, dynamic> r) {
    final note = summaryNote(r);
    return [
      SelectableText(note.replaceFirst('AI summary\n\n', ''), style: Theme.of(context).textTheme.bodyMedium),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        if (widget.canNote)
          FilledButton.tonalIcon(
            icon: const Icon(Icons.sticky_note_2_outlined),
            label: const Text('Add to the paper’s note'),
            onPressed: () {
              final existing =
                  app.annotations(widget.paperId).where((a) => a.type == AnnotationType.note).firstOrNull;
              if (existing == null) {
                app.addAnnotation({'type': 'note', 'document_id': widget.paperId, 'text': note});
              } else {
                app.updateAnnotation(existing.id, {'text': '${existing.text.trim()}\n\n$note'});
              }
              _snack('Added to the paper’s note.');
            },
          ),
        TextButton.icon(
          icon: const Icon(Icons.copy),
          label: const Text('Copy'),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: note));
            _snack('Copied.');
          },
        ),
      ]),
    ];
  }
}

/// Opens the AI tools for a paper as a sheet.
Future<void> showAiPanel(BuildContext context, AiPanel panel) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true, // never under the status bar
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 760),
      // a messenger of its own, so messages show above the sheet
      builder: (context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.85,
        child: ScaffoldMessenger(child: Scaffold(backgroundColor: Colors.transparent, body: panel)),
      ),
    );

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../app_state.dart';
import '../data/research_db.dart';
import '../services/search_report.dart';

/// Every Scopus search with its query, filters and counts: the record for the methods chapter.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, required this.app});

  final AppState app;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  var _withArticles = true;
  var _exporting = false;

  AppState get app => widget.app;

  String _stamp() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year}-${two(n.month)}-${two(n.day)} ${two(n.hour)}${two(n.minute)}';
  }

  /// Writes the file into the app's documents and opens the share sheet (save to Files, mail,
  /// GoodNotes …); on computers the file is also opened.
  Future<void> _export(BuildContext anchor, {required bool pdf}) async {
    final box = anchor.findRenderObject() as RenderBox?;
    final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    setState(() => _exporting = true);
    try {
      final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'Search logs'))
        ..createSync(recursive: true);
      final file = File(p.join(dir.path, 'Search log ${_stamp()}.${pdf ? 'pdf' : 'csv'}'));
      if (pdf) {
        await file.writeAsBytes(await searchLogPdf(app.research.searches(),
            saved: _withArticles ? app.research.saved() : null));
      } else {
        await file.writeAsString(app.research.searchesCsv(), encoding: utf8);
      }
      await SharePlus.instance.share(ShareParams(
        files: [XFile(file.path, mimeType: pdf ? 'application/pdf' : 'text/csv')],
        sharePositionOrigin: origin,
      ));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final searches = app.research.searches();
          final t = Theme.of(context).textTheme;
          return Scaffold(
            appBar: AppBar(title: const Text('History'), toolbarHeight: 64),
            body: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: [
                Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Builder(
                    builder: (b) => FilledButton.icon(
                      onPressed: _exporting || searches.isEmpty ? null : () => _export(b, pdf: true),
                      icon: const Icon(Icons.picture_as_pdf),
                      label: const Text('Export search log (PDF)'),
                    ),
                  ),
                  Builder(
                    builder: (b) => OutlinedButton.icon(
                      onPressed: _exporting || searches.isEmpty ? null : () => _export(b, pdf: false),
                      icon: const Icon(Icons.table_chart_outlined),
                      label: const Text('CSV'),
                    ),
                  ),
                  FilterChip(
                    label: const Text('Include saved articles'),
                    selected: _withArticles,
                    onSelected: (v) => setState(() => _withArticles = v),
                  ),
                ]),
                const SizedBox(height: 14),
                Text(
                    searches.isEmpty
                        ? 'No searches yet. Every Scopus search is logged here, for the method chapter.'
                        : '${searches.length} searches, newest first. Export them as the search log for your thesis.',
                    style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 12),
                for (final s in searches) _tile(s, t),
              ],
            ),
          );
        },
      );

  Widget _tile(SearchLog s, TextTheme t) {
    final d = s.at;
    String two(int v) => v.toString().padLeft(2, '0');
    final sc = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        title: Text(s.keywords, style: t.titleSmall?.copyWith(fontSize: 15, fontWeight: FontWeight.w700)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 4),
          Text('${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)} · '
              '${s.total} in Scopus · ${s.fetched} fetched · ${s.kept} after filters'),
          Text(s.filtersText),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: sc.surfaceContainerLow, borderRadius: BorderRadius.circular(8)),
            child: SelectableText(s.query, style: t.bodySmall?.copyWith(fontFamily: 'monospace', color: sc.onSurfaceVariant)),
          ),
        ]),
        trailing: IconButton(
          tooltip: 'Delete',
          icon: const Icon(Icons.delete_outline),
          onPressed: () {
            app.research.deleteSearch(s.id);
            app.savedChanged();
          },
        ),
      ),
    );
  }
}

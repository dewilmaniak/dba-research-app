import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/mendeley_errors.dart';
import '../app_state.dart';
import '../data/library_db.dart';
import 'reader_screen.dart';

/// Details of one paper: abstract, tags, DOI and its PDFs.
class PaperScreen extends StatefulWidget {
  const PaperScreen({super.key, required this.app, required this.paper});

  final AppState app;
  final Paper paper;

  @override
  State<PaperScreen> createState() => _PaperScreenState();
}

class _PaperScreenState extends State<PaperScreen> {
  String? _downloading;

  Future<void> _open(MendeleyFile f) async {
    setState(() => _downloading = f.id);
    try {
      final file = await widget.app.library.ensurePdf(widget.app.client, f);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(title: widget.paper.title, path: file.path),
      ));
    } on MendeleyException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _downloading = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.paper;
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Paper')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          SelectableText(p.title, style: t.headlineSmall),
          const SizedBox(height: 8),
          Text([p.authorsShort, if (p.year != null) '${p.year}'].where((s) => s.isNotEmpty).join(' · '), style: t.bodyLarge),
          if (p.source != null) Text(p.source!, style: t.bodyLarge?.copyWith(fontStyle: FontStyle.italic)),
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (i, f) in p.files.indexed)
              FilledButton.icon(
                onPressed: _downloading == null ? () => _open(f) : null,
                icon: _downloading == f.id
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.menu_book),
                label: Text(_downloading == f.id ? 'Downloading…' : (p.files.length > 1 ? 'Read PDF ${i + 1}' : 'Read PDF')),
              ),
            if (p.files.isEmpty) const Chip(label: Text('No PDF in Mendeley')),
            if (p.doi != null)
              OutlinedButton.icon(
                onPressed: () => launchUrl(Uri.parse('https://doi.org/${p.doi}'), mode: LaunchMode.externalApplication),
                icon: const Icon(Icons.open_in_new),
                label: Text('DOI ${p.doi}'),
              ),
          ]),
          if (p.tags.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(spacing: 6, runSpacing: 6, children: [for (final tag in p.tags) Chip(label: Text(tag))]),
          ],
          const SizedBox(height: 20),
          Text('Abstract', style: t.titleMedium),
          const SizedBox(height: 6),
          SelectableText(p.abstract?.trim().isNotEmpty == true ? p.abstract! : 'No abstract in Mendeley.',
              style: t.bodyLarge?.copyWith(height: 1.5)),
        ],
      ),
    );
  }
}

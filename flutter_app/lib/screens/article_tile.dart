import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/scopus.dart';
import '../theme.dart';

/// One article (a Scopus search result or a paper from OpenAlex) with its journal ratings and the
/// actions: save to the shortlist, add to Mendeley, open it at the DOI, Scopus, Scholar or the library.
class ArticleTile extends StatelessWidget {
  const ArticleTile({
    super.key,
    required this.article,
    required this.libraryUrl,
    required this.inLibrary,
    required this.adding,
    required this.onAdd,
    required this.saved,
    required this.onSave,
    this.onExplore,
  });

  final Article article;
  final String? libraryUrl;
  final bool inLibrary;
  final bool adding;
  final VoidCallback onAdd;
  final bool saved;
  final VoidCallback onSave;

  /// Shows this article's own references and citing papers (in the sources panel).
  final VoidCallback? onExplore;

  @override
  Widget build(BuildContext context) {
    final a = article;
    final t = Theme.of(context).textTheme;
    void open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    Widget link(String label, String url) => TextButton(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
          onPressed: () => open(url),
          child: Text(label),
        );
    final sc = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.title, style: t.titleSmall?.copyWith(fontSize: 15, height: 1.3, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(
                  [
                    if (a.authors.isNotEmpty) '${a.authors.first} et al.',
                    if (a.year != null) '${a.year}',
                  ].join(' · '),
                  style: t.bodySmall?.copyWith(color: sc.onSurfaceVariant),
                ),
              ]),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: saved ? 'Saved' : 'Save to the shortlist',
              onPressed: saved ? null : onSave,
              icon: Icon(saved ? Icons.bookmark_rounded : Icons.bookmark_add_outlined,
                  color: saved ? sc.primary : null),
            ),
            inLibrary
                ? Padding(
                    padding: const EdgeInsets.only(top: 8, right: 6),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.check_circle_rounded, size: 18, color: sc.primary),
                      const SizedBox(width: 4),
                      Text('In Mendeley', style: t.labelMedium?.copyWith(color: sc.primary)),
                    ]),
                  )
                : OutlinedButton.icon(
                    onPressed: adding ? null : onAdd,
                    icon: adding
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Mendeley'),
                  ),
          ]),
          if (a.abstract != null) AbstractText(a.abstract!),
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (a.ajg != null) RatingBadge('AJG ${a.ajg}', top: isTopRating(ajg: a.ajg)),
            if (a.vhb != null) RatingBadge('VHB ${a.vhb}', top: isTopRating(vhb: a.vhb)),
            if (a.openAccess) const RatingBadge('Open access'),
            if (a.journal != null)
              Text(a.journal!, style: t.bodySmall?.copyWith(color: sc.onSurfaceVariant, fontStyle: FontStyle.italic)),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 2, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (a.inScopus)
              Tooltip(
                message: 'Show the citing articles in Scopus',
                child: TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
                  onPressed: () => open(a.citedByUrl),
                  icon: const Icon(Icons.format_quote_rounded, size: 16),
                  label: Text('Cited ${a.citedBy}'),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text('Cited ${a.citedBy}', style: t.labelMedium?.copyWith(color: sc.onSurfaceVariant)),
              ),
            if (onExplore != null)
              Tooltip(
                message: 'Show the references of this paper and the papers citing it',
                child: TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
                  onPressed: onExplore,
                  icon: const Icon(Icons.account_tree_outlined, size: 16),
                  label: const Text('Its sources'),
                ),
              ),
            if (a.citescore != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text('CiteScore ${a.citescore}', style: t.labelMedium?.copyWith(color: sc.onSurfaceVariant)),
              ),
            if (a.doi != null) link('DOI', 'https://doi.org/${a.doi}'),
            if (a.inScopus) link('Scopus', a.scopusUrl),
            link('Google Scholar', a.scholarUrl),
            if (libraryUrl != null) link('Library', libraryUrl!),
          ]),
        ]),
      ),
    );
  }
}

/// An abstract, three lines until tapped.
class AbstractText extends StatefulWidget {
  const AbstractText(this.text, {super.key});
  final String text;

  @override
  State<AbstractText> createState() => _AbstractTextState();
}

class _AbstractTextState extends State<AbstractText> {
  var _open = false;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final sc = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8, right: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => setState(() => _open = !_open),
        child: Tooltip(
          message: _open ? 'Show less' : 'Show the whole abstract',
          waitDuration: const Duration(milliseconds: 600),
          child: Text(
            widget.text,
            maxLines: _open ? null : 3,
            overflow: _open ? TextOverflow.visible : TextOverflow.ellipsis,
            style: t.bodySmall?.copyWith(height: 1.45, color: sc.onSurface.withValues(alpha: 0.85)),
          ),
        ),
      ),
    );
  }
}

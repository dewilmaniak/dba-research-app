import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../api/mendeley_client.dart' show isPdf;
import '../data/research_db.dart';

/// On computers: finds PDFs the person downloaded by hand (for example from the Warwick library)
/// in the Downloads folder and tells which awaited article each one is. Nothing is downloaded
/// automatically; the library's terms do not allow that.
bool get canWatchDownloads => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

Future<List<(SavedArticle, File)>> findDownloadedPdfs(List<SavedArticle> awaiting) async {
  if (awaiting.isEmpty) return const [];
  final since = awaiting.map((a) => a.awaitingSince ?? a.addedAt).reduce((a, b) => a.isBefore(b) ? a : b);
  return findDownloadedFor(awaiting, since: since, title: (a) => a.title, doi: (a) => a.doi);
}

/// PDFs in Downloads changed after [since] (less a minute), each matched to one of [wanted] by
/// DOI or title (see [matchByText]); a file in [skip] is not looked at again.
Future<List<(T, File)>> findDownloadedFor<T>(List<T> wanted,
    {required DateTime since,
    required String Function(T) title,
    required String? Function(T) doi,
    Set<String> skip = const {}}) async {
  if (wanted.isEmpty || !canWatchDownloads) return const [];
  final dir = await getDownloadsDirectory();
  if (dir == null || !dir.existsSync()) return const [];
  final from = since.subtract(const Duration(minutes: 1));
  final candidates = dir
      .listSync()
      .whereType<File>()
      .where((f) =>
          f.path.toLowerCase().endsWith('.pdf') && !skip.contains(f.path) && f.lastModifiedSync().isAfter(from))
      .toList()
    ..sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
  final remaining = [...wanted];
  final found = <(T, File)>[];
  for (final f in candidates) {
    if (remaining.isEmpty) break;
    final bytes = await f.readAsBytes();
    if (!isPdf(bytes)) continue;
    final match = matchByText(await _firstPagesText(f.path), f.uri.pathSegments.last, remaining,
        title: title, doi: doi);
    if (match != null) {
      found.add((match, f));
      remaining.remove(match);
    }
  }
  return found;
}

Future<String> _firstPagesText(String path) async {
  try {
    final doc = await PdfDocument.openFile(path);
    try {
      final buf = StringBuffer();
      for (final page in doc.pages.take(2)) {
        buf.writeln((await page.loadText())?.fullText ?? '');
      }
      return buf.toString();
    } finally {
      await doc.dispose();
    }
  } catch (_) {
    return ''; // broken PDFs simply do not match
  }
}

String _norm(String t) => t.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), ' ').trim();

/// DOI in the text first, then the start of the title, then the DOI in the file name.
SavedArticle? matchArticle(String text, String fileName, List<SavedArticle> candidates) =>
    matchByText(text, fileName, candidates, title: (a) => a.title, doi: (a) => a.doi);

/// Which of [candidates] a PDF is: its DOI in the text first, then the start of its title, then
/// the DOI in the file name.
T? matchByText<T>(String text, String fileName, List<T> candidates,
    {required String Function(T) title, required String? Function(T) doi}) {
  final low = text.toLowerCase();
  for (final a in candidates) {
    final d = doi(a);
    if (d != null && d.isNotEmpty && low.contains(d.toLowerCase())) return a;
  }
  final ntext = _norm(text);
  for (final a in candidates) {
    final t = _norm(title(a));
    if (t.length > 20 && ntext.contains(t.substring(0, t.length < 60 ? t.length : 60))) return a;
  }
  final name = _norm(fileName);
  for (final a in candidates) {
    final d = doi(a);
    final suffix = d == null ? '' : _norm(d.split('/').skip(1).join('/'));
    if (suffix.isNotEmpty && name.contains(suffix)) return a;
  }
  return null;
}

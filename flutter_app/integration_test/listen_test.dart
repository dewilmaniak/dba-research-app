import 'dart:io';

import 'package:dba_research/screens/reader_screen.dart';
import 'package:dba_research/services/article.dart';
import 'package:dba_research/services/speaker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

// ignore_for_file: avoid_print

/// Real PDFs on this device (the Mendeley PDFs kept offline, and a listen-test folder): their text,
/// chapters, and how many of the read sentences can be marked in the PDF. Skipped without PDFs.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('chapters and marks in real PDFs', (tester) async {
    await pdfrxFlutterInitialize();
    final base = (await getApplicationSupportDirectory()).path;
    final pdfs = [
      for (final d in ['listen-test', 'mendeley-files'])
        if (Directory('$base/$d').existsSync())
          ...Directory('$base/$d').listSync().whereType<File>().where((f) => f.path.endsWith('.pdf')),
    ].take(10);
    for (final f in pdfs) {
      await tester.runAsync(() async {
        final article = await readArticle(f.path);
        if (article.text.length < 2000) return; // a scan
        final (pieces, chapters, paragraphs) = Speaker.piecesOf(article.text, article.chapters, article.paragraphs);
        final doc = await PdfDocument.openFile(f.path);
        final pages = [for (final p in doc.pages) await p.loadText()]
            .map((t) => PageWords(t?.fullText ?? '', t?.charRects ?? const []))
            .toList();
        await doc.dispose();
        var found = 0;
        for (final piece in pieces) {
          for (var n = 0; n < pages.length; n++) {
            if (findSentence(piece, pages[n], n + 1 < pages.length ? pages[n + 1] : null) != null) {
              found++;
              break;
            }
          }
        }
        print('${f.uri.pathSegments.last.substring(0, 12)}: ${pages.length} pages, ${pieces.length} sentences, '
            '${(100 * found / pieces.length).round()}% marked, ${paragraphs.length} paragraphs '
            '(about ${article.text.length ~/ paragraphs.length} letters each), chapters: ${chapters.map((c) => c.title).join(' | ')}');
        for (final o in article.paragraphs.take(6)) {
          print('   ¶ ${article.text.substring(o, (o + 70).clamp(0, article.text.length))}');
        }
        expect(found / pieces.length, greaterThan(0.8));
      });
    }
  });
}

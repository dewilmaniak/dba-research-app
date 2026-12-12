import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dba_research/data/annotations.dart';
import 'package:dba_research/screens/reader_screen.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdfrx/pdfrx.dart';

// ignore_for_file: avoid_print

/// A PDF whose pages put the word "Hello" at x = 100, y = 500 of the page's own coordinates, on a
/// plain page, a cropped page, a page whose origin is not at its corner and rotated pages.
Uint8List testPdf() {
  final pages = <String>[
    '/MediaBox [0 0 612 792]',
    '/MediaBox [0 0 612 792] /CropBox [50 60 562 732]',
    '/MediaBox [-30 -40 582 752]',
    '/MediaBox [0 0 612 792] /Rotate 90',
    '/MediaBox [0 0 612 792] /CropBox [50 60 562 732] /Rotate 270',
  ];
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [${[for (var i = 0; i < pages.length; i++) '${4 + i * 2} 0 R'].join(' ')}] /Count ${pages.length} >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  const stream = 'BT /F1 20 Tf 100 500 Td (Hello) Tj ET';
  for (final box in pages) {
    final n = objects.length + 1;
    objects.add('<< /Type /Page /Parent 2 0 R $box /Resources << /Font << /F1 3 0 R >> >> /Contents ${n + 1} 0 R >>');
    objects.add('<< /Length ${stream.length} >>\nstream\n$stream\nendstream');
  }
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (final (i, o) in objects.indexed) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n$o\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    out.write('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(latin1.encode(out.toString()));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('highlight positions match the page coordinates Mendeley stores', (tester) async {
    await pdfrxFlutterInitialize();
    final file = File('${Directory.systemTemp.path}/dba-geometry-test.pdf')..writeAsBytesSync(testPdf());
    await tester.runAsync(() async {
      final doc = await PdfDocument.openFile(file.path);
      for (final page in doc.pages) {
        final text = await page.loadText();
        final origin = pageOrigin(page);
        final h = text!.charRects[text.fullText.indexOf('H')];
        // the H stands on the baseline at x = 100 (plus a little side bearing), y = 500
        final box = origin.toMendeley(page.pageNumber, h.left, h.top, h.right, h.bottom);
        print('page ${page.pageNumber}: origin (${origin.x}, ${origin.y}) rotation ${page.rotation.name} '
            '→ H at (${box.left.toStringAsFixed(1)}, ${box.bottom.toStringAsFixed(1)})');
        expect(box.left, closeTo(101.5, 2), reason: 'page ${page.pageNumber} x');
        expect(box.bottom, closeTo(500, 1), reason: 'page ${page.pageNumber} y');

        // a tap on the drawn highlight lands on it again: page → screen → page
        final (l, t, r, b) = origin.fromMendeley(box);
        final drawn = PdfRect(l, t, r, b).toRectInDocument(page: page, pageRect: const Rect.fromLTWH(10, 20, 600, 800));
        final tapped = (drawn.center - const Offset(10, 20)).toPdfPoint(page: page, scaledPageSize: const Size(600, 800));
        final back = origin.toMendeley(page.pageNumber, tapped.x, tapped.y, tapped.x, tapped.y);
        expect(back.left, closeTo((box.left + box.right) / 2, 0.5));
        expect(back.top, closeTo((box.top + box.bottom) / 2, 0.5));
      }
      await doc.dispose();
    });
    file.deleteSync();
    expect(const PageOrigin(1, 2).x, 1);
  });
}

import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../data/research_db.dart';

const _purple = PdfColor.fromInt(0xFF5B2A86);
const _light = PdfColor.fromInt(0xFFF3EEF8);
const _grey = PdfColor.fromInt(0xFF6B7380);

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String _date(DateTime d) => '${d.day.toString().padLeft(2, '0')} ${_months[d.month - 1]} ${d.year}';
String _time(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
String _n(int v) => v.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

/// "Literature search log": every search with query, filters and counts, and the saved articles
/// (landscape A4, as the desktop app made it), for the DBA methods chapter.
Future<Uint8List> searchLogPdf(List<SearchLog> searches, {List<SavedArticle>? saved}) async {
  final doc = pw.Document(title: 'Literature search log', author: 'DBA Companion');
  final cell = const pw.TextStyle(fontSize: 8.5);
  final bold = pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold);
  final mono = pw.TextStyle(fontSize: 7, color: _grey, font: pw.Font.courier());
  final head = pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white);

  final sorted = [...searches]..sort((a, b) => a.at.compareTo(b.at));
  final span = sorted.isEmpty
      ? 'no searches yet'
      : (_date(sorted.first.at) == _date(sorted.last.at)
          ? _date(sorted.first.at)
          : '${_date(sorted.first.at)} – ${_date(sorted.last.at)}');
  final now = DateTime.now();

  pw.Widget table(List<String> headers, List<List<pw.Widget>> rows, Map<int, pw.TableColumnWidth> widths) => pw.Table(
        columnWidths: widths,
        border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: PdfColor.fromInt(0xFFE3E6EB), width: 0.25)),
        children: [
          pw.TableRow(
            decoration: const pw.BoxDecoration(color: _purple),
            repeat: true,
            children: [for (final h in headers) pw.Padding(padding: const pw.EdgeInsets.all(5), child: pw.Text(h, style: head))],
          ),
          for (final (i, r) in rows.indexed)
            pw.TableRow(
              decoration: i.isOdd ? const pw.BoxDecoration(color: _light) : null,
              verticalAlignment: pw.TableCellVerticalAlignment.top,
              children: [for (final c in r) pw.Padding(padding: const pw.EdgeInsets.all(5), child: c)],
            ),
        ],
      );

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape.copyWith(
        marginLeft: 15 * PdfPageFormat.mm, marginRight: 15 * PdfPageFormat.mm, marginTop: 14 * PdfPageFormat.mm, marginBottom: 16 * PdfPageFormat.mm),
    footer: (ctx) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
      pw.Text('DBA Companion · search log', style: const pw.TextStyle(fontSize: 7.5, color: _grey)),
      pw.Text('Page ${ctx.pageNumber}', style: const pw.TextStyle(fontSize: 7.5, color: _grey)),
    ]),
    build: (ctx) => [
      pw.Text('Literature search log', style: pw.TextStyle(fontSize: 20, color: _purple, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 2),
      pw.Text('Database: Scopus (Elsevier) · ${searches.length} searches · $span · exported ${_date(now)}, ${_time(now)}',
          style: const pw.TextStyle(fontSize: 9, color: _grey)),
      pw.SizedBox(height: 16),
      table(
        ['#', 'Date', 'Search terms and Scopus query', 'Filters', 'In Scopus', 'After filters'],
        [
          for (final (i, s) in sorted.indexed)
            [
              pw.Text('${i + 1}', style: cell),
              pw.Text('${_date(s.at)}\n${_time(s.at)}', style: cell),
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(s.keywords, style: bold),
                pw.Text(s.query, style: mono),
              ]),
              pw.Text(s.filtersText, style: cell),
              pw.Text(_n(s.total), style: cell),
              pw.Text(_n(s.kept), style: cell),
            ],
        ],
        const {
          0: pw.FixedColumnWidth(28),
          1: pw.FixedColumnWidth(68),
          2: pw.FlexColumnWidth(5),
          3: pw.FlexColumnWidth(3),
          4: pw.FixedColumnWidth(60),
          5: pw.FixedColumnWidth(60),
        },
      ),
      if (saved != null && saved.isNotEmpty) ...[
        pw.SizedBox(height: 14),
        pw.Text('Saved articles (${saved.length})', style: pw.TextStyle(fontSize: 13, color: _purple, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 6),
        table(
          ['Article', 'Journal', 'AJG', 'VHB', 'Year', 'Cited'],
          [
            for (final a in saved)
              [
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  pw.Text(a.title, style: bold),
                  pw.Text('${a.authors.join('; ')}${a.doi != null ? ' · doi:${a.doi}' : ''}', style: mono),
                ]),
                pw.Text(a.journal ?? '', style: cell),
                pw.Text(a.ajg ?? '–', style: cell),
                pw.Text(a.vhb ?? '–', style: cell),
                pw.Text('${a.year ?? ''}', style: cell),
                pw.Text('${a.citedBy}', style: cell),
              ],
          ],
          const {
            0: pw.FlexColumnWidth(6),
            1: pw.FlexColumnWidth(3),
            2: pw.FixedColumnWidth(36),
            3: pw.FixedColumnWidth(36),
            4: pw.FixedColumnWidth(36),
            5: pw.FixedColumnWidth(40),
          },
        ),
      ],
    ],
  ));
  return doc.save();
}

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Journal rankings (ABS/AJG and VHB-JOURQUAL) from CSV files the person imports.
///
/// Columns are found loosely: a title column ("Journal Title", "Title", "Zeitschrift" …), an
/// optional ISSN column and a rating column ("AJG 2024", "ABS", "Rating", "VHB" …). When several
/// rating columns exist, the right-most (newest edition) counts.
const ajgOrder = ['4*', '4', '3', '2', '1'];
const vhbOrder = ['A+', 'A', 'B', 'C', 'D'];

enum RankingKind { ajg, vhb }

const _titleKeys = ['journal title', 'journal name', 'title', 'journal', 'zeitschrift', 'name'];
const _issnKeys = ['issn', 'print issn', 'pissn', 'eissn', 'e-issn', 'online issn', 'issn online'];
const _ratingKeys = ['ajg', 'abs', 'rating', 'vhb', 'ranking', 'kategorie', 'grade', 'rank'];

/// One 1–5 scale across both lists, so "4+" means AJG 4 / VHB A or better.
const _ajgLevel = {'4*': 5, '4': 4, '3': 3, '2': 2, '1': 1};
const _vhbLevel = {'A+': 5, 'A': 4, 'B': 3, 'C': 2, 'D': 1};
const levelLabel = {0: 'Any', 1: '1+', 2: '2+', 3: '3+', 4: '4+', 5: '4*'};
const levelMeaning = {
  1: 'AJG 1 / VHB D',
  2: 'AJG 2 / VHB C',
  3: 'AJG 3 / VHB B',
  4: 'AJG 4 / VHB A',
  5: 'AJG 4* / VHB A+',
};

enum QualitySource { either, ajg, vhb }

/// 0 = not ranked; otherwise 1..5, the best of the lists allowed by [source].
int qualityLevel(String? ajg, String? vhb, [QualitySource source = QualitySource.either]) {
  final a = source != QualitySource.vhb ? (_ajgLevel[ajg] ?? 0) : 0;
  final v = source != QualitySource.ajg ? (_vhbLevel[vhb] ?? 0) : 0;
  return a > v ? a : v;
}

String normTitle(String t) => t
    .toLowerCase()
    .replaceAll('&', ' and ')
    .replaceFirst(RegExp(r'^\s*the\s+'), '')
    .replaceAll(RegExp(r'[^a-z0-9 ]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

String? normIssn(String v) {
  final s = v.replaceAll(RegExp(r'[^0-9Xx]'), '').toUpperCase();
  return s.length == 8 ? '${s.substring(0, 4)}-${s.substring(4)}' : null;
}

String? normRating(String v, RankingKind kind) {
  final s = v.trim().toUpperCase().replaceAll(' ', '');
  if (s.isEmpty) return null;
  if (kind == RankingKind.ajg) {
    final a = s.replaceAll('STAR', '*');
    return ajgOrder.contains(a) ? a : null;
  }
  return vhbOrder.contains(s) ? s : null;
}

class RankingList {
  final byIssn = <String, String>{};
  final byTitle = <String, String>{};

  int get journals => byTitle.length;

  String? lookup(List<String?> issns, String? title) {
    for (final i in issns) {
      final n = i == null ? null : normIssn(i);
      if (n != null && byIssn.containsKey(n)) return byIssn[n];
    }
    return title == null ? null : byTitle[normTitle(title)];
  }
}

/// Text of a CSV file in UTF-8 (with or without BOM), or Windows-1252 / Latin-1 as Excel writes it.
String decodeCsv(List<int> bytes) {
  try {
    final s = utf8.decode(bytes);
    return s.startsWith('﻿') ? s.substring(1) : s;
  } on FormatException {
    return latin1.decode(bytes); // Windows-1252 differs only in rarely used punctuation
  }
}

/// Rows of a CSV text; the delimiter (comma, semicolon or tab) is guessed from the first lines.
List<List<String>> parseCsv(String text) {
  final sample = text.split('\n').take(20).join('\n');
  final delim = [',', ';', '\t'].reduce((a, b) => sample.split(a).length >= sample.split(b).length ? a : b);
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        field.write(c);
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == delim) {
      row.add(field.toString());
      field.clear();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(field.toString());
      field.clear();
      rows.add(row);
      row = <String>[];
    } else {
      field.write(c);
    }
  }
  if (field.isNotEmpty || row.isNotEmpty) {
    row.add(field.toString());
    rows.add(row);
  }
  return rows;
}

List<int> _pick(List<String> header, List<String> keys) {
  final low = [for (final h in header) h.trim().toLowerCase()];
  final hits = <int>[];
  for (final k in keys) {
    for (var i = 0; i < low.length; i++) {
      if (low[i].startsWith(k) && !hits.contains(i)) hits.add(i);
    }
  }
  return hits;
}

RankingList loadRankingCsv(String text, RankingKind kind, {String name = 'file'}) {
  final rl = RankingList();
  final rows = parseCsv(text);
  if (rows.isEmpty) return rl;
  var headerIdx = 0;
  for (var i = 0; i < rows.length && i < 20; i++) {
    if (_pick(rows[i], _titleKeys).isNotEmpty && _pick(rows[i], _ratingKeys).isNotEmpty) {
      headerIdx = i;
      break;
    }
  }
  final header = rows[headerIdx];
  final titleCols = _pick(header, _titleKeys);
  final issnCols = _pick(header, _issnKeys);
  final ratingCols = _pick(header, _ratingKeys).where((c) => !titleCols.contains(c) && !issnCols.contains(c)).toList();
  if (titleCols.isEmpty || ratingCols.isEmpty) {
    throw FormatException('$name: no journal title and rating columns found.');
  }
  final rc = ratingCols.reduce((a, b) => a > b ? a : b); // newest edition is right-most
  final tc = titleCols.first;
  for (final row in rows.skip(headerIdx + 1)) {
    if (row.length <= (tc > rc ? tc : rc)) continue;
    final rating = normRating(row[rc], kind);
    if (rating == null) continue;
    rl.byTitle[normTitle(row[tc])] = rating;
    for (final ic in issnCols) {
      if (ic >= row.length) continue;
      for (final part in row[ic].split(RegExp(r'[,/;\s]+'))) {
        final issn = normIssn(part);
        if (issn != null) rl.byIssn[issn] = rating;
      }
    }
  }
  return rl;
}

/// Both lists, kept as the imported CSV files in the app's folder so they survive restarts.
class Rankings {
  Rankings(this.folder);

  final String folder;
  var ajg = RankingList();
  var vhb = RankingList();
  final errors = <String>[];

  bool get loaded => ajg.journals + vhb.journals > 0;

  Future<void> load() async {
    ajg = RankingList();
    vhb = RankingList();
    errors.clear();
    final dir = Directory(folder);
    if (!dir.existsSync()) return;
    for (final f in dir.listSync().whereType<File>().where((f) => f.path.toLowerCase().endsWith('.csv'))) {
      final kind = p.basename(f.path).startsWith('vhb') ? RankingKind.vhb : RankingKind.ajg;
      try {
        final rl = loadRankingCsv(decodeCsv(await f.readAsBytes()), kind, name: p.basename(f.path));
        final target = kind == RankingKind.vhb ? vhb : ajg;
        target.byIssn.addAll(rl.byIssn);
        target.byTitle.addAll(rl.byTitle);
      } on FormatException catch (e) {
        errors.add(e.message);
      }
    }
  }

  /// Puts preloaded lists in place for kinds the user has not imported yet. Returns the kinds added.
  Future<List<RankingKind>> seed(Map<RankingKind, List<int>> lists) async {
    final dir = Directory(folder)..createSync(recursive: true);
    final have = dir.listSync().whereType<File>().map((f) => p.basename(f.path)).toList();
    final added = <RankingKind>[];
    for (final MapEntry(key: kind, value: bytes) in lists.entries) {
      if (have.any((n) => n.startsWith(kind.name))) continue;
      await File(p.join(folder, '${kind.name}.csv')).writeAsBytes(bytes);
      added.add(kind);
    }
    if (added.isNotEmpty) await load();
    return added;
  }

  /// Checks and stores an imported list; replaces the earlier list of the same kind.
  Future<int> import(List<int> bytes, RankingKind kind, String fileName) async {
    final rl = loadRankingCsv(decodeCsv(bytes), kind, name: fileName); // throws if unusable
    final dir = Directory(folder)..createSync(recursive: true);
    for (final f in dir.listSync().whereType<File>()) {
      if (p.basename(f.path).startsWith(kind.name)) f.deleteSync();
    }
    await File(p.join(folder, '${kind.name}.csv')).writeAsBytes(bytes);
    await load();
    return rl.journals;
  }

  /// In the demo, only the few sample ratings below are used, so it looks the same for everyone.
  bool sampleOnly = false;

  bool get available => sampleOnly || loaded;

  ({String? ajg, String? vhb}) rate({String? issn, String? eissn, String? journal}) {
    final (a, v) = sampleOnly ? (_sampleAjg, _sampleVhb) : (ajg, vhb);
    return (ajg: a.lookup([issn, eissn], journal), vhb: v.lookup([issn, eissn], journal));
  }
}

/// Ratings of the journals in the demo only; the app ships no ranking lists (users import their own).
final _sampleAjg = _sample({
  '0001-8392': ('Administrative Science Quarterly', '4*'),
  '0066-4308': ('Annual Review of Psychology', '4'),
  '0021-9010': ('Journal of Applied Psychology', '4*'),
  '0148-2963': ('Journal of Business Research', '3'),
  '0149-2063': ('Journal of Management', '4*'),
  '0963-8687': ('Journal of Strategic Information Systems', '4'),
  '0024-6301': ('Long Range Planning', '4'),
  '0143-2095': ('Strategic Management Journal', '4*'),
});
final _sampleVhb = _sample({
  '0001-8392': ('Administrative Science Quarterly', 'A+'),
  '0021-9010': ('Journal of Applied Psychology', 'A'),
  '0148-2963': ('Journal of Business Research', 'B'),
  '0149-2063': ('Journal of Management', 'A'),
  '0963-8687': ('Journal of Strategic Information Systems', 'A'),
  '0024-6301': ('Long Range Planning', 'B'),
  '0143-2095': ('Strategic Management Journal', 'A+'),
});

RankingList _sample(Map<String, (String, String)> rows) {
  final rl = RankingList();
  for (final MapEntry(key: issn, value: (title, rating)) in rows.entries) {
    rl.byIssn[normIssn(issn)!] = rating;
    rl.byTitle[normTitle(title)] = rating;
  }
  return rl;
}

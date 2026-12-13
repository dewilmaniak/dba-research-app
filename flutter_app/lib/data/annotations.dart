import 'dart:ui' show Color;

/// A highlight, a note pinned to a page, or the paper's general note, kept in Mendeley's own JSON
/// shape ([data]) so it can be sent back as it is.
///
/// Positions are in PDF user-space points as Mendeley stores them: the page's own coordinates
/// (not the visible crop area), y going up. A box's `top_left` has the larger y.
class Annotation {
  Annotation(this.data);

  final Map<String, dynamic> data;

  String get id => data['id'] as String;
  String get documentId => data['document_id'] as String;
  AnnotationType get type => switch (data['type']) {
        'highlight' => AnnotationType.highlight,
        'sticky_note' => AnnotationType.pageNote,
        _ => AnnotationType.note,
      };
  String get text => (data['text'] as String?) ?? '';
  String? get filehash => data['filehash'] as String?;
  String? get lastModified => data['last_modified'] as String?;
  bool get isLocal => id.startsWith(localIdPrefix);

  Color get color {
    final c = data['color'];
    if (c is! Map) return highlightColors.first.color;
    int v(String k) => ((c[k] as num?) ?? 255).toInt().clamp(0, 255);
    return Color.fromARGB(255, v('r'), v('g'), v('b'));
  }

  List<AnnotationBox> get boxes => [
        for (final p in (data['positions'] as List?) ?? const [])
          if (p is Map) AnnotationBox.fromJson(p.cast<String, dynamic>()),
      ];

  /// The first page it is on (0 for the general note).
  int get page => boxes.isEmpty ? 0 : boxes.map((b) => b.page).reduce((a, b) => a < b ? a : b);
}

enum AnnotationType { highlight, pageNote, note }

const localIdPrefix = 'local-';

/// One rectangle on one page, in PDF user-space points (y up).
class AnnotationBox {
  const AnnotationBox({required this.page, required this.left, required this.top, required this.right, required this.bottom});

  factory AnnotationBox.fromJson(Map<String, dynamic> j) {
    double n(Object? o, String k) => ((o as Map?)?[k] as num?)?.toDouble() ?? 0;
    final tl = j['top_left'], br = j['bottom_right'] ?? j['top_left'];
    return AnnotationBox(
      page: (j['page'] as num?)?.toInt() ?? 1,
      left: n(tl, 'x'),
      top: n(tl, 'y'),
      right: n(br, 'x'),
      bottom: n(br, 'y'),
    );
  }

  final int page;
  final double left, top, right, bottom;

  Map<String, dynamic> toJson() => {
        'top_left': {'x': _r(left), 'y': _r(top)},
        'bottom_right': {'x': _r(right), 'y': _r(bottom)},
        'page': page,
      };

  static double _r(double v) => (v * 100).roundToDouble() / 100;

  @override
  bool operator ==(Object other) =>
      other is AnnotationBox &&
      other.page == page &&
      (other.left - left).abs() < 0.5 &&
      (other.top - top).abs() < 0.5 &&
      (other.right - right).abs() < 0.5 &&
      (other.bottom - bottom).abs() < 0.5;

  @override
  int get hashCode => page.hashCode;
}

/// A highlight colour as Mendeley stores it.
class HighlightColor {
  const HighlightColor(this.name, this.r, this.g, this.b);
  final String name;
  final int r, g, b;
  Color get color => Color.fromARGB(255, r, g, b);
  Map<String, int> toJson() => {'r': r, 'g': g, 'b': b};
}

/// The colour kept for the AI's highlights, here and in Mendeley: violet, which the reader never
/// offers for the person's own highlights, so the two can always be told apart.
const aiHighlightColor = HighlightColor('AI', 200, 170, 255);

/// True if [c] is the AI's colour.
bool isAiColour(Color c) => c.toARGB32() == aiHighlightColor.color.toARGB32();

/// The colours offered in the reader for the person's own highlights; yellow is Mendeley's own default.
const highlightColors = [
  HighlightColor('Yellow', 255, 245, 173),
  HighlightColor('Green', 220, 255, 176),
  HighlightColor('Blue', 186, 226, 255),
  HighlightColor('Pink', 255, 181, 220),
  HighlightColor('Orange', 255, 214, 160),
];

/// Where the visible part of a page starts in the page's own coordinates.
///
/// The reader (pdfrx) measures from the lower-left corner of the visible area (the crop box), Mendeley
/// from the page's own origin. Every position goes through [toMendeley] / [fromMendeley]; nothing
/// else converts.
class PageOrigin {
  const PageOrigin(this.x, this.y);
  static const zero = PageOrigin(0, 0);
  final double x, y;

  /// A rectangle measured by the reader (left, top, right, bottom; y up) to Mendeley points.
  AnnotationBox toMendeley(int page, double left, double top, double right, double bottom) =>
      AnnotationBox(page: page, left: left + x, top: top + y, right: right + x, bottom: bottom + y);

  /// A Mendeley box in the reader's measure: (left, top, right, bottom), y up.
  (double, double, double, double) fromMendeley(AnnotationBox b) => (b.left - x, b.top - y, b.right - x, b.bottom - y);
}

/// A change made on this device, waiting to be sent to Mendeley.
class OutboxEntry {
  OutboxEntry(this.seq, this.kind, this.target, this.body, this.tries);
  final int seq;
  final OutboxKind kind;
  final String target; // the annotation or document id
  final Map<String, dynamic> body;
  final int tries;
}

enum OutboxKind {
  createAnnotation,
  updateAnnotation,
  deleteAnnotation,
  updateDocument,
  trashDocument,
  createFolder,
  addToFolder,
  removeFromFolder,
}

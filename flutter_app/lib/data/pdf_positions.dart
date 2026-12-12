import 'package:pdfrx/pdfrx.dart';

import 'annotations.dart';

/// Where a page's visible area starts in the page's own coordinates (see [PageOrigin]).
///
/// pdfrx measures text and taps from the lower-left corner of the page's bounding box (the crop box
/// within the media box) and keeps that corner on its PDFium page as `bbLeft` / `bbBottom`.
PageOrigin pageOrigin(PdfPage page) {
  try {
    final p = page as dynamic;
    return PageOrigin((p.bbLeft as num).toDouble(), (p.bbBottom as num).toDouble());
  } catch (_) {
    return PageOrigin.zero;
  }
}

/// Characters of a page as one rectangle per line (left, top, right, bottom; y up).
List<PdfRect> mergeLines(List<PdfRect> chars) {
  final out = <PdfRect>[];
  for (final r in chars) {
    if (r.width <= 0 && r.height <= 0) continue; // spaces and line breaks PDFium adds
    final last = out.lastOrNull;
    if (last != null && r.bottom < last.top && r.top > last.bottom && r.left >= last.left - 2) {
      out[out.length - 1] = last.merge(r);
    } else {
      out.add(r);
    }
  }
  return out;
}

/// The characters of a page whose centre lies inside the rectangle (y up).
String textInRect(String text, List<PdfRect> rects, double left, double top, double right, double bottom) {
  final hi = top > bottom ? top : bottom, lo = top > bottom ? bottom : top;
  final out = StringBuffer();
  for (var i = 0; i < text.length && i < rects.length; i++) {
    final r = rects[i];
    final cx = (r.left + r.right) / 2, cy = (r.top + r.bottom) / 2;
    if (cx >= left && cx <= right && cy >= lo && cy <= hi) {
      out.write(text[i]);
    } else if (out.isNotEmpty && (text[i] == ' ' || text[i] == '\n' || text[i] == '\r')) {
      out.write(' ');
    }
  }
  return out.toString().trim();
}

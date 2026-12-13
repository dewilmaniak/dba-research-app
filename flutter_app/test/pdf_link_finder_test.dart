import 'package:dba_research/services/pdf_link_finder.dart';
import 'package:dba_research/screens/library_pdf_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('findPdfLinks', () {
    test('a PDF shown in a frame (IEEE stamp page) or embedded', () {
      final stamp = Uri.parse('https://ieeexplore.ieee.org/stamp/stamp.jsp?tp=&arnumber=9833766');
      const html = '<html><body><iframe src="https://ieeexplore.ieee.org/stampPDF/getPDF.jsp?tp=&arnumber=9833766'
          '&ref=" frameborder=0></iframe><iframe src="about:blank"></iframe></body></html>';
      expect(findFramedPdfs(html, stamp).single.path, '/stampPDF/getPDF.jsp');
      expect(findPdfLinks(html, stamp), isEmpty, reason: 'never opened as a page: IEEE sends that to its home page');
      expect(findFramedPdfs('<embed type="application/pdf" src="/view/file?id=7">', stamp).single,
          Uri.parse('https://ieeexplore.ieee.org/view/file?id=7'));
      expect(findFramedPdfs('<iframe src="/ads/banner.html"></iframe>', stamp), isEmpty);
    });

    test('citation_pdf_url comes first', () {
      const html = '''
<html><head>
  <meta name="citation_title" content="Dynamic capabilities">
  <meta name="citation_pdf_url" content="https://www.sciencedirect.com/science/article/pii/S0024630119300123/pdfft?md5=abc&amp;pid=1-s2.0.pdf">
</head><body>
  <a href="/science/article/pii/S0024630119300123/pdf">PDF</a>
</body></html>''';
      final links = findPdfLinks(html, Uri.parse('https://www.sciencedirect.com/science/article/pii/S0024630119300123'));
      expect(links.first.toString(),
          'https://www.sciencedirect.com/science/article/pii/S0024630119300123/pdfft?md5=abc&pid=1-s2.0.pdf');
      expect(links, contains(Uri.parse('https://www.sciencedirect.com/science/article/pii/S0024630119300123/pdf')));
    });

    test('Wiley epdf also gives the pdfdirect file, ranked above the reader page', () {
      const html = '''
<html><body>
  <a class="coolBar__ctrl pdf-download" href="/doi/epdf/10.1002/smj.640" title="ePDF">PDF</a>
</body></html>''';
      final links = findPdfLinks(html, Uri.parse('https://onlinelibrary.wiley.com/doi/10.1002/smj.640'));
      expect(links.first.toString(), 'https://onlinelibrary.wiley.com/doi/pdfdirect/10.1002/smj.640');
      expect(links[1].toString(), 'https://onlinelibrary.wiley.com/doi/epdf/10.1002/smj.640');
    });

    test('a "Download PDF" button with a relative link, supplements left out', () {
      const html = '''
<html><body>
  <a href="/doi/suppl/10.1080/0960085X.2020.1/suppl_file/appendix.pdf">Supplemental material (PDF)</a>
  <a href="/author-guidelines.pdf">Instructions for authors</a>
  <a href="/doi/pdf/10.1080/0960085X.2020.1?download=true" aria-label="Download PDF"><span class="icon"></span></a>
  <a href="/doi/full/10.1080/0960085X.2020.1">Full text</a>
</body></html>''';
      final links = findPdfLinks(html, Uri.parse('https://www.tandfonline.com/doi/full/10.1080/0960085X.2020.1'));
      expect(links, [Uri.parse('https://www.tandfonline.com/doi/pdf/10.1080/0960085X.2020.1?download=true')]);
    });

    test('Springer content/pdf and the base tag', () {
      const html = '''
<html><head><base href="https://link.springer.com/"></head><body>
  <a data-track-action="download pdf" href="content/pdf/10.1007/s11573-021-01.pdf">
    <span>Download PDF</span></a>
</body></html>''';
      final links = findPdfLinks(html, Uri.parse('https://link.springer.com/article/10.1007/s11573-021-01'));
      expect(links.single.toString(), 'https://link.springer.com/content/pdf/10.1007/s11573-021-01.pdf');
    });

    test('a page without a PDF gives nothing', () {
      const html = '''
<html><body>
  <a href="#">PDF</a>
  <a href="javascript:void(0)">Download PDF</a>
  <a href="mailto:x@example.org">Contact</a>
  <a href="/about">About</a>
</body></html>''';
      expect(findPdfLinks(html, Uri.parse('https://example.org/article/1')), isEmpty);
    });
  });

  group('findFullTextLink', () {
    test('link resolver: the full-text link to the publisher', () {
      const html = '''
<html><body>
  <a href="https://warwick.example.org/help">Help</a>
  <a href="/search?q=related">View article details</a>
  <a target="_blank" href="https://onlinelibrary.wiley.com/doi/full/10.1002/smj.640">Full Text Online</a>
</body></html>''';
      expect(findFullTextLink(html, Uri.parse('https://warwick.example.org/resolver?doi=10.1002/smj.640')),
          Uri.parse('https://onlinelibrary.wiley.com/doi/full/10.1002/smj.640'));
    });

    test('nothing to follow', () {
      expect(findFullTextLink('<a href="/help">Help</a>', Uri.parse('https://example.org/')), isNull);
    });
  });

  test('sign-in form is noticed', () {
    expect(hasSignInForm('<form><input name="u"><input type="password" name="p"></form>'), isTrue);
    expect(hasSignInForm('<form><input name="q"></form>'), isFalse);
  });

  test('a "are you a person" check is noticed', () {
    expect(isHumanCheck('<html><head><title>Just a moment...</title></head></html>', Uri.parse('https://x.org/a')), isTrue);
    expect(isHumanCheck('<html></html>', Uri.parse('https://x.org/a?__cf_chl_tk=abc')), isTrue);
    expect(isHumanCheck('<html><title>Article</title></html>', Uri.parse('https://x.org/a')), isFalse);
    // an invisible reCAPTCHA badge on an ordinary page is no check
    expect(
        isHumanCheck('<html><title>Library Search</title><div class="grecaptcha-badge"></div>'
            '<div class="g-recaptcha"></div><script src="/cdn-cgi/challenge-platform/x.js"></script></html>',
            Uri.parse('https://x.org/a')),
        isFalse);
  });

  test('looksLikePdfUrl', () {
    expect(looksLikePdfUrl('https://x.org/a/b.pdf'), isTrue);
    expect(looksLikePdfUrl('https://x.org/doi/pdfdirect/10.1/2?download=true'), isTrue);
    expect(looksLikePdfUrl('https://x.org/doi/full/10.1/2'), isFalse);
  });

  test('Elsevier articles start at ScienceDirect, the rest at the library', () {
    final library = Uri.parse('https://library.example/search?doi=x');
    expect(pdfStartUrl(library, '10.1016/J.RESPOL.2015.01.007').toString(), 'https://doi.org/10.1016/j.respol.2015.01.007');
    expect(pdfStartUrl(library, '10.1287/orsc.2020.1'), library);
    expect(pdfStartUrl(library, null), library);
  });

  test('a viewer linking to itself is the same page', () {
    final viewer = Uri.parse('https://research.ebsco.com/c/mlnjjy/viewer/pdf/nsfvbq6ibz?route=details&link_origin=x');
    expect(pageKey(Uri.parse('https://research.ebsco.com/c/mlnjjy/viewer/pdf/nsfvbq6ibz?route=pdf')), pageKey(viewer));
    expect(pageKey(Uri.parse('https://research.ebsco.com/c/mlnjjy/viewer/pdf/nsfvbq6ibz/')), pageKey(viewer));
    expect(pageKey(Uri.parse('https://research.ebsco.com/c/mlnjjy/download/nsfvbq6ibz')), isNot(pageKey(viewer)));
  });
}

import 'dart:io';

import 'package:dba_research/services/speaker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

/// Reads the text of real PDFs placed in the app's listen-test folder (skipped when there are none).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('article text of real PDFs', (tester) async {
    await pdfrxFlutterInitialize();
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/listen-test');
    if (!dir.existsSync()) return;
    final pdfs = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.pdf')).toList();
    for (final f in pdfs) {
      final text = await tester.runAsync(() => articleText(f.path));
      final pieces = splitForSpeech(text!);
      // ignore: avoid_print
      print('${f.uri.pathSegments.last}: ${text.length} chars, ${pieces.length} pieces, '
          'language ${guessLanguage(text)}\n  starts: ${text.substring(0, 160)}\n  ends: ${text.substring(text.length - 160)}');
      expect(text.length, greaterThan(2000));
    }
  });
}

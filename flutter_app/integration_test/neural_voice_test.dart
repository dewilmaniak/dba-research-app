import 'dart:async';

import 'package:dba_research/services/neural_voice.dart';
import 'package:dba_research/services/speaker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

// ignore_for_file: avoid_print

const _de = 'Dynamische Fähigkeiten helfen Unternehmen, Chancen zu erkennen, sie zu nutzen und ihre Ressourcen '
    'an veränderte Märkte anzupassen. Die Forschung zeigt, dass das nicht nur für große Konzerne gilt. Auch kleine '
    'und mittlere Unternehmen profitieren davon, wenn sie ihre Abläufe regelmäßig überprüfen und die Ergebnisse '
    'ernst nehmen. Entscheidend ist dabei, dass die Führung die Veränderung vorlebt und die Mitarbeitenden früh '
    'einbindet. Ohne diese Voraussetzungen bleiben die meisten Programme wirkungslos, so die Autoren der Studie. '
    'Für die Praxis bedeutet das, dass Fähigkeiten nicht gekauft, sondern über Jahre aufgebaut werden müssen.';

const _en = 'Dynamic capabilities enable firms to sense opportunities, seize them, and transform their resources '
    'as markets change. The research shows that this does not only apply to large corporations. Small and '
    'medium-sized firms benefit as well, when they review their processes regularly and take the results '
    'seriously. What matters is that leaders model the change and involve employees early on. Without these '
    'conditions most programmes have little effect, according to the authors of the study. In practice this means '
    'that capabilities cannot be bought; they have to be built over years.';

Future<void> _until(bool Function() ok, {int seconds = 60}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('waited $seconds s');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

/// Downloads the English voice if needed, then reads English through the real Speaker (natural voice
/// chosen, pieces made ahead, pause/resume, speed, skip, stop) and checks German uses the device voice.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('natural voices read aloud through the Speaker', (tester) async {
    await tester.runAsync(() async {
      final dir = p.join((await getApplicationSupportDirectory()).path, 'voices');
      final store = NeuralVoiceStore(dir);
      final kokoro = neuralModelFor('en')!;
      if (!store.installed(kokoro)) {
        final sw = Stopwatch()..start();
        var last = -1;
        await store.install(kokoro, progress: (v) {
          final pct = v == null ? 100 : (v * 100).floor();
          if (pct ~/ 25 != last ~/ 25) print('download ${v == null ? 'unpacking' : '$pct %'}');
          last = pct;
        });
        print('Kokoro installed in ${sw.elapsed.inSeconds} s');
      }
      expect(store.installed(kokoro), isTrue);

      final speaker = Speaker(voicesDir: dir);
      expect(neuralModelFor('de'), isNull);
      unawaited(speaker.play(id: 'test-de', title: 'Test de', what: ListenWhat.abstract, text: _de));
      await _until(() => speaker.state == ListenState.playing);
      expect(speaker.neural, isNull); // German: the device's voice
      await Future<void>.delayed(const Duration(seconds: 2));
      await speaker.stop();

      for (final (lang, text) in [('en', _en)]) {
        final m = neuralModelFor(lang)!;
        if (!store.installed(m)) {
          print('$lang: no natural voice installed, skipped');
          continue;
        }
        final sw = Stopwatch()..start();
        unawaited(speaker.play(id: 'test-$lang', title: 'Test $lang', what: ListenWhat.abstract, text: text));
        await _until(() => speaker.neural?.language == lang || speaker.neuralError != null);
        expect(speaker.neural?.id, m.id, reason: speaker.neuralError);
        await _until(() => !speaker.preparing && speaker.state == ListenState.playing);
        print('$lang: ${speaker.pieces.length} pieces, first sound after ${sw.elapsedMilliseconds} ms');

        await Future<void>.delayed(const Duration(seconds: 3));
        await speaker.pause();
        expect(speaker.state, ListenState.paused);
        await Future<void>.delayed(const Duration(seconds: 1));
        await speaker.resume();
        expect(speaker.state, ListenState.playing);

        await _until(() => speaker.index >= 1, seconds: 90);
        print('$lang: piece 2 reached after ${sw.elapsed.inSeconds} s');
        expect(speaker.neuralError, isNull);

        await speaker.setSpeed(1.5);
        await Future<void>.delayed(const Duration(seconds: 2));
        await speaker.skip(1);
        await _until(() => !speaker.preparing, seconds: 30);
        await Future<void>.delayed(const Duration(seconds: 2));
        await speaker.setSpeed(1.0);
        await speaker.stop();
        expect(speaker.state, ListenState.idle);
        expect(speaker.neuralError, isNull);
      }
      speaker.dispose();
    });
  }, timeout: const Timeout(Duration(minutes: 15)));
}

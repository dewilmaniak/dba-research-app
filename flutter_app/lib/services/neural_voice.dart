import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// A natural-sounding voice that runs on the device itself (open models via sherpa-onnx). Only English for
/// now; other languages use the device's own voice.
/// Its files are downloaded once from the sherpa-onnx releases on GitHub; after that it works
/// offline and nothing is sent anywhere.
class NeuralModel {
  const NeuralModel({
    required this.id,
    required this.language,
    required this.title,
    required this.megabytes,
    required this.license,
    this.speaker = 0,
  });

  final String id; // archive and folder name
  final String language; // en, de
  final String title;
  final int megabytes;
  final String license;

  /// Which of the model's voices reads.
  final int speaker;

  String get url => 'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$id.tar.bz2';
  bool get isKokoro => id.startsWith('kokoro');
}

const neuralModels = [
  NeuralModel(
    id: 'kokoro-en-v0_19', // the int8 build is ~3x slower on Apple silicon
    language: 'en',
    title: 'Kokoro (English)',
    megabytes: 320,
    license: 'Apache 2.0',
    speaker: 1, // af_bella: the clearest of the v0.19 voices
  ),
];

NeuralModel? neuralModelFor(String language) =>
    neuralModels.where((m) => m.language == language.split('-').first).firstOrNull;

/// Keeps the downloaded voices in `<app support>/voices/<id>`.
class NeuralVoiceStore {
  NeuralVoiceStore(this.dir);

  final String dir;

  String folder(NeuralModel m) => p.join(dir, m.id);
  File _done(NeuralModel m) => File(p.join(folder(m), '.installed'));
  bool installed(NeuralModel m) => _done(m).existsSync();

  /// Downloads and unpacks [m]; [progress] gets 0..1 while downloading, then null while unpacking.
  Future<void> install(NeuralModel m, {void Function(double? progress)? progress, http.Client? client}) async {
    final c = client ?? http.Client();
    Directory(dir).createSync(recursive: true);
    final archive = File(p.join(dir, '${m.id}.tar.bz2.part'));
    try {
      final res = await c.send(http.Request('GET', Uri.parse(m.url)));
      if (res.statusCode != 200) throw HttpException('Download failed (${res.statusCode})');
      final total = res.contentLength ?? m.megabytes * 1024 * 1024;
      var got = 0;
      final sink = archive.openWrite();
      await for (final chunk in res.stream) {
        sink.add(chunk);
        got += chunk.length;
        progress?.call((got / total).clamp(0, 1));
      }
      await sink.close();
      progress?.call(null);
      final out = dir;
      final path = archive.path;
      await Isolate.run(() => extractFileToDisk(path, out)); // unpacking takes a while: off the UI thread
      if (!File(p.join(folder(m), m.isKokoro ? 'model.onnx' : 'tokens.txt')).existsSync()) {
        throw const FileSystemException('The voice archive did not contain the expected files.');
      }
      _done(m).writeAsStringSync(DateTime.now().toIso8601String());
    } finally {
      if (archive.existsSync()) archive.deleteSync();
      if (client == null) c.close();
    }
  }

}

/// The config sherpa-onnx needs for a voice folder.
sherpa.OfflineTtsConfig ttsConfig(NeuralModel m, String folder) {
  // Mac: half the cores, 2 to 8 (on an M-series Mac about 7x faster than speech). Phones and tablets:
  // 4 of 6 cores was fastest on an iPad mini 6 (1.3x faster than speech; 3 cores 1.13x, all 6 1.16x).
  final threads = Platform.isIOS || Platform.isAndroid
      ? (Platform.numberOfProcessors - 2).clamp(2, 4)
      : (Platform.numberOfProcessors ~/ 2).clamp(2, 8);
  if (m.isKokoro) {
    return sherpa.OfflineTtsConfig(
      model: sherpa.OfflineTtsModelConfig(
        kokoro: sherpa.OfflineTtsKokoroModelConfig(
          model: p.join(folder, 'model.onnx'),
          voices: p.join(folder, 'voices.bin'),
          tokens: p.join(folder, 'tokens.txt'),
          dataDir: p.join(folder, 'espeak-ng-data'),
        ),
        numThreads: threads,
      ),
    );
  }
  final onnx = Directory(folder).listSync().whereType<File>().firstWhere((f) => f.path.endsWith('.onnx')).path;
  return sherpa.OfflineTtsConfig(
    model: sherpa.OfflineTtsModelConfig(
      vits: sherpa.OfflineTtsVitsModelConfig(
        model: onnx,
        tokens: p.join(folder, 'tokens.txt'),
        dataDir: p.join(folder, 'espeak-ng-data'),
      ),
      numThreads: threads,
    ),
  );
}

/// A sentence no longer wanted, dropped before it was spoken.
class Cancelled implements Exception {
  const Cancelled();
}

class _Job {
  _Job(this.id, this.modelId, this.folder, this.text, this.speaker, this.speed, this.out);
  final int id;
  final String modelId;
  final String folder;
  final String text;
  final int speaker;
  final double speed;
  final String out;
}

/// Turns text into WAV files in a background isolate, so the app stays responsive. The model is
/// loaded once and kept while the app runs.
class NeuralSynth {
  SendPort? _send;
  final _pending = <int, Completer<String>>{};
  var _next = 0;
  Future<void>? _starting;

  Future<void> _start() => _starting ??= () async {
        final ready = ReceivePort();
        final replies = ReceivePort();
        await Isolate.spawn(_worker, (ready.sendPort, replies.sendPort));
        _send = await ready.first as SendPort;
        replies.listen((msg) {
          final (id, path, error) = msg as (int, String?, String?);
          _busy = false;
          _sendNext();
          final c = _pending.remove(id);
          if (c == null) return;
          error == null ? c.complete(path) : c.completeError(Exception(error));
        });
      }();

  /// Loads [model] in the background, so the first sentence does not wait for it.
  Future<void> warmUp(NeuralModel model, String folder) async {
    await _start();
    _queue.insert(0, _Job(-1, model.id, folder, '', 0, 1, ''));
    _sendNext();
  }

  /// A WAV file of [text], spoken by [speaker] of [model] at [speed] (1.0 = normal).
  Future<String> speak(NeuralModel model, String folder, String text, {int speaker = 0, double speed = 1.0}) async {
    final id = _next++;
    final c = _pending[id] = Completer<String>();
    final out = p.join(Directory.systemTemp.path, 'dba-voice-$id.wav');
    _queue.add(_Job(id, model.id, folder, text, speaker, speed, out));
    await _start();
    _sendNext();
    return c.future;
  }

  // Jobs wait here, not in the worker: the worker gets one at a time, so jobs no longer wanted
  // (after a jump) can be dropped before they take its time.
  final _queue = <_Job>[];
  bool _busy = false;

  void _sendNext() {
    if (_busy || _queue.isEmpty || _send == null) return;
    _busy = true;
    _send!.send(_queue.removeAt(0));
  }

  /// Drops the jobs that have not started; their futures fail with [Cancelled].
  void cancelQueued() {
    for (final job in _queue) {
      _pending.remove(job.id)?.completeError(const Cancelled());
    }
    _queue.clear();
  }

  void close() => _send?.send(null);

  static Future<void> _worker((SendPort, SendPort) ports) async {
    final (ready, replies) = ports;
    sherpa.initBindings();
    final inbox = ReceivePort();
    ready.send(inbox.sendPort);
    final loaded = <String, sherpa.OfflineTts>{};
    await for (final msg in inbox) {
      if (msg == null) {
        for (final t in loaded.values) {
          t.free();
        }
        inbox.close();
        return;
      }
      final job = msg as _Job;
      try {
        final model = neuralModels.firstWhere((m) => m.id == job.modelId);
        final tts = loaded[job.modelId] ??= sherpa.OfflineTts(ttsConfig(model, job.folder));
        if (job.text.isEmpty) {
          replies.send((job.id, null, null)); // only loaded
          continue;
        }
        final audio = tts.generate(text: job.text, sid: job.speaker, speed: job.speed);
        if (audio.samples.isEmpty) throw Exception('The voice produced no sound.');
        sherpa.writeWave(filename: job.out, samples: audio.samples, sampleRate: audio.sampleRate);
        replies.send((job.id, job.out, null));
      } catch (e) {
        replies.send((job.id, null, '$e'));
      }
    }
  }
}

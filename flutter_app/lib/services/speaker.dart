import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'article.dart';
import 'neural_voice.dart';

enum ListenWhat { abstract, article, highlights, selection }

enum ListenState { idle, playing, paused }

/// Reads papers aloud, offline: English with the built-in natural voice (Kokoro) when it has been
/// downloaded, everything else (and English without it) with the device's own voices (Apple, Google,
/// Microsoft). Nothing is sent anywhere. Text is spoken in short pieces; where it stopped is kept
/// per paper so listening can go on later.
class Speaker extends ChangeNotifier {
  Speaker({FlutterTts? tts, String? voicesDir})
      : _tts = tts ?? FlutterTts(),
        neuralStore = voicesDir == null ? null : NeuralVoiceStore(voicesDir);

  final FlutterTts _tts;

  /// The downloaded natural voices; null in tests.
  final NeuralVoiceStore? neuralStore;
  NeuralSynth? _synth;
  AudioPlayer? _player;
  StreamSubscription<void>? _completeSub;

  /// The natural voice reading now, or null when the device's voice reads.
  NeuralModel? neural;

  /// True while the natural voice prepares the next piece.
  bool preparing = false;

  /// Why the natural voice was not used for the current text, if it failed.
  String? neuralError;

  final _ahead = <int, Future<String>>{}; // piece → WAV file being made or made
  final _madeAt = <int, double>{}; // piece → the speed its WAV is made at
  Completer<void>? _pieceDone;
  bool _audioStarted = false; // the current piece is playing (or paused) in the audio player
  int _stalls = 0; // pauses between pieces because the voice could not keep up
  var state = ListenState.idle;
  String? paperId;
  String? title;
  ListenWhat what = ListenWhat.abstract;
  /// The text in sentence-sized pieces, read one after the other.
  List<String> pieces = const [];
  int index = 0;

  /// The chapters of the article being read; empty for an abstract or a paper without headings.
  List<ListenChapter> chapters = const [];

  /// The pieces where paragraphs start (chapters too).
  List<int> paragraphs = const [];
  double speed = 1.0;
  int _run = 0; // a new run stops the loop of the previous one

  /// The speed the WAV now in the player was made at (the natural voice bakes it in).
  double _pieceSpeed = 1.0;

  /// The device's voice: where in piece [index] it reads from, and the word it has reached, so
  /// a speed change or a pause goes on at that word instead of at the start of the sentence.
  /// Where in the current sentence the voice is, as a character offset: exact with the device's
  /// voice, estimated from the time played with the natural voice. Apart from [notifyListeners],
  /// so following words does not rebuild everything listening to the speaker.
  final wordOffset = ValueNotifier<int>(0);

  int _from = 0;
  int _wordAt = 0;
  bool _ready = false;

  double get progress => pieces.isEmpty ? 0 : index / pieces.length;

  Future<void> _setup() async {
    if (_ready) return;
    _ready = true;
    await _tts.awaitSpeakCompletion(true);
    if (Platform.isIOS) {
      // Reading goes on with the screen locked or another app in front, like a podcast: the
      // playback category, and the session stays active between sentences.
      await _tts.setSharedInstance(true);
      await _tts.autoStopSharedSession(false);
      await _tts.setIosAudioCategory(
          IosTextToSpeechAudioCategory.playback, const [], IosTextToSpeechAudioMode.spokenAudio);
    }
    _tts.setProgressHandler((text, start, end, word) => wordOffset.value = _wordAt = _from + start);
    speed = (await SharedPreferences.getInstance()).getDouble('listen_speed') ?? 1.0;
  }

  bool isPlaying(String id, ListenWhat w) => paperId == id && what == w && state != ListenState.idle;

  /// Start (or continue where it stopped) reading [text] of paper [id]; with [startAt], from that
  /// piece of [piecesOf] instead.
  Future<void> play({
    required String id,
    required String title,
    required ListenWhat what,
    required String text,
    List<Chapter> chapters = const [],
    List<int> paragraphs = const [],
    int? startAt,
  }) async {
    await _setup();
    final run = ++_run;
    await _tts.stop();
    await _stopAudio();
    _clearAhead();
    paperId = id;
    this.title = title;
    this.what = what;
    _split(text, chapters, paragraphs);
    _from = _wordAt = 0;
    final saved = startAt ?? (await SharedPreferences.getInstance()).getInt(_key) ?? 0;
    index = saved >= 0 && saved < pieces.length ? saved : 0;
    final language = guessLanguage(text);
    await _tts.setLanguage(language);
    await _useBestVoice(language);
    await _applySpeed();
    await _pickNeural(language);
    state = ListenState.playing;
    notifyListeners();
    await _holdAudio(true);
    await _loop(run);
  }

  String get _key => 'listen3:$paperId:${what.name}'; // 3: since paragraphs start pieces of their own

  void _split(String text, List<Chapter> found, List<int> paragraphStarts) {
    final (p, c, g) = piecesOf(text, found, paragraphStarts);
    pieces = p;
    chapters = c;
    paragraphs = g;
  }

  /// Pieces chapter by chapter and paragraph by paragraph, so each starts with a piece of its own;
  /// with the chapters and the pieces where paragraphs start (chapters too, and always piece 0).
  static (List<String>, List<ListenChapter>, List<int>) piecesOf(String text, List<Chapter> found,
      [List<int> paragraphStarts = const []]) {
    final useChapters = found.length >= 2;
    final cuts = <int>{0, if (useChapters) for (final c in found) c.offset, ...paragraphStarts}
        .where((o) => o >= 0 && o < text.length)
        .toList()
      ..sort();
    final all = <String>[];
    final list = <ListenChapter>[];
    final starts = <int>[];
    var k = 0;
    for (var j = 0; j < cuts.length; j++) {
      final end = j + 1 < cuts.length ? cuts[j + 1] : text.length;
      final part = splitForSpeech(text.substring(cuts[j], end), maxLength: pieceLength);
      // the chapters that start here
      while (useChapters && k < found.length && found[k].offset <= cuts[j]) {
        if (found[k].offset == cuts[j] && part.isNotEmpty) list.add(ListenChapter(found[k].title, found[k].level, all.length));
        k++;
      }
      if (part.isEmpty) continue;
      starts.add(all.length);
      all.addAll(part);
    }
    return (all, list.length < 2 ? const <ListenChapter>[] : list, starts);
  }

  static const pieceLength = 220;

  /// The piece of [pieces] where [passage] starts, whatever the line breaks, hyphens and spaces;
  /// -1 when it is not in them (a table, a caption or the references, left out of the text read).
  static int pieceContaining(List<String> pieces, String passage) {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');
    final target = norm(passage);
    if (target.isEmpty) return -1;
    final starts = <int>[];
    final all = StringBuffer();
    for (final piece in pieces) {
      starts.add(all.length);
      all.write(norm(piece));
    }
    final text = all.toString();
    // its start; shorter when the selection reaches into something not read (a footnote mark)
    var at = -1;
    for (var n = target.length.clamp(0, 60); at < 0 && n >= 12; n -= 12) {
      at = text.indexOf(target.substring(0, n));
    }
    if (at < 0 && target.length < 12) at = text.indexOf(target);
    if (at < 0) return -1;
    var i = 0;
    while (i + 1 < starts.length && starts[i + 1] <= at) {
      i++;
    }
    return i;
  }

  /// The chapter piece [i] belongs to, or -1 without chapters.
  int chapterOf(int i) {
    var c = -1;
    for (var k = 0; k < chapters.length && chapters[k].piece <= i; k++) {
      c = k;
    }
    return c;
  }

  ListenChapter? get chapter {
    final c = chapterOf(index);
    return c < 0 ? null : chapters[c];
  }

  /// The sentence being read now.
  String? get currentText => index < pieces.length ? pieces[index] : null;

  /// Back to the start of this chapter, or to the previous one when this one just began.
  Future<void> previousChapter() async {
    if (chapters.isEmpty) return skip(-1);
    final c = chapterOf(index);
    final start = chapters[c].piece;
    await seek(index - start > 1 || c == 0 ? start : chapters[c - 1].piece);
  }

  /// Back to the start of this paragraph, or to the previous one when it just began.
  Future<void> previousParagraph() async {
    if (paragraphs.length < 2) return skip(-1);
    final start = paragraphs.lastWhere((p) => p <= index, orElse: () => 0);
    await seek(index > start ? start : paragraphs.lastWhere((p) => p < start, orElse: () => 0));
  }

  /// On to the next paragraph (a chapter starts one too).
  Future<void> nextParagraph() async {
    if (paragraphs.length < 2) return skip(1);
    final next = paragraphs.where((p) => p > index).firstOrNull;
    if (next != null) await seek(next);
  }

  Future<void> nextChapter() async {
    if (chapters.isEmpty) return skip(1);
    final c = chapterOf(index);
    if (c + 1 < chapters.length) await seek(chapters[c + 1].piece);
  }

  Future<void> _loop(int run) async {
    while (run == _run && state == ListenState.playing && index < pieces.length) {
      if (_useNeural) {
        try {
          if (!await _speakNeural(run)) return; // paused before playing, stopped or replaced
        } catch (e) {
          if (run != _run) return; // a jump or stop dropped this sentence
          if (e is Cancelled) {
            if (_background) continue; // dropped on going to the background: the device's voice reads it
            return;
          }
          // the natural voice failed: go on with the device's voice
          neuralError = '$e'.replaceFirst('Exception: ', '');
          neural = null;
          preparing = false;
          _clearAhead();
          notifyListeners();
          continue;
        }
      } else {
        final piece = pieces[index];
        _from = _wordAt = _from.clamp(0, piece.length);
        wordOffset.value = _from;
        await _tts.speak(piece.substring(_from));
      }
      if (run != _run || state != ListenState.playing) {
        if (!_useNeural) _from = _wordAt; // paused or sped up: go on at this word
        return;
      }
      _from = _wordAt = 0;
      index++;
      await (await SharedPreferences.getInstance()).setInt(_key, index);
      notifyListeners();
    }
    if (run == _run && index >= pieces.length) {
      await (await SharedPreferences.getInstance()).remove(_key); // finished: start at the top next time
      state = ListenState.idle;
      notifyListeners();
      await _holdAudio(false);
    }
  }

  Future<void> pause() async {
    if (state != ListenState.playing) return;
    state = ListenState.paused;
    _holdAudio(false).ignore();
    if (neural != null && _audioStarted) {
      notifyListeners();
      await _player!.pause(); // the natural voice pauses mid-sentence and goes on from there
      return;
    }
    _run++;
    _from = _wordAt;
    notifyListeners();
    await _tts.stop(); // not every platform can pause: on resume it goes on at the word it reached
  }

  Future<void> resume() async {
    if (state != ListenState.paused) return;
    state = ListenState.playing;
    notifyListeners();
    await _holdAudio(true);
    if (neural != null && _audioStarted) {
      await _player!.setPlaybackRate(speed / _pieceSpeed);
      await _player!.resume();
      return;
    }
    await _loop(++_run);
  }

  Future<void> stop() async {
    _run++;
    state = ListenState.idle;
    preparing = false;
    notifyListeners();
    await _tts.stop();
    await _stopAudio();
    await _holdAudio(false);
    _clearAhead();
  }

  /// Jump [delta] pieces back or forward.
  Future<void> skip(int delta) => seek(index + delta);

  /// Go on reading at piece [to].
  Future<void> seek(int to) async {
    if (pieces.isEmpty) return;
    index = to.clamp(0, pieces.length - 1);
    _from = _wordAt = 0;
    _clearAhead(); // sentences made ahead of the old position: the voice goes straight to the new one
    await (await SharedPreferences.getInstance()).setInt(_key, index);
    if (state == ListenState.playing || (state == ListenState.paused && _audioStarted)) {
      final run = ++_run;
      await _tts.stop();
      await _stopAudio();
      state = ListenState.playing;
      notifyListeners();
      await _holdAudio(true);
      await _loop(run);
    } else {
      notifyListeners();
    }
  }

  Future<void> setSpeed(double s) async {
    speed = s;
    await (await SharedPreferences.getInstance()).setDouble('listen_speed', s);
    await _applySpeed();
    if (neural != null && _audioStarted) {
      // the natural voice: the sentence playing now just plays faster or slower, from where it is;
      // the sentences made ahead at the old speed are made again
      _clearAhead(keep: index);
      notifyListeners();
      // a paused player is set when it goes on (setting it may start some players)
      if (state == ListenState.playing) await _player?.setPlaybackRate(speed / _pieceSpeed);
      return;
    }
    _clearAhead(); // pieces made at the old speed
    notifyListeners();
    if (state == ListenState.playing && !_useNeural) {
      final run = ++_run; // the device's voice goes on at the word it reached, at the new speed
      _from = _wordAt;
      await _tts.stop();
      await _loop(run);
    }
  }

  // ---- built-in natural voice ----

  /// When nothing is made ahead (at the start, after a jump), the listener waits for the whole first
  /// sentence to be made: a long one takes many seconds on a phone. So a long sentence is cut at a
  /// comma or a space after its first words: the voice starts with that short part while the rest is
  /// made. It stays one sentence: jumps and the saved place count whole sentences.
  /// [sentence] as a short first part and the rest, or null when it is short enough already.
  static List<String>? quickStartCut(String sentence) {
    if (sentence.length <= 90) return null;
    for (final mark in [', ', '; ', ': ', ' – ', ' ']) {
      final k = sentence.lastIndexOf(mark, 70);
      if (k >= 25) return [sentence.substring(0, k + mark.length).trim(), sentence.substring(k + mark.length).trim()];
    }
    return null;
  }

  /// Speaks piece [index] with the natural voice. False when stopped, replaced or paused before it played.
  Future<bool> _speakNeural(int run) async {
    final i = index;
    final first = !_ahead.containsKey(i);
    final cut = _ahead.isEmpty ? quickStartCut(pieces[i]) : null;
    preparing = true;
    // show "preparing" only when the listener actually waits, not for a piece that is ready
    Timer(const Duration(milliseconds: 300), () {
      if (preparing) notifyListeners();
    });
    final wait = Stopwatch()..start();
    final madeAt = cut == null ? (_madeAt[i] ?? speed) : speed;
    final head = cut == null ? null : _make(cut[0]);
    final tail = cut == null ? null : _make(cut[1]); // made while the first part plays
    final path = await (head ?? _wav(i));
    // A piece made ahead should be ready when the previous one ends. If the listener keeps waiting,
    // this device is too slow for the voice: the device's own voice takes over. Not with the app in
    // the background (screen locked): iOS gives it less time there, and the device's voice would
    // take over for good.
    if (!first && _inFront && wait.elapsed > const Duration(seconds: 2) && ++_stalls >= 3) {
      throw Exception('${neural!.title} is too slow on this device, so the device voice reads instead.');
    }
    // made while this one plays: two ahead, so a short sentence never leaves a gap
    for (var next = i + 1; !_background && next <= i + aheadCount && next < pieces.length; next++) {
      _wav(next).ignore();
    }
    preparing = false;
    notifyListeners();
    if (run != _run || state != ListenState.playing) {
      if (state == ListenState.paused && run == _run) _run++; // paused while preparing: resume starts here again
      if (cut != null) _drop([Future.value(path), tail!]);
      return false;
    }
    _pieceSpeed = madeAt;
    if (cut == null) {
      await _playToEnd(path);
      _forget(i);
      return run == _run;
    }
    await _playToEnd(path, text: cut[0]);
    _drop([Future.value(path)]);
    if (run != _run) {
      _drop([tail!]);
      return false;
    }
    final rest = await tail!;
    if (run != _run || state == ListenState.idle) {
      _drop([Future.value(rest)]);
      return false;
    }
    await _playToEnd(rest, text: cut[1], base: pieces[i].length - cut[1].length);
    _drop([Future.value(rest)]);
    return run == _run;
  }

  /// A WAV for a part of a sentence, outside the sentences made ahead.
  Future<String> _make(String text) {
    final f = _synth!.speak(neural!, neuralStore!.folder(neural!), text, speaker: neural!.speaker, speed: speed);
    f.ignore(); // errors are handled where the part is played
    return f;
  }

  void _drop(List<Future<String>> wavs) {
    for (final w in wavs) {
      w.then<void>((path) async {
        try {
          await File(path).delete();
        } on FileSystemException {
          // already gone
        }
      }, onError: (_) {}).ignore();
    }
  }

  /// Sentences the natural voice makes ahead of the one playing.
  static const aheadCount = 2;

  bool _background = false;

  /// The natural voice reads only with the app in front.
  bool get _useNeural => neural != null && !_background;

  /// With the screen locked or another app in front, iOS allows an app less than one processor
  /// core: the natural voice cannot keep up there, and iOS ends an app that keeps trying. So in the
  /// background the device's own voice reads (it runs in the system, not in the app), from the
  /// next sentence on; back in front, the natural voice takes over again.
  void setInBackground(bool background) {
    if (background == _background) return;
    _background = background;
    if (background) _clearAhead(keep: index); // stop making sentences ahead
    notifyListeners();
  }

  /// True unless the app is in the background (or the screen locked).
  static bool get _inFront {
    try {
      final s = WidgetsBinding.instance.lifecycleState;
      return s == null || s == AppLifecycleState.resumed;
    } catch (_) {
      return true; // no app around it (tests)
    }
  }

  /// Plays a WAV and returns when it has ended. If the player never reports the end (it happens),
  /// the known length of the sound decides, so reading never hangs. Paused time does not count.
  /// [text] is the part of the sentence the WAV holds, starting at letter [base] of the sentence.
  Future<void> _playToEnd(String path, {String? text, int base = 0}) async {
    final done = _pieceDone = Completer<void>();
    final length = wavDuration(path);
    _audioStarted = true;
    // A fresh player for every sentence: a reused one sometimes never starts the next file after a
    // jump. If one does not start within seconds, a second one tries.
    for (var attempt = 0;; attempt++) {
      final player = AudioPlayer();
      final old = _player;
      _player = player;
      _completeSub?.cancel();
      _completeSub = player.onPlayerComplete.listen((_) {
        if (!done.isCompleted) done.complete();
      });
      old?.dispose().ignore();
      try {
        await player.play(DeviceFileSource(path)).timeout(const Duration(seconds: 4));
        break;
      } on TimeoutException {
        if (done.isCompleted) {
          _audioStarted = false; // stopped meanwhile
          return;
        }
        if (attempt == 1) throw Exception('The audio player does not start.');
        debugPrint('Audio player did not start a sentence; trying again.');
      }
    }
    if (done.isCompleted) {
      _audioStarted = false;
      return;
    }
    if (state == ListenState.paused) await _player!.pause(); // paused while it was starting
    final played = Stopwatch()..start();
    final whole = index < pieces.length ? pieces[index] : '';
    final piece = text ?? whole;
    while (!done.isCompleted) {
      await Future.any([done.future, Future<void>.delayed(const Duration(milliseconds: 90))]);
      // the word now: the share of the sound played, as a share of the sentence's letters
      if (length != null && length.inMicroseconds > 0 && piece.isNotEmpty && whole.isNotEmpty) {
        final share = played.elapsed.inMicroseconds * (speed / _pieceSpeed) / length.inMicroseconds;
        wordOffset.value = (base + (share.clamp(0.0, 1.0) * piece.length).floor()).clamp(0, whole.length - 1);
      }
      if (state == ListenState.paused) {
        played.stop();
      } else if (!played.isRunning) {
        played.start();
      }
      // after a speed change the sentence takes longer or shorter than made
      final rate = speed / _pieceSpeed;
      if (length != null && played.elapsed > length * (1 / rate) + const Duration(milliseconds: 1500)) {
        debugPrint('Audio player did not report the end of a sentence; going on.');
        break;
      }
    }
    _audioStarted = false;
  }

  Future<String> _wav(int i) => _ahead[i] ??= () {
        _madeAt[i] = speed;
        final f = _synth!.speak(neural!, neuralStore!.folder(neural!), pieces[i], speaker: neural!.speaker, speed: speed);
        f.ignore(); // errors are handled where the piece is played
        return f;
      }();

  void _forget(int i) {
    _madeAt.remove(i);
    final f = _ahead.remove(i);
    f?.then<void>((path) async {
      try {
        await File(path).delete();
      } on FileSystemException {
        // already gone
      }
    }, onError: (_) {}).ignore();
  }

  /// Drops the sentences made ahead (all but [keep], the one playing now).
  void _clearAhead({int? keep}) {
    _synth?.cancelQueued();
    for (final i in _ahead.keys.toList()) {
      if (i != keep) _forget(i);
    }
  }

  Future<void> _stopAudio() async {
    _audioStarted = false;
    final done = _pieceDone;
    if (done != null && !done.isCompleted) done.complete();
    await _player?.stop();
  }

  AudioPlayer? _keepAlive;

  /// iOS lets an app run in the background only while it plays sound. Between sentences, and while
  /// the natural voice makes the next one, nothing plays and iOS would stop the app: so a silent
  /// loop plays under the voice while it reads.
  Future<void> _holdAudio(bool on) async {
    if (!Platform.isIOS) return;
    try {
      if (on) {
        if (_keepAlive != null) return;
        final player = _keepAlive = AudioPlayer();
        await player.setReleaseMode(ReleaseMode.loop);
        await player.play(DeviceFileSource(await _silence()));
      } else {
        final player = _keepAlive;
        _keepAlive = null;
        await player?.stop();
        await player?.dispose();
      }
    } catch (e) {
      debugPrint('Silent audio not started: $e');
    }
  }

  /// A second of silence as a WAV file.
  static Future<String> _silence() async {
    final f = File('${(await getTemporaryDirectory()).path}/silence.wav');
    if (f.existsSync()) return f.path;
    const rate = 22050;
    const data = rate * 2; // 16-bit mono, one second
    final b = ByteData(44 + data);
    void text(int at, String s) {
      for (var i = 0; i < s.length; i++) {
        b.setUint8(at + i, s.codeUnitAt(i));
      }
    }

    text(0, 'RIFF');
    b.setUint32(4, 36 + data, Endian.little);
    text(8, 'WAVEfmt ');
    b.setUint32(16, 16, Endian.little);
    b.setUint16(20, 1, Endian.little); // PCM
    b.setUint16(22, 1, Endian.little); // mono
    b.setUint32(24, rate, Endian.little);
    b.setUint32(28, rate * 2, Endian.little);
    b.setUint16(32, 2, Endian.little);
    b.setUint16(34, 16, Endian.little);
    text(36, 'data');
    b.setUint32(40, data, Endian.little);
    await f.writeAsBytes(b.buffer.asUint8List());
    return f.path;
  }

  void _ensureAudio() {
    _synth ??= NeuralSynth();
  }

  /// Uses the natural voice for [language] when it has been downloaded.
  Future<void> _pickNeural(String language) async {
    neural = null;
    neuralError = null;
    _stalls = 0;
    final m = neuralModelFor(language);
    if (m == null || neuralStore == null || !neuralStore!.installed(m)) return;
    _ensureAudio();
    neural = m;
  }

  /// Loads the English natural voice in the background (when it is downloaded), so reading starts
  /// sooner: called when a paper opens.
  void warmUp() {
    final m = neuralModelFor('en');
    if (m == null || neuralStore == null || !neuralStore!.installed(m)) return;
    _ensureAudio();
    _synth!.warmUp(m, neuralStore!.folder(m)).ignore();
  }

  bool _fetching = false;

  /// Downloads the natural voices that are missing, once, in the background. Fails quietly
  /// (offline, no space): the device's voice reads meanwhile and the next start tries again.
  Future<void> prepareNeural() async {
    final store = neuralStore;
    if (store == null || _fetching) return;
    _fetching = true;
    try {
      for (final m in neuralModels.where((m) => !store.installed(m))) {
        try {
          await store.install(m);
        } catch (e) {
          debugPrint('Natural voice ${m.id} not downloaded: $e');
        }
      }
    } finally {
      _fetching = false;
    }
  }

  @override
  void dispose() {
    _completeSub?.cancel();
    _player?.dispose();
    _keepAlive?.dispose();
    _synth?.close();
    super.dispose();
  }

  /// All voices of the device for [language] ("en-US" → every English voice), best first.
  /// Network voices are left out: reading aloud works offline.
  Future<List<TtsVoice>> voices(String language) async {
    final lang = language.split(RegExp('[-_]')).first.toLowerCase();
    final raw = (await _tts.getVoices as List?) ?? const [];
    final list = [
      for (final v in raw)
        if (v is Map) TtsVoice.fromMap(v.cast<String, dynamic>()),
    ].where((v) => v.language == lang && !v.needsNetwork && !v.isNovelty && !(Platform.isIOS && v.isSiri)).toList()
      ..sort((a, b) => b.score != a.score ? b.score.compareTo(a.score) : a.name.compareTo(b.name));
    return list;
  }

  /// The best installed voice of the device for this language.
  Future<void> _useBestVoice(String language) async {
    final list = await voices(language);
    if (list.isNotEmpty) await _tts.setVoice(list.first.toMap());
  }

  Future<void> _applySpeed() async {
    // Apple voices: 0.5 is normal speed, 1.0 the fastest. Android and Windows: 1.0 is normal.
    final rate = (Platform.isIOS || Platform.isMacOS) ? (0.5 * speed).clamp(0.1, 1.0) : speed;
    await _tts.setSpeechRate(rate.toDouble());
  }
}

/// A chapter of the text being read: its first piece.
class ListenChapter {
  const ListenChapter(this.title, this.level, this.piece);
  final String title;
  final int level;
  final int piece;
}

/// How long a 16-bit WAV file plays, from its header; null if it cannot be read.
Duration? wavDuration(String path) {
  try {
    final f = File(path).openSync();
    try {
      final h = f.readSync(44);
      if (h.length < 44) return null;
      final b = ByteData.sublistView(h);
      final rate = b.getUint32(24, Endian.little);
      final bytesPerSecond = b.getUint32(28, Endian.little);
      if (rate == 0 || bytesPerSecond == 0) return null;
      return Duration(microseconds: (f.lengthSync() - 44) * 1000000 ~/ bytesPerSecond);
    } finally {
      f.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}

/// Pieces of a few sentences each: short enough to stop and skip quickly.
List<String> splitForSpeech(String text, {int maxLength = 400}) {
  final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (clean.isEmpty) return const [];
  final sentences = RegExp(r'[^.!?。！？]+(?:[.!?。！？]+["”’)\]]*|$)\s*').allMatches(clean).map((m) => m[0]!.trim());
  final pieces = <String>[];
  final buf = StringBuffer();
  for (final s in sentences.where((s) => s.isNotEmpty)) {
    if (buf.isNotEmpty && buf.length + s.length + 1 > maxLength) {
      pieces.add(buf.toString());
      buf.clear();
    }
    if (s.length > maxLength * 2) {
      // a "sentence" without full stops (tables, lists): cut at spaces
      for (var i = 0; i < s.length; i += maxLength) {
        pieces.add(s.substring(i, (i + maxLength).clamp(0, s.length)));
      }
      continue;
    }
    if (buf.isNotEmpty) buf.write(' ');
    buf.write(s);
  }
  if (buf.isNotEmpty) pieces.add(buf.toString());
  return pieces;
}

/// zh-CN for Chinese text, de-DE for German, otherwise en-US.
String guessLanguage(String text) {
  final sample = text.length > 3000 ? text.substring(0, 3000) : text;
  final cjk = RegExp(r'[一-鿿]').allMatches(sample).length;
  if (cjk > sample.length * 0.1) return 'zh-CN';
  final lower = ' ${sample.toLowerCase()} ';
  int count(List<String> words) => words.fold(0, (n, w) => n + ' $w '.allMatches(lower).length);
  final de = count(['der', 'die', 'und', 'nicht', 'ist', 'das', 'mit', 'für']);
  final en = count(['the', 'and', 'of', 'is', 'to', 'with', 'for', 'that']);
  return de > en ? 'de-DE' : 'en-US';
}

/// The text of a PDF for reading aloud: hyphenated line breaks joined, the reference list left out.
Future<String> articleText(String path) async => (await readArticle(path)).text;

String cleanArticleText(String raw) {
  var t = joinLineEndHyphens(raw.replaceAll('\r', '\n'));
  // the last "References" heading in the second half of the text starts the reference list
  final heading = RegExp(r'^\s*(references|bibliography|literature cited|literatur|literaturverzeichnis|参考文献)\s*$',
      caseSensitive: false, multiLine: true);
  final cut = heading.allMatches(t).where((m) => m.start > t.length / 2).lastOrNull;
  if (cut != null) t = t.substring(0, cut.start);
  return t.replaceAll(RegExp(r'[ \t]*\n[ \t]*'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Words split by a hyphen at the end of a line, made whole again: "sus-|tainability" becomes
/// "sustainability", while "decision-|making" keeps its hyphen when [text] has "decision-making"
/// elsewhere or the second part usually stands in a compound. PDFium gives such a hyphen as U+0002
/// and drops the line break; other PDFs keep a hyphen (or a soft hyphen) and the line break.
String joinLineEndHyphens(String text) {
  final split = RegExp(r'(\p{L}+)(?:\u0002|[-\u00AD\u2010][ \t]*\n)[ \t]*(\p{L}+)', unicode: true);
  return text.replaceAllMapped(split, (m) {
    final a = m[1]!, b = m[2]!;
    final hyphenated = '$a-$b';
    if (_compoundEnds.contains(b.toLowerCase()) || text.contains(hyphenated)) return hyphenated;
    return '$a$b';
  });
}

/// Second parts that usually follow a hyphen ("decision-making", "evidence-based").
const _compoundEnds = {
  'based', 'making', 'maker', 'makers', 'oriented', 'related', 'driven', 'specific', 'level', 'term',
  'scale', 'wide', 'like', 'focused', 'centred', 'centered', 'owned', 'led', 'crafted', 'known',
  'free', 'intensive', 'efficient', 'sensitive', 'aware', 'dependent', 'reported', 'rated', 'sized',
  'made', 'friendly', 'enabled', 'powered', 'generated',
};

/// A voice of the device's speech engine.
class TtsVoice {
  TtsVoice({required this.name, required this.locale, this.identifier, this.quality = '', this.needsNetwork = false});

  factory TtsVoice.fromMap(Map<String, dynamic> m) => TtsVoice(
        name: '${m['name'] ?? ''}',
        locale: '${m['locale'] ?? ''}',
        identifier: m['identifier'] as String?,
        quality: '${m['quality'] ?? ''}',
        needsNetwork: m['network_required'] == '1' ||
            '${m['features'] ?? ''}'.contains('notInstalled'),
      );

  final String name;
  final String locale;
  final String? identifier;

  /// Apple: default / enhanced / premium. Android: very low … very high. Windows: none.
  final String quality;
  final bool needsNetwork;

  String get language => locale.split(RegExp('[-_]')).first.toLowerCase();
  String get key => identifier ?? '$name|$locale';

  /// Apple's joke voices and the old "Eloquence" voices (Eddy, Flo, Reed …) sound the most robotic.
  static const _novelty = {
    'Albert', 'Bad News', 'Bahh', 'Bells', 'Boing', 'Bubbles', 'Cellos', 'Wobble', 'Good News', 'Jester',
    'Organ', 'Superstar', 'Trinoids', 'Whisper', 'Zarvox', 'Fred', 'Junior', 'Kathy', 'Ralph',
  };
  bool get isNovelty => _novelty.contains(name);
  bool get isEloquence => (identifier ?? '').contains('eloquence');

  /// Siri's voices: listed on iOS too, but apps cannot read with them there (iOS falls back to its
  /// plainest voice), so the app leaves them out on iOS.
  bool get isSiri => (identifier ?? '').contains('siri');

  int get score => switch (quality) {
        'premium' || 'very high' => 4,
        'enhanced' || 'high' => 3,
        _ when isEloquence => 0,
        _ => 1,
      };

  String get label {
    final q = switch (score) {
      4 => ' · natural',
      3 => ' · good',
      0 => ' · robotic',
      _ => '',
    };
    // Siri voices are listed with generic names like "Stimme 2"; their identifier names them.
    final id = identifier ?? '';
    if (id.contains('.siri.')) return '${id.split('.').last} (Siri, $locale)$q';
    final short = name.replaceAll(RegExp(r'\s*\(.*\)$'), '');
    return '$short ($locale)$q';
  }

  Map<String, String> toMap() => {'name': name, 'locale': locale, 'identifier': ?identifier};
}

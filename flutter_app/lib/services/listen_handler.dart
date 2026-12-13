import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart';

import 'speaker.dart';

/// Shows what is being read on the lock screen and in Control Center, and lets the lock screen,
/// headphones and the car play, pause and skip: listening like a podcast with the app closed.
class ListenHandler extends BaseAudioHandler {
  ListenHandler(this.speaker) {
    speaker.addListener(_update);
    _update();
  }

  final Speaker speaker;
  // ignore: unused_field
  static AppLifecycleListener? _lifecycle; // kept for the app's lifetime
  String? _shown; // the paper and chapter on the lock screen now

  /// Connects [speaker] to the system's media controls (iOS only for now); quietly does nothing
  /// where that is not available.
  static Future<void> start(Speaker speaker) async {
    if (!Platform.isIOS) return;
    // the natural voice reads only with the app in front (see Speaker.setInBackground)
    _lifecycle = AppLifecycleListener(
      onStateChange: (s) =>
          speaker.setInBackground(s == AppLifecycleState.hidden || s == AppLifecycleState.paused),
    );
    try {
      await AudioService.init(
        builder: () => ListenHandler(speaker),
        config: const AudioServiceConfig(
          androidNotificationChannelId: 'ch.wilsmann.dbaResearch.listen',
          androidNotificationChannelName: 'Listening',
        ),
      );
    } catch (e) {
      debugPrint('Media controls not available: $e');
    }
  }

  void _update() {
    final s = speaker;
    final active = s.state != ListenState.idle;
    playbackState.add(PlaybackState(
      controls: active
          ? [
              MediaControl.skipToPrevious,
              s.state == ListenState.playing ? MediaControl.pause : MediaControl.play,
              MediaControl.skipToNext,
            ]
          : const [],
      systemActions: const {MediaAction.skipToPrevious, MediaAction.skipToNext},
      processingState: !active
          ? AudioProcessingState.idle
          : s.preparing
              ? AudioProcessingState.loading
              : AudioProcessingState.ready,
      playing: s.state == ListenState.playing,
    ));
    if (!active) {
      _shown = null;
      return;
    }
    final chapter = s.chapter?.title;
    final key = '${s.paperId}|${s.what.name}|$chapter';
    if (key == _shown) return;
    _shown = key;
    mediaItem.add(MediaItem(
      id: '${s.paperId}:${s.what.name}',
      title: s.title ?? 'Paper',
      artist: chapter ?? _label(s.what),
      album: 'DBA Companion',
    ));
  }

  static String _label(ListenWhat w) => switch (w) {
        ListenWhat.abstract => 'Abstract',
        ListenWhat.article => 'Article',
        ListenWhat.highlights => 'Highlights',
        ListenWhat.selection => 'Selection',
      };

  @override
  Future<void> play() async {
    if (speaker.state == ListenState.paused) await speaker.resume();
  }

  @override
  Future<void> pause() => speaker.pause();

  @override
  Future<void> stop() async {
    await speaker.stop();
    await super.stop();
  }

  @override
  Future<void> skipToNext() => speaker.nextParagraph();

  @override
  Future<void> skipToPrevious() => speaker.previousParagraph();

  @override
  Future<void> fastForward() => speaker.skip(1);

  @override
  Future<void> rewind() => speaker.skip(-1);
}

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../app_state.dart';
import '../data/library_db.dart';
import '../services/speaker.dart';

/// Reads a PDF from the device, with "listen" in the top bar. Highlights and notes come next.
class ReaderScreen extends StatelessWidget {
  const ReaderScreen({super.key, required this.app, required this.paper, required this.path});

  final AppState app;
  final Paper paper;
  final String path;

  Future<void> _listen(BuildContext context) async {
    if (app.speaker.isPlaying(paper.id, ListenWhat.article)) return app.speaker.stop();
    final text = await articleText(path);
    if (text.length < 200) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('This PDF has no readable text (it may be a scan).')));
      }
      return;
    }
    await app.speaker.play(id: paper.id, title: paper.title, what: ListenWhat.article, text: text);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(paper.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            ListenableBuilder(
              listenable: app.speaker,
              builder: (context, _) {
                final active = app.speaker.isPlaying(paper.id, ListenWhat.article);
                return IconButton(
                  tooltip: active ? 'Stop reading aloud' : 'Read aloud',
                  icon: Icon(active ? Icons.stop_circle_outlined : Icons.headphones),
                  onPressed: () => _listen(context),
                );
              },
            ),
          ],
        ),
        body: PdfViewer.file(path),
      );
}

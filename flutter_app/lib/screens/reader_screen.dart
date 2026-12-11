import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

/// Reads a PDF from the device. Highlights and notes from Mendeley come in the next step.
class ReaderScreen extends StatelessWidget {
  const ReaderScreen({super.key, required this.title, required this.path});

  final String title;
  final String path;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
        body: PdfViewer.file(path),
      );
}

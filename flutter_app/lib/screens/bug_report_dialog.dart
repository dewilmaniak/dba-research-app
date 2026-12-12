import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/bug_report.dart';

/// Takes a screenshot of the app as it is, asks what went wrong and opens the issue on GitHub.
Future<void> reportBug(BuildContext context) async {
  final png = await BugReports.capture(); // before the dialog covers the screen
  if (!context.mounted) return;
  await showDialog<void>(context: context, builder: (_) => _BugDialog(png: png));
}

class _BugDialog extends StatefulWidget {
  const _BugDialog({required this.png});

  final Uint8List? png;

  @override
  State<_BugDialog> createState() => _BugDialogState();
}

class _BugDialogState extends State<_BugDialog> {
  final _title = TextEditingController();
  final _text = TextEditingController();
  late bool _withScreenshot = widget.png != null;
  late bool _withErrors = BugReports.recentErrors.isNotEmpty;
  bool _busy = false;
  String? _failed; // why sending to the report service failed: GitHub is offered instead

  @override
  void dispose() {
    _title.dispose();
    _text.dispose();
    super.dispose();
  }

  bool get _direct => BugReports.endpoint.isNotEmpty && _failed == null;

  /// Sends the report to the developer's service; if that fails, offers GitHub instead.
  Future<void> _sendDirect() async {
    setState(() => _busy = true);
    try {
      final number = await BugReports.send(
        title: _title.text,
        description: _text.text,
        environment: await BugReports.environment(),
        screenshot: _withScreenshot ? widget.png : null,
        errors: _withErrors ? BugReports.recentErrors : const [],
      );
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context);
      messenger.showSnackBar(SnackBar(content: Text('Thank you! Bug report #$number sent.')));
    } on BugReportException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _failed = e.message;
        });
      }
    }
  }

  Future<void> _send() async {
    if (_direct) return _sendDirect();
    setState(() => _busy = true);
    String? saved;
    if (_withScreenshot && widget.png != null) {
      try {
        await Pasteboard.writeImage(widget.png);
      } catch (_) {} // no image clipboard here: the file is enough
      try {
        saved = (await BugReports.save(widget.png!)).path;
      } catch (_) {}
    }
    final url = BugReports.issueUrl(
      title: _title.text,
      description: _text.text,
      environment: await BugReports.environment(),
      screenshot: _withScreenshot && widget.png != null,
      errors: _withErrors ? BugReports.recentErrors : const [],
    );
    final opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    Navigator.pop(context);
    final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    messenger.showSnackBar(SnackBar(
      duration: const Duration(seconds: 10),
      content: Text(!opened
          ? 'Could not open the browser.'
          : _withScreenshot
              ? 'On GitHub: paste the screenshot with ${Platform.isMacOS ? 'Cmd' : 'Ctrl'}+V'
                  '${desktop && saved != null ? ' (also saved in Downloads)' : ''}, then press “Create”.'
              : 'On GitHub: check the report, then press “Create”.'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final sc = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Report a bug'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              controller: _title,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'In short', hintText: 'e.g. Grey screen while reading aloud'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              minLines: 3,
              maxLines: 8,
              decoration: const InputDecoration(
                  labelText: 'What happened?', hintText: 'What did you do, what did you expect, what happened instead?'),
            ),
            const SizedBox(height: 12),
            if (widget.png != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  decoration: BoxDecoration(border: Border.all(color: sc.outlineVariant)),
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: Opacity(opacity: _withScreenshot ? 1 : 0.35, child: Image.memory(widget.png!, fit: BoxFit.contain)),
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _withScreenshot,
                onChanged: (v) => setState(() => _withScreenshot = v ?? false),
                title: const Text('Add this screenshot'),
              ),
            ],
            if (BugReports.recentErrors.isNotEmpty)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _withErrors,
                onChanged: (v) => setState(() => _withErrors = v ?? false),
                title: Text('Add the last ${BugReports.recentErrors.length} error message'
                    '${BugReports.recentErrors.length == 1 ? '' : 's'}'),
              ),
            const SizedBox(height: 4),
            if (_failed != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('Could not send it: $_failed\nYou can report it on GitHub instead.',
                    style: t.bodySmall?.copyWith(color: sc.error)),
              ),
            Text(
              _direct
                  ? 'Goes only to the developer of DBA Companion, not to anyone else.'
                  : 'Opens a new issue on GitHub (you need a free GitHub account). It is public: check the '
                      'screenshot shows nothing private before you send it.',
              style: t.bodySmall?.copyWith(color: sc.onSurfaceVariant),
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton.icon(
          onPressed: _busy ? null : _send,
          icon: _busy && _direct
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(_direct ? Icons.send_rounded : Icons.open_in_new_rounded, size: 18),
          label: Text(_direct ? 'Send report' : 'Continue on GitHub'),
        ),
      ],
    );
  }
}

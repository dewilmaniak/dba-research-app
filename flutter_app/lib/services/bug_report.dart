import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Bug reports: a screenshot of the app and what went wrong.
///
/// They go to a small service of the developer's ([endpoint], bug-worker/ in this repo), which
/// files them as issues in a private GitHub repo: the GitHub token stays there, none is in the app,
/// and users need no GitHub account. If the service cannot be reached, the app opens GitHub's
/// "New issue" page of the public repo instead, filled in, for the user to send themself.
class BugReports {
  BugReports._();

  static const repo = 'dewilmaniak/dba-research-app';

  /// The bug report service (bug-worker/); empty: straight to GitHub.
  static const endpoint = 'https://dba-companion-bugs.privat-account.workers.dev';

  /// Around the whole app: what [capture] takes a picture of.
  static final boundary = GlobalKey();

  /// The section shown, for the report.
  static String section = 'Search';

  static final _errors = <String>[];

  /// The last errors of this session, newest last; the report includes them.
  static List<String> get recentErrors => List.unmodifiable(_errors);

  /// Keeps the app's errors for a report, then passes them on as before.
  static void watchErrors() {
    final flutter = FlutterError.onError;
    FlutterError.onError = (details) {
      _keep(details.exceptionAsString(), details.stack);
      flutter?.call(details);
    };
    final platform = ui.PlatformDispatcher.instance.onError;
    ui.PlatformDispatcher.instance.onError = (error, stack) {
      _keep('$error', stack);
      return platform?.call(error, stack) ?? false;
    };
  }

  static void _keep(String error, StackTrace? stack) {
    final top = (stack?.toString().split('\n') ?? const <String>[])
        .where((l) => l.contains('package:dba_research/'))
        .take(3)
        .map((l) => '    ${l.trim()}');
    final text = [error.split('\n').first, ...top].join('\n');
    if (_errors.isNotEmpty && _errors.last == text) return; // the same error over and over
    _errors.add(text);
    if (_errors.length > 5) _errors.removeAt(0);
  }

  /// A PNG of the app as it is now, or null when it cannot be taken.
  static Future<Uint8List?> capture() async {
    try {
      final render = boundary.currentContext?.findRenderObject();
      if (render is! RenderRepaintBoundary) return null;
      final image = await render.toImage(pixelRatio: 1.5);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return bytes?.buffer.asUint8List();
    } catch (e) {
      debugPrint('Screenshot failed: $e');
      return null;
    }
  }

  /// Saves the screenshot where the user finds it: Downloads on computers, else the app's documents.
  static Future<File> save(Uint8List png) async {
    final dir = (Platform.isMacOS || Platform.isWindows || Platform.isLinux)
        ? (await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory())
        : await getApplicationDocumentsDirectory();
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final name = 'DBA Companion bug ${now.year}-${two(now.month)}-${two(now.day)} '
        '${two(now.hour)}.${two(now.minute)}.${two(now.second)}.png';
    final file = File(p.join(dir.path, name));
    await file.writeAsBytes(png);
    return file;
  }

  /// Version, system and section, for the report.
  static Future<String> environment() async {
    String version;
    try {
      final info = await PackageInfo.fromPlatform();
      version = '${info.version} (${info.buildNumber})';
    } catch (_) {
      version = 'unknown';
    }
    return 'App ${version.trim()} · ${Platform.operatingSystem} ${Platform.operatingSystemVersion} · '
        'Dart ${Platform.version.split(' ').first} · screen: $section';
  }

  /// Sends the report to [endpoint]; the issue's number, or an exception saying what went wrong.
  static Future<int> send({
    required String title,
    required String description,
    required String environment,
    Uint8List? screenshot,
    List<String> errors = const [],
    http.Client? client,
    String to = endpoint,
  }) async {
    if (to.isEmpty) throw const BugReportException('No report service set.');
    final c = client ?? http.Client();
    try {
      final res = await c
          .post(Uri.parse('$to/report'),
              headers: {'content-type': 'application/json', 'x-app': 'dba-companion'},
              body: jsonEncode({
                'title': title.trim(),
                'description': description.trim(),
                'environment': environment,
                'errors': errors,
                if (screenshot != null) 'screenshot': base64Encode(screenshot),
              }))
          .timeout(const Duration(seconds: 40));
      final data = (() {
        try {
          return jsonDecode(res.body) as Map<String, dynamic>;
        } catch (_) {
          return const <String, dynamic>{};
        }
      })();
      if (res.statusCode == 201 && data['number'] is int) return data['number'] as int;
      throw BugReportException(data['error'] as String? ?? 'The report service answered ${res.statusCode}.');
    } on BugReportException {
      rethrow;
    } catch (e) {
      throw BugReportException('The report service cannot be reached ($e).');
    } finally {
      if (client == null) c.close();
    }
  }

  /// GitHub's "New issue" page with the report filled in.
  static Uri issueUrl({
    required String title,
    required String description,
    required String environment,
    required bool screenshot,
    List<String> errors = const [],
  }) {
    final body = StringBuffer()
      ..writeln('**What happened**')
      ..writeln(description.trim().isEmpty ? '_(no description)_' : description.trim())
      ..writeln();
    if (screenshot) {
      body
        ..writeln('**Screenshot**')
        ..writeln('<!-- Paste the screenshot here (Cmd+V / Ctrl+V): it is on the clipboard. '
            'Or drag in the PNG file the app saved. -->')
        ..writeln();
    }
    if (errors.isNotEmpty) {
      body
        ..writeln('**Recent errors**')
        ..writeln('```')
        ..writeln(errors.join('\n'))
        ..writeln('```')
        ..writeln();
    }
    body
      ..writeln('---')
      ..writeln('<sub>$environment · sent with Report bug</sub>');
    var text = body.toString();
    if (text.length > 6000) text = '${text.substring(0, 6000)}\n…'; // browsers refuse very long links
    return Uri.https('github.com', '/$repo/issues/new', {
      'title': title.trim().isEmpty ? 'Bug: ' : title.trim(),
      'body': text,
      'labels': 'bug',
    });
  }
}

class BugReportException implements Exception {
  const BugReportException(this.message);
  final String message;
  @override
  String toString() => message;
}

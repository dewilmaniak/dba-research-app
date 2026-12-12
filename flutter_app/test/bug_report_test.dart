import 'dart:convert';
import 'dart:typed_data';

import 'package:dba_research/services/bug_report.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the issue link fills in title, description, screenshot hint, errors and system', () {
    final url = BugReports.issueUrl(
      title: 'Grey screen',
      description: 'While reading aloud',
      environment: 'App 1.0.0 (1) · macos',
      screenshot: true,
      errors: ['No Overlay widget found.'],
    );
    expect(url.host, 'github.com');
    expect(url.path, '/dewilmaniak/dba-research-app/issues/new');
    expect(url.queryParameters['title'], 'Grey screen');
    expect(url.queryParameters['labels'], 'bug');
    final body = url.queryParameters['body']!;
    expect(body, contains('While reading aloud'));
    expect(body, contains('Paste the screenshot here'));
    expect(body, contains('No Overlay widget found.'));
    expect(body, contains('App 1.0.0 (1) · macos'));
  });

  test('without a screenshot or text the report still opens, and very long ones are cut', () {
    final url = BugReports.issueUrl(title: '', description: 'x' * 9000, environment: 'e', screenshot: false);
    expect(url.queryParameters['title'], 'Bug: ');
    expect(url.queryParameters['body']!, isNot(contains('Paste the screenshot')));
    expect(url.queryParameters['body']!.length, lessThan(6100));
  });

  test('send posts the report with the app header and returns the issue number', () async {
    late http.Request sent;
    final client = MockClient((r) async {
      sent = r;
      return http.Response('{"ok":true,"number":12}', 201);
    });
    final n = await BugReports.send(
        title: 'Grey', description: 'd', environment: 'e', screenshot: Uint8List.fromList([1, 2]),
        errors: ['E'], client: client, to: 'https://bugs.example');
    expect(n, 12);
    expect(sent.url.toString(), 'https://bugs.example/report');
    expect(sent.headers['x-app'], 'dba-companion');
    final body = jsonDecode(sent.body) as Map<String, dynamic>;
    expect(body['title'], 'Grey');
    expect(body['screenshot'], 'AQI=');
    expect(body['errors'], ['E']);
  });

  test('send says why it failed, so the dialog can offer GitHub', () async {
    final busy = MockClient((_) async => http.Response('{"error":"Too many reports."}', 429));
    await expectLater(
        BugReports.send(title: 't', description: '', environment: 'e', client: busy, to: 'https://b'),
        throwsA(predicate((e) => e is BugReportException && e.message == 'Too many reports.')));
    await expectLater(BugReports.send(title: 't', description: '', environment: 'e', to: ''),
        throwsA(isA<BugReportException>()));
  });
}

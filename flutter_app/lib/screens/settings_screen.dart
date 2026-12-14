import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'demo_banner.dart';
import '../services/demo.dart';
import '../api/ai.dart';

import '../api/mendeley_auth.dart';
import '../api/mendeley_errors.dart';
import '../app_state.dart';
import '../services/bug_report.dart';
import '../theme.dart';
import 'bug_report_dialog.dart';
import '../data/rankings.dart';
import '../services/secrets.dart';
import 'sign_in.dart';

/// Keys are entered by each person and kept in the device's keychain only.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.app});

  final AppState app;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Future<String?>? _mendeleyAccount; // asked once per visit of Settings
  static const _fields = {
    Secrets.mendeleyClientId: ('Mendeley app ID', false),
    Secrets.mendeleyClientSecret: ('Mendeley app secret', true),
    Secrets.scopusKey: ('Scopus API key', true),
    Secrets.scopusInstToken: ('Scopus institutional token (optional)', true),
    Secrets.openAlexKey: ('OpenAlex API key (optional, for paper sources)', true),
    Secrets.anthropicKey: ('Claude API key (Anthropic)', true),
    Secrets.openAiKey: ('OpenAI API key', true),
  };
  static const _aiKeys = {Secrets.anthropicKey, Secrets.openAiKey};
  final _controllers = {for (final k in _fields.keys) k: TextEditingController()};
  final _isSet = <String, bool>{};
  final _cleared = <String>{};
  var _saving = false;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    for (final e in _fields.entries) {
      final v = await app.secrets.read(e.key);
      _isSet[e.key] = v != null;
      // secrets are never shown again: an empty field means "keep the current value"
      _controllers[e.key]!.text = e.value.$2 ? '' : (v ?? '');
    }
    _cleared.clear();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final values = <String, String?>{};
    for (final e in _fields.entries) {
      final text = _controllers[e.key]!.text.trim();
      if (_cleared.contains(e.key)) {
        values[e.key] = null;
      } else if (!e.value.$2 || text.isNotEmpty) {
        values[e.key] = text;
      }
    }
    await app.saveKeys(values);
    for (final e in _prefDrafts.entries) {
      await app.setPref(e.key, e.value);
    }
    _prefDrafts.clear();
    await _load();
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Settings saved on this device.')));
  }

  Future<void> _importRanking(RankingKind kind) async {
    final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['csv', 'txt']);
    if (file == null) return;
    String msg;
    try {
      final n = await app.rankings.import(await file.readAsBytes(), kind, file.name);
      app.rankingsChanged();
      msg = '$n journals imported.';
    } on FormatException catch (e) {
      msg = e.message;
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Widget _prefField(String key, String label, String value, {int lines = 1, String? hint}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      key: ValueKey('$key:$value'),
      initialValue: value,
      autocorrect: lines > 1,
      minLines: lines,
      maxLines: lines == 1 ? 1 : lines + 4,
      decoration: InputDecoration(labelText: label, hintText: hint, alignLabelWithHint: lines > 1),
      onFieldSubmitted: (v) => app.setPref(key, v),
      onChanged: (v) => _prefDrafts[key] = v,
    ),
  );

  final _prefDrafts = <String, String>{};

  Widget _keyRow(MapEntry<String, (String, bool)> e) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      children: [
        Expanded(
          child: TextField(
            controller: _controllers[e.key],
            obscureText: e.value.$2,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: e.value.$1,
              hintText: _cleared.contains(e.key)
                  ? 'will be removed on save'
                  : (e.value.$2 && _isSet[e.key] == true ? '•••••• saved' : null),
            ),
            onChanged: (_) => setState(() => _cleared.remove(e.key)),
          ),
        ),
        const SizedBox(width: 8),
        TextButton(
          onPressed: _isSet[e.key] == true && !_cleared.contains(e.key)
              ? () => setState(() {
                  _cleared.add(e.key);
                  _controllers[e.key]!.clear();
                })
              : null,
          child: const Text('Remove'),
        ),
      ],
    ),
  );

  Future<void> _exportAi(BuildContext context) async {
    final origin = _boxOf(context);
    final fields = app.researchProfile.fieldList;
    final csv = app.aiResults.csv(fields);
    final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'Reviews'))..createSync(recursive: true);
    final d = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final file = File(p.join(dir.path, 'Screening and extraction ${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}${two(d.minute)}.csv'));
    await file.writeAsString('\uFEFF$csv', encoding: utf8); // the mark lets Excel read the letters right
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'text/csv')], sharePositionOrigin: origin));
  }

  Rect? _boxOf(BuildContext context) {
    final box = context.findRenderObject() as RenderBox?;
    return box == null ? null : box.localToGlobal(Offset.zero) & box.size;
  }

  Widget _aiGroup(TextTheme t) {
    final provider = app.aiProvider;
    final key = provider == AiProvider.claude ? Secrets.anthropicKey : Secrets.openAiKey;
    final screened = app.aiResults.all.where((r) => r.$2.containsKey('screening') || r.$2.containsKey('extraction')).length;
    return _group('AI', subtitle: 'With your own API key', [
      Text(
        'Highlights the passages that matter for your research, screens papers against your criteria, '
        'fills in your data extraction form and writes summaries. It uses your own Claude or OpenAI '
        'account: the text of the paper you work on is sent there, and the cost goes to that account.',
        style: t.bodySmall,
      ),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<AiProvider>(
          segments: [for (final v in AiProvider.values) ButtonSegment(value: v, label: Text(v.label))],
          selected: {provider},
          onSelectionChanged: (v) => app.setPref(Prefs.aiProvider, v.first.name),
        ),
      ),
      const SizedBox(height: 12),
      _keyRow(MapEntry(key, _fields[key]!)),
      if (provider == AiProvider.openai) _prefField(Prefs.openAiModel, 'OpenAI model', app.openAiModel),
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
        TextButton.icon(
          style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
          // the person's own browser, where they are signed in to the console
          onPressed: () => launchUrl(
              Uri.parse(provider == AiProvider.claude
                  ? 'https://platform.claude.com/settings/keys'
                  : 'https://platform.openai.com/api-keys'),
              mode: LaunchMode.externalApplication),
          icon: const Icon(Icons.open_in_new_rounded, size: 16),
          label: Text(provider == AiProvider.claude ? 'Create a Claude API key' : 'Create an OpenAI API key'),
        ),
        if (provider == AiProvider.claude) Text('  The app uses Claude Opus 5.5.', style: t.bodySmall),
      ]),
      const SizedBox(height: 16),
      Text('Your research', style: t.titleSmall),
      const SizedBox(height: 8),
      _prefField(Prefs.researchTopic, 'Research topic', app.researchProfile.topic, lines: 2),
      _prefField(Prefs.researchQuestions, 'Research questions', app.researchProfile.questions, lines: 3),
      _prefField(Prefs.inclusion, 'Inclusion criteria (one per line)', app.researchProfile.include, lines: 3,
          hint: 'Peer-reviewed journal article\nEmpirical study of SMEs'),
      _prefField(Prefs.exclusion, 'Exclusion criteria (one per line)', app.researchProfile.exclude, lines: 3,
          hint: 'Conference abstracts\nNot in English'),
      _prefField(Prefs.extractionFields, 'Data extraction form (one field per line)', app.researchProfile.fields, lines: 4),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
        Builder(
          builder: (context) => OutlinedButton.icon(
            onPressed: screened == 0 ? null : () => _exportAi(context),
            icon: const Icon(Icons.table_chart_outlined),
            label: Text('Export screening and extraction ($screened)'),
          ),
        ),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), toolbarHeight: 64),
      body: ListenableBuilder(
        listenable: app,
        builder: (context, _) => Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
              children: [
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.science_outlined),
                    title: Text(Demo.on ? 'Demo is on' : 'Try the demo'),
                    subtitle: Text(Demo.on
                        ? 'Sample library, search and AI answers. Your own data comes back when you leave.'
                        : 'Sample library, search and AI answers, without a Mendeley account or keys.'),
                    trailing: Demo.on
                        ? TextButton(onPressed: () => confirmLeaveDemo(context), child: const Text('Leave demo'))
                        : FilledButton.tonal(onPressed: () => startDemo(context), child: const Text('Start')),
                  ),
                ),
                if (MediaQuery.sizeOf(context).width < 760) ...[
             // phones have no sidebar: the supervisor link, if set, is here
             if (app.supervisorLink case final link?)
               Card(
                 child: ListTile(
                   leading: const Icon(Icons.event_note_rounded),
                   title: const Text('Log a meeting with your supervisor'),
                   subtitle: Text(link.host),
                   trailing: const Icon(Icons.north_east_rounded, size: 18),
                   onTap: () => launchUrl(link, mode: LaunchMode.externalApplication),
                 ),
               ),
             Card(
               child: ListTile(
                 leading: const Icon(Icons.bug_report_outlined),
                 title: const Text('Report a bug'),
                 subtitle: const Text('A screenshot and what went wrong, as an issue on GitHub'),
                 onTap: () {
                   BugReports.section = 'Settings';
                   reportBug(context);
                 },
               ),
             ),
             const SizedBox(height: 12),
           ],
           _group('Mendeley', [
                  if (app.signedIn)
                    Row(
                      children: [
                        Icon(Icons.check_circle_rounded, color: Theme.of(context).colorScheme.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FutureBuilder<String?>(
                            future: _mendeleyAccount ??= app.client.me().catchError((_) => null),
                            builder: (context, snap) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              const Text('Signed in to Mendeley'),
                              if (snap.data != null)
                                Text('as ${snap.data}',
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                            ]),
                          ),
                        ),
                        OutlinedButton(
                          onPressed: () async {
                            final waiting = app.pendingChanges;
                            if (waiting > 0) {
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: const Text('Sign out?'),
                                  content: Text(
                                    '$waiting change${waiting == 1 ? ' has' : 's have'} not reached Mendeley yet '
                                    '(highlights, notes or paper details). Signing out throws ${waiting == 1 ? 'it' : 'them'} away. '
                                    'Sync first while online to keep ${waiting == 1 ? 'it' : 'them'}.',
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(context, false),
                                      child: const Text('Cancel'),
                                    ),
                                    TextButton(
                                      onPressed: () => Navigator.pop(context, true),
                                      child: const Text('Sign out anyway'),
                                    ),
                                  ],
                                ),
                              );
                              if (ok != true) return;
                            }
                            await app.signOut();
                          },
                          child: const Text('Sign out'),
                        ),
                      ],
                    )
                  else if (app.configured)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton(
                        onPressed: () async {
                          try {
                            await signInToMendeley(context, app.auth);
                            await app.refreshLogin();
                          } on MendeleyException catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
                            }
                          }
                        },
                        child: const Text('Sign in to Mendeley'),
                      ),
                    ),
                  const SizedBox(height: 12),
                  Text.rich(
                    TextSpan(
                      children: [
                        const TextSpan(text: 'Register an app at '),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.baseline,
                          baseline: TextBaseline.alphabetic,
                          child: InkWell(
                            onTap: () => launchUrl(
                              Uri.parse('https://dev.mendeley.com/myapps.html'),
                              mode: LaunchMode.externalApplication,
                            ),
                            child: Text(
                              'dev.mendeley.com/myapps',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.primary,
                                decoration: TextDecoration.underline,
                              ),
                            ),
                          ),
                        ),
                        const TextSpan(text: ' with the flow "Authorization code" and the redirect URL '),
                      ],
                    ),
                  ),
                  SelectableText(redirectUri, style: const TextStyle(fontFamily: 'monospace')),
                  const SizedBox(height: 4),
                  Text(
                    'If you already use the DBA Research desktop app, the same app ID and secret work here.',
                    style: t.bodySmall,
                  ),
                ]),
                _group('Keys', subtitle: 'On this device only', [
                  Text('Secret fields stay empty: leave them empty to keep the saved value.', style: t.bodySmall),
                  const SizedBox(height: 12),
                  for (final e in _fields.entries)
                    if (!_aiKeys.contains(e.key)) _keyRow(e),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
                  ),
                ]),
                _aiGroup(t),
                _group('Journal rankings', [
                  Text(
                    'Import the AJG (ABS) and VHB-JOURQUAL lists as CSV files. They stay on this device and rate '
                    'search results and papers.',
                    style: t.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  for (final kind in RankingKind.values)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${kind == RankingKind.ajg ? 'AJG / ABS' : 'VHB-JOURQUAL'}: '
                              '${(kind == RankingKind.ajg ? app.rankings.ajg : app.rankings.vhb).journals} journals',
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _importRanking(kind),
                            icon: const Icon(Icons.upload_file),
                            label: const Text('Import CSV…'),
                          ),
                        ],
                      ),
                    ),
                  for (final err in app.rankings.errors)
                    Text(err, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ]),
                _group('Offline', [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Keep all Mendeley PDFs on this device'),
                    subtitle: const Text(
                      'After each sync, PDFs that are not here yet are downloaded, so you can read and '
                      'listen to every paper without internet.',
                    ),
                    value: app.keepPdfsOffline,
                    onChanged: app.setKeepPdfsOffline,
                  ),
                ]),
                _group('Adding papers', [
                  const SizedBox(height: 4),
                  _prefField(Prefs.mendeleyFolder, 'Mendeley folder for new papers', app.mendeleyFolder),
                  _prefField(Prefs.unpaywallEmail, 'E-mail for Unpaywall (finds free PDFs)', app.unpaywallEmail),
                  _prefField(Prefs.libraryLink, 'Library search link ({doi} is filled in)', app.libraryLinkTemplate,
                      hint: 'e.g. https://yourlibrary.example/search?q={doi}'),
                  Text(
                    'The library link opens your university library for papers without a free PDF; without one, '
                    'the publisher\'s page opens. If the app cannot get the PDF there, it opens your browser and '
                    'picks the download up from Downloads.',
                    style: t.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  _prefField(Prefs.supervisorLink, 'Supervisor meeting link (optional)',
                      app.prefs.getString(Prefs.supervisorLink) ?? '',
                      hint: 'Your university\'s page for logging supervisor meetings'),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _group(String title, List<Widget> children, {String? subtitle}) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Section(
      title: title,
      subtitle: subtitle,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    ),
  );
}

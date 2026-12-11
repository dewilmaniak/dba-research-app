import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/mendeley_auth.dart';
import '../api/mendeley_errors.dart';
import '../app_state.dart';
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
  static const _fields = {
    Secrets.mendeleyClientId: ('Mendeley app ID', false),
    Secrets.mendeleyClientSecret: ('Mendeley app secret', true),
    Secrets.scopusKey: ('Scopus API key', true),
    Secrets.scopusInstToken: ('Scopus institutional token (optional)', true),
  };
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
    await _load();
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Settings saved on this device.')));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: app,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('Mendeley', style: t.titleLarge),
            const SizedBox(height: 8),
            if (app.signedIn)
              Row(children: [
                const Icon(Icons.check_circle, color: Colors.green),
                const SizedBox(width: 8),
                const Expanded(child: Text('Signed in to Mendeley')),
                OutlinedButton(onPressed: app.signOut, child: const Text('Sign out')),
              ])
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
            Text.rich(TextSpan(children: [
              const TextSpan(text: 'Register an app at '),
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: InkWell(
                  onTap: () => launchUrl(Uri.parse('https://dev.mendeley.com/myapps.html'),
                      mode: LaunchMode.externalApplication),
                  child: Text('dev.mendeley.com/myapps',
                      style: TextStyle(color: Theme.of(context).colorScheme.primary, decoration: TextDecoration.underline)),
                ),
              ),
              const TextSpan(text: ' with the flow "Authorization code" and the redirect URL '),
            ])),
            SelectableText(redirectUri, style: const TextStyle(fontFamily: 'monospace')),
            const SizedBox(height: 4),
            Text('If you already use the DBA Research desktop app, the same app ID and secret work here.',
                style: t.bodySmall),
            const SizedBox(height: 20),
            Text('Keys', style: t.titleLarge),
            Text('Saved on this device only. Secret fields stay empty: leave them empty to keep the saved value.',
                style: t.bodySmall),
            const SizedBox(height: 12),
            for (final e in _fields.entries)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _controllers[e.key],
                      obscureText: e.value.$2,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: e.value.$1,
                        border: const OutlineInputBorder(),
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
                ]),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
            ),
            const SizedBox(height: 8),
            Text('Scopus search arrives in a later version; the key is kept for it.', style: t.bodySmall),
          ],
        ),
      ),
    );
  }
}

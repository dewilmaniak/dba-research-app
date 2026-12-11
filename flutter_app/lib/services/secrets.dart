import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Keys and logins. Each user enters their own Scopus key and Mendeley app ID and secret in
/// Settings, as in the desktop app: nothing is built into the app.
///
/// iOS, Android and Windows keep them in the system's keychain / keystore / credential store.
/// On macOS the keychain asks for the login password (or never answers) for apps that are not
/// signed with a Developer ID, so they go into a file that only this user can read, inside the
/// app's own sandbox container: the same protection as the `.env` file of the desktop app.
class Secrets {
  Secrets([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage(),
        _useFile = storage == null && Platform.isMacOS;

  final FlutterSecureStorage _storage;
  final bool _useFile;
  File? _file;

  static const scopusKey = 'scopus_api_key';
  static const scopusInstToken = 'scopus_insttoken';
  static const mendeleyClientId = 'mendeley_client_id';
  static const mendeleyClientSecret = 'mendeley_client_secret';
  static const mendeleyToken = 'mendeley_token';

  Future<String?> read(String key) async {
    final v = _useFile ? (await _readFile())[key] : await _storage.read(key: key);
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> write(String key, String? value) async {
    final remove = value == null || value.isEmpty;
    if (!_useFile) {
      return remove ? _storage.delete(key: key) : _storage.write(key: key, value: value);
    }
    final all = await _readFile();
    remove ? all.remove(key) : all[key] = value;
    final f = await _secretsFile();
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(all), flush: true);
    await Process.run('chmod', ['600', tmp.path]);
    await tmp.rename(f.path);
  }

  Future<File> _secretsFile() async =>
      _file ??= File(p.join((await getApplicationSupportDirectory()).path, 'secrets.json'));

  Future<Map<String, String>> _readFile() async {
    final f = await _secretsFile();
    if (!f.existsSync()) return {};
    return (jsonDecode(await f.readAsString()) as Map).cast<String, String>();
  }
}

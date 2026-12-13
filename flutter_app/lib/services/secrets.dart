import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Keys and logins. Each user enters their own Scopus key and Mendeley app ID and secret in
/// Settings, as in the desktop app: nothing is built into the app.
///
/// They live in the system's keychain / keystore / credential store. On Apple devices the API
/// keys are stored as iCloud Keychain items, so entering them once on the Mac, iPhone or iPad is
/// enough: Apple syncs them end-to-end encrypted, no server of ours is involved. The Mendeley login
/// stays on each device (each device signs in once), because two devices renewing one login would
/// cancel each other out.
///
/// A Mac build that is not signed with the developer team cannot use the keychain; it falls back
/// to a file inside the app's sandbox container that only this user can read.
class Secrets {
  Secrets([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage(),
        _apple = storage == null && (Platform.isMacOS || Platform.isIOS);

  final FlutterSecureStorage _storage;
  final bool _apple;
  bool _keychainBroken = false; // macOS build without the team signature
  File? _file;

  static const scopusKey = 'scopus_api_key';
  static const scopusInstToken = 'scopus_insttoken';
  static const mendeleyClientId = 'mendeley_client_id';
  static const mendeleyClientSecret = 'mendeley_client_secret';
  static const mendeleyToken = 'mendeley_token';
  static const openAlexKey = 'openalex_api_key';
  static const anthropicKey = 'anthropic_api_key';
  static const openAiKey = 'openai_api_key';

  /// Shared through iCloud Keychain across the user's Apple devices.
  static const synced = {scopusKey, scopusInstToken, mendeleyClientId, mendeleyClientSecret, openAlexKey, anthropicKey, openAiKey};

  static const _syncedIos = IOSOptions(synchronizable: true, accessibility: KeychainAccessibility.first_unlock);
  static const _localIos = IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device);
  static const _syncedMac = MacOsOptions(synchronizable: true, accessibility: KeychainAccessibility.first_unlock);
  static const _localMac = MacOsOptions(accessibility: KeychainAccessibility.first_unlock_this_device);

  IOSOptions _ios(String key) => synced.contains(key) ? _syncedIos : _localIos;
  MacOsOptions _mac(String key) => synced.contains(key) ? _syncedMac : _localMac;

  Future<String?> _kcRead(String key) => _apple
      ? _storage.read(key: key, iOptions: _ios(key), mOptions: _mac(key))
      : _storage.read(key: key);

  Future<void> _kcWrite(String key, String? value) {
    if (value == null) {
      return _apple ? _storage.delete(key: key, iOptions: _ios(key), mOptions: _mac(key)) : _storage.delete(key: key);
    }
    return _apple
        ? _storage.write(key: key, value: value, iOptions: _ios(key), mOptions: _mac(key))
        : _storage.write(key: key, value: value);
  }

  /// The demo's keys, while the demo is on: the person's own keys are neither read nor changed.
  static Map<String, String>? demoValues;

  Future<String?> read(String key) async {
    if (demoValues case final demo?) return demo[key];
    String? v;
    if (!_keychainBroken) {
      try {
        v = await _kcRead(key);
        if (v == null && Platform.isMacOS && _apple) v = await _moveFromFile(key);
      } on PlatformException catch (e) {
        _fallBack(e);
      }
    }
    if (_keychainBroken) v = (await _readFile())[key];
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> write(String key, String? value) async {
    final v = (value == null || value.isEmpty) ? null : value;
    if (demoValues case final demo?) {
      v == null ? demo.remove(key) : demo[key] = v;
      return;
    }
    if (!_keychainBroken) {
      try {
        await _kcWrite(key, v);
        if (Platform.isMacOS && _apple) await _writeFile(key, null); // no stale copy in the old file
        return;
      } on PlatformException catch (e) {
        _fallBack(e);
      }
    }
    await _writeFile(key, v);
  }

  void _fallBack(PlatformException e) {
    if (!Platform.isMacOS) throw e;
    debugPrint('Keychain not available (${e.code}): keys stay in the app container');
    _keychainBroken = true;
  }

  /// Earlier Mac versions kept the keys in a file: move a key into the keychain on first use.
  Future<String?> _moveFromFile(String key) async {
    final v = (await _readFile())[key];
    if (v == null) return null;
    await _kcWrite(key, v);
    if (await _kcRead(key) == v) await _writeFile(key, null);
    return v;
  }

  Future<File> _secretsFile() async =>
      _file ??= File(p.join((await getApplicationSupportDirectory()).path, 'secrets.json'));

  Future<Map<String, String>> _readFile() async {
    final f = await _secretsFile();
    if (!f.existsSync()) return {};
    return (jsonDecode(await f.readAsString()) as Map).cast<String, String>();
  }

  Future<void> _writeFile(String key, String? value) async {
    final f = await _secretsFile();
    if (value == null && !f.existsSync()) return;
    final all = await _readFile();
    if (value == null && !all.containsKey(key)) return;
    value == null ? all.remove(key) : all[key] = value;
    if (all.isEmpty) {
      await f.delete();
      return;
    }
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(all), flush: true);
    await Process.run('chmod', ['600', tmp.path]);
    await tmp.rename(f.path);
  }
}

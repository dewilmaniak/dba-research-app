import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'api/mendeley_auth.dart';
import 'api/mendeley_client.dart';
import 'api/mendeley_errors.dart';
import 'data/library_db.dart';
import 'services/secrets.dart';

/// Everything the screens share: keys, the Mendeley login and the offline library.
class AppState extends ChangeNotifier {
  AppState({required this.secrets, required this.auth, required this.client, required this.library});

  static Future<AppState> create() async {
    final secrets = Secrets();
    final auth = MendeleyAuth(secrets);
    final dir = await getApplicationSupportDirectory();
    final state = AppState(
      secrets: secrets,
      auth: auth,
      client: MendeleyClient(auth),
      library: LibraryDb.open(dir.path),
    );
    await state.refreshLogin();
    return state;
  }

  final Secrets secrets;
  final MendeleyAuth auth;
  final MendeleyClient client;
  final LibraryDb library;

  bool configured = false;
  bool signedIn = false;
  bool syncing = false;

  /// Bumped after every sync so lists reload.
  int libraryVersion = 0;

  Future<void> refreshLogin() async {
    configured = await auth.configured;
    signedIn = await auth.signedIn;
    notifyListeners();
  }

  Future<SyncResult> sync() async {
    syncing = true;
    notifyListeners();
    try {
      final r = await library.sync(client);
      libraryVersion++;
      return r;
    } on NotSignedIn {
      await refreshLogin();
      rethrow;
    } finally {
      syncing = false;
      notifyListeners();
    }
  }

  Future<void> signOut() async {
    await auth.signOut();
    library.clear(); // the local copy belongs to the account that signed out
    libraryVersion++;
    await refreshLogin();
  }

  /// Saving a different Mendeley app ID or secret signs out: the login belongs to the old app.
  Future<void> saveKeys(Map<String, String?> values) async {
    var mendeleyChanged = false;
    for (final e in values.entries) {
      if (e.key == Secrets.mendeleyClientId || e.key == Secrets.mendeleyClientSecret) {
        if (await secrets.read(e.key) != (e.value?.isEmpty == true ? null : e.value)) mendeleyChanged = true;
      }
      await secrets.write(e.key, e.value?.trim());
    }
    if (mendeleyChanged && signedIn) {
      await signOut();
    } else {
      await refreshLogin();
    }
  }
}

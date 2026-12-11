import 'package:dba_research/services/secrets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Runs on a real device or the Mac: keys must survive in the platform's keychain / keystore.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('keys are saved, read back and removed in the keychain', (_) async {
    const key = 'integration_test_probe';
    final secrets = Secrets();
    await secrets.write(key, 'value-1');
    expect(await Secrets().read(key), 'value-1'); // a fresh instance reads the stored value
    await secrets.write(key, null);
    expect(await secrets.read(key), isNull);
  });
}

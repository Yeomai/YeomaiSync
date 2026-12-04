import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yeomai_sync/api/credential_store.dart';
import 'package:yeomai_sync/platform/device_identity.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('stores and clears the session token in local preferences', () async {
    final store = CredentialStore();

    expect(await store.read(), isNull);

    await store.write('session-token');
    expect(await store.read(), 'session-token');

    await store.clear();
    expect(await store.read(), isNull);
  });

  test('persists a custom current-device name', () async {
    final identity = await DeviceIdentity.load();
    expect(identity.name, isNotEmpty);

    final updated = await DeviceIdentity.updateName('a123');
    expect(updated.id, identity.id);
    expect(updated.name, 'a123');
    expect((await DeviceIdentity.load()).name, 'a123');
  });
}

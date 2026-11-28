import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yeomai_sync/api/credential_store.dart';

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
}

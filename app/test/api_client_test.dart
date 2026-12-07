import 'package:flutter_test/flutter_test.dart';
import 'package:yeomai_sync/api/api_client.dart';

void main() {
  test('keeps the deployment base path in the web server URL', () {
    expect(
      ApiClient.serverUrlFromPage(
        Uri.parse('https://nas.example.com/app/yeomai-sync/'),
      ),
      'https://nas.example.com/app/yeomai-sync',
    );
    expect(
      ApiClient.serverUrlFromPage(Uri.parse('https://sync.example.com/')),
      'https://sync.example.com',
    );
  });
}

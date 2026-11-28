import 'package:flutter_test/flutter_test.dart';
import 'package:yeomai_sync/platform/browser_environment_base.dart';

void main() {
  test('detects mainstream desktop browsers', () {
    expect(
      describeBrowserUserAgent(
        'Mozilla/5.0 Chrome/140.0.0.0 Safari/537.36',
        maxTouchPoints: 0,
      ).label,
      'Chrome 桌面端',
    );
    expect(
      describeBrowserUserAgent(
        'Mozilla/5.0 Chrome/140.0.0.0 Safari/537.36 Edg/140.0.0.0',
        maxTouchPoints: 0,
      ).label,
      'Edge 桌面端',
    );
    expect(
      describeBrowserUserAgent(
        'Mozilla/5.0 Version/18.0 Safari/605.1.15',
        maxTouchPoints: 0,
      ).label,
      'Safari 桌面端',
    );
  });

  test('detects mobile browsers', () {
    expect(
      describeBrowserUserAgent(
        'Mozilla/5.0 (Linux; Android 15) Chrome/140.0 Mobile Safari/537.36',
        maxTouchPoints: 5,
      ).label,
      'Chrome 移动端',
    );
    expect(
      describeBrowserUserAgent(
        'Mozilla/5.0 (iPhone) Version/18.0 Mobile/15E148 Safari/604.1',
        maxTouchPoints: 5,
      ).label,
      'Safari 移动端',
    );
    expect(
      describeBrowserUserAgent(
        'Mozilla/5.0 (Macintosh) Version/18.0 Safari/605.1.15',
        maxTouchPoints: 5,
      ).label,
      'Safari 移动端',
    );
  });

  test('falls back to unknown web client', () {
    final browser = describeBrowserUserAgent(
      'CustomWebView/1.0',
      maxTouchPoints: 0,
    );
    expect(browser.label, '未知网页端');
    expect(browser.platform, 'web_unknown');
  });
}


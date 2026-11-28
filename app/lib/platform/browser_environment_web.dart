import 'package:web/web.dart' as web;

import 'browser_environment_base.dart';

BrowserEnvironment? currentBrowserEnvironment() {
  return describeBrowserUserAgent(
    web.window.navigator.userAgent,
    maxTouchPoints: web.window.navigator.maxTouchPoints,
  );
}


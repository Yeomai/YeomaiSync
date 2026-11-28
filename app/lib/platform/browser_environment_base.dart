class BrowserEnvironment {
  const BrowserEnvironment({
    required this.label,
    required this.platform,
  });

  final String label;
  final String platform;
}

BrowserEnvironment describeBrowserUserAgent(
  String userAgent, {
  required int maxTouchPoints,
}) {
  final ua = userAgent.toLowerCase();
  final tabletOrPhone =
      ua.contains('iphone') ||
      ua.contains('ipod') ||
      ua.contains('android') ||
      ua.contains('mobile') ||
      (ua.contains('macintosh') && maxTouchPoints > 1);
  final mode = tabletOrPhone ? 'mobile' : 'desktop';
  final modeLabel = tabletOrPhone ? '移动端' : '桌面端';

  if (ua.contains('edg/') ||
      ua.contains('edga/') ||
      ua.contains('edgios/') ||
      ua.contains('edge/')) {
    return BrowserEnvironment(
      label: 'Edge $modeLabel',
      platform: 'web_edge_$mode',
    );
  }
  if (ua.contains('opr/') || ua.contains('opios/') || ua.contains('opera mini')) {
    return BrowserEnvironment(
      label: 'Opera $modeLabel',
      platform: 'web_opera_$mode',
    );
  }
  if (ua.contains('crios/') || ua.contains('chrome/') || ua.contains('chromium/')) {
    return BrowserEnvironment(
      label: 'Chrome $modeLabel',
      platform: 'web_chrome_$mode',
    );
  }
  if (ua.contains('fxios/') || ua.contains('firefox/')) {
    return BrowserEnvironment(
      label: 'Firefox $modeLabel',
      platform: 'web_firefox_$mode',
    );
  }
  if (ua.contains('safari/') && ua.contains('version/')) {
    return BrowserEnvironment(
      label: 'Safari $modeLabel',
      platform: 'web_safari_$mode',
    );
  }
  return const BrowserEnvironment(
    label: '未知网页端',
    platform: 'web_unknown',
  );
}


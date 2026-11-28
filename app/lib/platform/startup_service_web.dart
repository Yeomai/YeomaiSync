class StartupService {
  static bool get supported => false;

  static Future<bool> isEnabled() async => false;

  static Future<bool> setEnabled(bool enabled) async => false;
}


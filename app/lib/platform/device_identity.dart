import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'browser_environment.dart';

class DeviceIdentity {
  const DeviceIdentity({
    required this.id,
    required this.name,
    required this.platform,
  });

  final String id;
  final String name;
  final String platform;

  static const _customNameKey = 'device_custom_name';

  static Future<DeviceIdentity> load() async {
    final preferences = await SharedPreferences.getInstance();
    var id = preferences.getString('device_id');
    if (id == null) {
      id = const Uuid().v4();
      await preferences.setString('device_id', id);
    }
    final browser = currentBrowserEnvironment();
    final platform = kIsWeb
        ? browser?.platform ?? 'web_unknown'
        : defaultTargetPlatform.name.toLowerCase();
    final suffix = id.replaceAll('-', '').substring(0, 6).toUpperCase();
    final customName = preferences.getString(_customNameKey)?.trim();
    return DeviceIdentity(
      id: id,
      name: customName != null && customName.isNotEmpty
          ? customName
          : suffix,
      platform: platform,
    );
  }

  static Future<DeviceIdentity> updateName(String value) async {
    final name = value.trim();
    if (name.isEmpty) throw const FormatException('设备名称不能为空');
    if (name.length > 100) throw const FormatException('设备名称不能超过 100 个字符');
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_customNameKey, name);
    return load();
  }
}


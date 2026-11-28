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
    final platformLabel = switch (defaultTargetPlatform) {
      TargetPlatform.macOS => 'macOS',
      TargetPlatform.windows => 'Windows',
      TargetPlatform.android => 'Android',
      TargetPlatform.iOS => 'iOS',
      _ => kIsWeb ? '网页浏览器' : '桌面设备',
    };
    final suffix = id.replaceAll('-', '').substring(0, 6).toUpperCase();
    return DeviceIdentity(
      id: id,
      name: kIsWeb
          ? '${browser?.label ?? '未知网页端'} · $suffix'
          : '$platformLabel · $suffix',
      platform: platform,
    );
  }
}


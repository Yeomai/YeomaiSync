class LoginSession {
  const LoginSession({
    required this.id,
    required this.deviceName,
    required this.platform,
    required this.createdAt,
    required this.expiresAt,
    required this.lastSeenAt,
    required this.current,
    required this.online,
  });

  final String id;
  final String? deviceName;
  final String? platform;
  final DateTime createdAt;
  final DateTime expiresAt;
  final DateTime? lastSeenAt;
  final bool current;
  final bool online;

  factory LoginSession.fromJson(Map<String, dynamic> json) {
    DateTime? optionalDate(Object? value) =>
        value is String ? DateTime.parse(value).toLocal() : null;
    return LoginSession(
      id: json['id'] as String,
      deviceName: json['deviceName'] as String?,
      platform: json['platform'] as String?,
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
      expiresAt: DateTime.parse(json['expiresAt'] as String).toLocal(),
      lastSeenAt: optionalDate(json['lastSeenAt']),
      current: json['current'] as bool? ?? false,
      online: json['online'] as bool? ?? false,
    );
  }
}


enum LocalNetworkState {
  checking,
  available,
  onlineOnly,
  unsupported,
  permissionDenied,
  trustExpired,
}

class DevicePresence {
  const DevicePresence({
    required this.id,
    required this.name,
    required this.platform,
    required this.online,
    required this.current,
    required this.lastSeenAt,
    required this.publicKey,
    required this.keyGeneration,
    this.localNetwork = LocalNetworkState.onlineOnly,
    this.host,
    this.port,
    this.tlsFingerprint,
    this.trustedAt,
  });

  final String id;
  final String? name;
  final String? platform;
  final bool online;
  final bool current;
  final DateTime? lastSeenAt;
  final String? publicKey;
  final int? keyGeneration;
  final LocalNetworkState localNetwork;
  final String? host;
  final int? port;
  final String? tlsFingerprint;
  final DateTime? trustedAt;

  bool get directCapable =>
      !current &&
      online &&
      publicKey != null &&
      localNetwork == LocalNetworkState.available &&
      host != null &&
      port != null;

  bool get isWeb =>
      platform == 'web' || (platform?.startsWith('web_') ?? false);

  factory DevicePresence.fromJson(Map<String, dynamic> json) {
    return DevicePresence(
      id: json['id'] as String,
      name: json['name'] as String?,
      platform: json['platform'] as String?,
      online: json['online'] as bool? ?? false,
      current: json['current'] as bool? ?? false,
      lastSeenAt: json['lastSeenAt'] is String
          ? DateTime.parse(json['lastSeenAt'] as String).toLocal()
          : null,
      publicKey: json['publicKey'] as String?,
      keyGeneration: (json['keyGeneration'] as num?)?.toInt(),
    );
  }

  DevicePresence copyWith({
    bool? online,
    bool? current,
    DateTime? lastSeenAt,
    String? publicKey,
    int? keyGeneration,
    LocalNetworkState? localNetwork,
    String? host,
    int? port,
    String? tlsFingerprint,
    DateTime? trustedAt,
  }) {
    return DevicePresence(
      id: id,
      name: name,
      platform: platform,
      online: online ?? this.online,
      current: current ?? this.current,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      publicKey: publicKey ?? this.publicKey,
      keyGeneration: keyGeneration ?? this.keyGeneration,
      localNetwork: localNetwork ?? this.localNetwork,
      host: host ?? this.host,
      port: port ?? this.port,
      tlsFingerprint: tlsFingerprint ?? this.tlsFingerprint,
      trustedAt: trustedAt ?? this.trustedAt,
    );
  }
}

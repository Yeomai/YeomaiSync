import '../model/device_presence.dart';

class Microphone {
  static final instance = Microphone();
  bool get active => false;
  void configure(String id, String url, String? token) {}
  void update(List<DevicePresence> devices) {}
  void enableRelay() {}
  void reset() {}
}

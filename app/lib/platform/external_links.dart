import 'package:url_launcher/url_launcher.dart';

const appVersion = '1.0.4+4';

final releasePageUri = Uri.parse(
  'https://github.com/Yeomai/YeomaiSync/releases',
);

Future<void> openReleasePage() async {
  final opened = await launchUrl(
    releasePageUri,
    mode: LaunchMode.externalApplication,
  );
  if (!opened) throw StateError('无法打开版本发布页面');
}

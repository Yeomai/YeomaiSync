import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart' show BrowserContextMenu;
import 'package:material_ui/material_ui.dart';

import 'platform/desktop_shell.dart';
import 'sync/sync_controller.dart';
import 'ui/home_screen.dart';
import 'ui/login_screen.dart';
import 'ui/theme.dart';
import 'ui/theme_controller.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) await BrowserContextMenu.disableContextMenu();
  PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
  try {
    await DesktopShell.initialize(args);
  } catch (error, stackTrace) {
    debugPrint('Desktop shell initialization failed: $error\n$stackTrace');
  }
  runApp(const ProviderScope(child: YeomaiApp()));
}

class YeomaiApp extends ConsumerWidget {
  const YeomaiApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = ref.watch(themePaletteProvider);
    return MaterialApp(
      title: 'YeomaiSync',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light, palette: palette),
      darkTheme: buildAppTheme(Brightness.dark, palette: palette),
      themeMode: ref.watch(themeModeProvider),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const _Entry(),
    );
  }
}

class _Entry extends ConsumerWidget {
  const _Entry();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(syncControllerProvider);
    if (!state.bootstrapped) {
      return const Scaffold(
        body: Center(
          child: SizedBox.square(
            dimension: 28,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
        ),
      );
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      child: state.loggedIn
          ? const HomeScreen(key: ValueKey('home'))
          : const LoginScreen(key: ValueKey('login')),
    );
  }
}

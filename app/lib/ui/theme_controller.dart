import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme.dart';

final themeModeProvider = NotifierProvider<ThemeModeController, ThemeMode>(
  ThemeModeController.new,
);

final themePaletteProvider =
    NotifierProvider<ThemePaletteController, AppPalette>(
      ThemePaletteController.new,
    );

class ThemeModeController extends Notifier<ThemeMode> {
  static const _key = 'theme_mode';

  @override
  ThemeMode build() {
    Future<void>.microtask(_restore);
    return ThemeMode.light;
  }

  Future<void> _restore() async {
    final preferences = await SharedPreferences.getInstance();
    state = preferences.getString(_key) == 'dark'
        ? ThemeMode.dark
        : ThemeMode.light;
  }

  Future<void> setMode(ThemeMode mode) async {
    state = mode;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _key,
      mode == ThemeMode.dark ? 'dark' : 'light',
    );
  }
}

class ThemePaletteController extends Notifier<AppPalette> {
  static const _key = 'theme_palette';

  @override
  AppPalette build() {
    Future<void>.microtask(_restore);
    return AppPalette.blue;
  }

  Future<void> _restore() async {
    final preferences = await SharedPreferences.getInstance();
    state = preferences.getString(_key) == 'teal'
        ? AppPalette.teal
        : AppPalette.blue;
  }

  Future<void> setPalette(AppPalette palette) async {
    state = palette;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_key, palette.name);
  }
}

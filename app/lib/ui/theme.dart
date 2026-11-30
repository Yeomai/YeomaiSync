import 'package:material_ui/material_ui.dart';

const appSeed = Color(0xFF0F766E);
const blueSeed = Color(0xFF2563EB);

enum AppPalette { teal, blue }

extension AppPaletteColor on AppPalette {
  Color get seed => this == AppPalette.blue ? blueSeed : appSeed;
}

ThemeData buildAppTheme(
  Brightness brightness, {
  AppPalette palette = AppPalette.blue,
}) {
  final dark = brightness == Brightness.dark;
  final blue = palette == AppPalette.blue;
  final seed = palette.seed;
  final scheme = ColorScheme.fromSeed(seedColor: seed, brightness: brightness)
      .copyWith(
        primary: seed,
        secondary: blue ? const Color(0xFF0891B2) : const Color(0xFFD97706),
        surface: dark
            ? Color(blue ? 0xFF151D30 : 0xFF182321)
            : const Color(0xFFFFFFFF),
        onSurface: dark
            ? Color(blue ? 0xFFE8EEFF : 0xFFE6F0EE)
            : Color(blue ? 0xFF172554 : 0xFF173331),
      );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: dark
        ? Color(blue ? 0xFF0B1020 : 0xFF0F1514)
        : Color(blue ? 0xFFF4F7FF : 0xFFF4F7F6),
    visualDensity: VisualDensity.standard,
  );
  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      headlineSmall: base.textTheme.headlineSmall?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
      ),
      titleMedium: base.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
      bodyMedium: base.textTheme.bodyMedium?.copyWith(height: 1.45),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? Color(blue ? 0xFF1A243B : 0xFF1D2A27) : Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: seed, width: 1.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(44, 44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}

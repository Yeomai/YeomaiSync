import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yeomai_sync/ui/theme.dart';

void main() {
  test('teal palette keeps the shared color seed', () {
    final light = buildAppTheme(Brightness.light, palette: AppPalette.teal);
    final dark = buildAppTheme(Brightness.dark, palette: AppPalette.teal);

    expect(light.brightness, Brightness.light);
    expect(dark.brightness, Brightness.dark);
    expect(light.colorScheme.primary, appSeed);
    expect(dark.colorScheme.primary, appSeed);
    expect(light.scaffoldBackgroundColor, isNot(dark.scaffoldBackgroundColor));
  });

  test('blue palette keeps its seed in light and dark modes', () {
    final light = buildAppTheme(Brightness.light, palette: AppPalette.blue);
    final dark = buildAppTheme(Brightness.dark, palette: AppPalette.blue);

    expect(light.colorScheme.primary, blueSeed);
    expect(dark.colorScheme.primary, blueSeed);
    expect(light.scaffoldBackgroundColor, isNot(dark.scaffoldBackgroundColor));
  });

  test('blue is the default palette', () {
    expect(buildAppTheme(Brightness.light).colorScheme.primary, blueSeed);
  });
}

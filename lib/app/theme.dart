import 'package:material_ui/material_ui.dart';

/// Large touch targets and clear contrast for a busy shop counter.
ThemeData buildTheme() {
  final base = ThemeData(colorSchemeSeed: const Color(0xFF00796B), useMaterial3: true);
  return base.copyWith(
    inputDecorationTheme: const InputDecorationThemeData(border: OutlineInputBorder()),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 52),
        textStyle: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(minimumSize: const Size(64, 52), textStyle: const TextStyle(fontSize: 17)),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

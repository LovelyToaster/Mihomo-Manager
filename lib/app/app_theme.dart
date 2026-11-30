import 'package:flutter/material.dart';

const managerCornerRadius = BorderRadius.all(Radius.circular(16));
const managerShape = RoundedRectangleBorder(borderRadius: managerCornerRadius);

ThemeData buildManagerTheme(Brightness brightness) {
  final colors = ColorScheme.fromSeed(
    seedColor: const Color(0xff4058a3),
    brightness: brightness,
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    fontFamily: 'Noto Sans SC',
  );
  final type = base.textTheme;
  final text = type.copyWith(
    headlineMedium: type.headlineMedium?.copyWith(
      letterSpacing: 0,
      fontSize: 28,
      height: 1.3,
      fontWeight: FontWeight.w700,
    ),
    headlineSmall: type.headlineSmall?.copyWith(
      letterSpacing: 0,
      fontSize: 24,
      height: 1.35,
      fontWeight: FontWeight.w700,
    ),
    titleLarge: type.titleLarge?.copyWith(
      letterSpacing: 0,
      fontSize: 20,
      height: 1.4,
      fontWeight: FontWeight.w600,
    ),
    titleMedium: type.titleMedium?.copyWith(
      letterSpacing: 0,
      fontSize: 16,
      height: 1.45,
      fontWeight: FontWeight.w600,
    ),
    titleSmall: type.titleSmall?.copyWith(
      letterSpacing: 0,
      fontSize: 14,
      height: 1.45,
      fontWeight: FontWeight.w600,
    ),
    bodyLarge: type.bodyLarge?.copyWith(
      letterSpacing: 0,
      fontSize: 16,
      height: 1.5,
    ),
    bodyMedium: type.bodyMedium?.copyWith(
      letterSpacing: 0,
      fontSize: 15,
      height: 1.5,
    ),
    bodySmall: type.bodySmall?.copyWith(
      letterSpacing: 0,
      fontSize: 13,
      height: 1.5,
    ),
    labelLarge: type.labelLarge?.copyWith(
      letterSpacing: 0,
      fontSize: 14,
      height: 1.4,
    ),
    labelMedium: type.labelMedium?.copyWith(
      letterSpacing: 0,
      fontSize: 13,
      height: 1.4,
    ),
  );
  final dark = brightness == Brightness.dark;
  final canvas = dark ? colors.surfaceContainerLow : colors.surfaceContainer;
  final panel = dark ? colors.surfaceContainer : colors.surfaceContainerLow;
  final chrome = colors.surfaceContainerHigh;
  const controlStyle = ButtonStyle(shape: WidgetStatePropertyAll(managerShape));
  return base.copyWith(
    textTheme: text,
    scaffoldBackgroundColor: canvas,
    appBarTheme: AppBarTheme(
      backgroundColor: canvas,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: text.titleLarge,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: chrome,
      indicatorShape: managerShape,
      height: 76,
      labelTextStyle: WidgetStatePropertyAll(text.labelMedium),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: chrome,
      indicatorShape: managerShape,
      indicatorColor: colors.secondaryContainer,
      selectedIconTheme: IconThemeData(color: colors.onSecondaryContainer),
      unselectedIconTheme: IconThemeData(color: colors.onSurfaceVariant),
      selectedLabelTextStyle: text.labelLarge?.copyWith(
        color: colors.onSurface,
        fontWeight: FontWeight.w600,
      ),
      unselectedLabelTextStyle: text.labelLarge?.copyWith(
        color: colors.onSurfaceVariant,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: panel,
      margin: EdgeInsets.zero,
      shape: managerShape.copyWith(
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    filledButtonTheme: const FilledButtonThemeData(style: controlStyle),
    outlinedButtonTheme: const OutlinedButtonThemeData(style: controlStyle),
    textButtonTheme: const TextButtonThemeData(style: controlStyle),
    iconButtonTheme: const IconButtonThemeData(style: controlStyle),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: colors.surface,
      border: const OutlineInputBorder(borderRadius: managerCornerRadius),
      enabledBorder: OutlineInputBorder(
        borderRadius: managerCornerRadius,
        borderSide: BorderSide(color: colors.outline),
      ),
    ),
    dialogTheme: DialogThemeData(backgroundColor: chrome, shape: managerShape),
    bannerTheme: MaterialBannerThemeData(
      backgroundColor: colors.errorContainer,
      dividerColor: Colors.transparent,
      contentTextStyle: text.bodyMedium?.copyWith(
        color: colors.onErrorContainer,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: ShapeDecoration(
        color: colors.inverseSurface,
        shape: managerShape,
      ),
      textStyle: text.bodySmall?.copyWith(color: colors.onInverseSurface),
    ),
    dividerTheme: DividerThemeData(color: colors.outlineVariant, thickness: 1),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: managerShape,
    ),
  );
}

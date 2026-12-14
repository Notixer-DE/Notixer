import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;

/// Shared visual language for PDF, Markdown and all supporting screens.
abstract final class NoterTheme {
  static const accent = Color(0xFF1D766B);
  static const accentStrong = Color(0xFF176B61);

  static ButtonStyle selectableIconStyle(
    ButtonStyle base,
    Color unselected, {
    Color selectionColor = active,
    Color selectedForeground = accentStrong,
  }) => base.copyWith(
    foregroundColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.disabled)) return null;
      return states.contains(WidgetState.selected)
          ? selectedForeground
          : unselected;
    }),
    backgroundColor: WidgetStateProperty.resolveWith(
      (states) =>
          states.contains(WidgetState.selected) &&
              !states.contains(WidgetState.disabled)
          ? selectionColor
          : null,
    ),
  );
  static const ink = Color(0xFF293139);
  static const secondary = Color(0xFF869197);
  // Small, informative text needs more contrast than decorative muted icons.
  static const muted = Color(0xFF647178);
  static const background = Colors.white;
  static const workspace = Color(0xFFF5F7F7);
  static const active = Color(0xFFEAF5F1);
  static const border = Color(0xFFE7EBE9);
  static const controlBorder = Color(0xFF74847F);
  static const markupYellow = Color(0xFFFFE481);
  static const markupBlue = Color(0xFFB3E1F4);
  static const markupPink = Color(0xFFF4BBD0);
  static const markupGreen = Color(0xFFBCE9C9);

  static bool mobileLayout(double width) => width < 600;

  static bool phonePdf(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return mobileLayout(size.width) ||
        (mobileLayout(size.height) &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS));
  }

  static bool get desktopPlatform =>
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows;

  // Toolbar layout follows the device, independently of sidebar space.
  static bool compactPdf(BuildContext context) =>
      desktopPlatform || phonePdf(context);

  static bool desktopControls(BuildContext context) =>
      desktopPlatform &&
      MediaQuery.sizeOf(context).width >= 1000 &&
      MediaQuery.sizeOf(context).height >= 600 &&
      MediaQuery.textScalerOf(context).scale(14) <= 21;

  // Windows and Linux also run on touch convertibles.
  static bool compactControlTargets(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.macOS && desktopControls(context);

  static double controlExtent(BuildContext context) =>
      compactControlTargets(context) ? 36 : 48;

  static double headerHeight(BuildContext context) =>
      desktopControls(context) ? 48 : 56;

  static ThemeData forWindow(BuildContext context) {
    final theme = Theme.of(context);
    if (!compactControlTargets(context)) return theme;
    const size = WidgetStatePropertyAll(Size(0, 36));
    const padding = WidgetStatePropertyAll(
      EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    );
    ButtonStyle compact(ButtonStyle? style) =>
        (style ?? const ButtonStyle()).copyWith(
          minimumSize: size,
          padding: padding,
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        );
    return theme.copyWith(
      appBarTheme: theme.appBarTheme.copyWith(toolbarHeight: 48),
      filledButtonTheme: FilledButtonThemeData(
        style: compact(theme.filledButtonTheme.style),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: compact(theme.outlinedButtonTheme.style),
      ),
      textButtonTheme: TextButtonThemeData(
        style: compact(theme.textButtonTheme.style),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: theme.iconButtonTheme.style?.copyWith(
          minimumSize: const WidgetStatePropertyAll(Size.square(36)),
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      ),
      listTileTheme: theme.listTileTheme.copyWith(dense: true),
    );
  }

  static final light = _build(Brightness.light);
  static final dark = _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final accent = dark ? const Color(0xff8bd6c7) : NoterTheme.accent;
    final accentStrong = dark
        ? const Color(0xffbceadd)
        : NoterTheme.accentStrong;
    final ink = dark ? const Color(0xffe8eeed) : NoterTheme.ink;
    final muted = dark ? const Color(0xffaebbb8) : NoterTheme.muted;
    final background = dark ? const Color(0xff192322) : NoterTheme.background;
    final workspace = dark ? const Color(0xff101918) : NoterTheme.workspace;
    final active = dark ? const Color(0xff2b4943) : NoterTheme.active;
    final border = dark ? const Color(0xff3d5350) : NoterTheme.border;
    final controlBorder = dark
        ? const Color(0xff829591)
        : NoterTheme.controlBorder;
    final onAccent = dark ? const Color(0xff103630) : Colors.white;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: brightness,
        ).copyWith(
          primary: accent,
          onPrimary: onAccent,
          primaryContainer: active,
          onPrimaryContainer: accentStrong,
          secondary: accent,
          secondaryContainer: active,
          onSecondaryContainer: accentStrong,
          surface: background,
          onSurface: ink,
          onSurfaceVariant: muted,
          surfaceContainerHighest: workspace,
          outline: dark ? controlBorder : secondary,
          outlineVariant: border,
        );
    final rounded = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(6),
    );
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: 'Roboto',
      fontFamilyFallback: const ['Inter', 'Noto Sans', 'Arial'],
    );
    final text = base.textTheme
        .apply(bodyColor: ink, displayColor: ink)
        .copyWith(
          headlineMedium: TextStyle(
            fontSize: 28,
            height: 1.3,
            fontWeight: FontWeight.w500,
            color: ink,
          ),
          headlineSmall: TextStyle(
            fontSize: 22,
            height: 1.3,
            fontWeight: FontWeight.w500,
            color: ink,
          ),
          titleLarge: TextStyle(
            fontSize: 18,
            height: 1.3,
            fontWeight: FontWeight.w500,
            color: ink,
          ),
          titleMedium: TextStyle(
            fontSize: 14,
            height: 1.4,
            fontWeight: FontWeight.w500,
            color: ink,
          ),
          titleSmall: TextStyle(
            fontSize: 13,
            height: 1.4,
            fontWeight: FontWeight.w500,
            color: ink,
          ),
          bodyLarge: TextStyle(fontSize: 15, height: 1.5, color: ink),
          bodyMedium: TextStyle(fontSize: 14, height: 1.45, color: ink),
          bodySmall: TextStyle(fontSize: 12, height: 1.45, color: muted),
          labelLarge: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: ink,
          ),
          labelSmall: TextStyle(fontSize: 11, height: 1.4, color: muted),
        );
    return base.copyWith(
      textTheme: text,
      scaffoldBackgroundColor: background,
      iconTheme: IconThemeData(size: 20, color: muted),
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: border)),
        centerTitle: false,
        titleTextStyle: text.titleMedium,
        iconTheme: IconThemeData(size: 20, color: muted),
      ),
      cardTheme: CardThemeData(
        color: background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: BorderSide(color: controlBorder),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: rounded,
          backgroundColor: active,
          foregroundColor: accentStrong,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          textStyle: text.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: rounded,
          side: BorderSide(color: border),
          backgroundColor: background,
          foregroundColor: ink,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          foregroundColor: accentStrong,
          textStyle: text.labelLarge,
          shape: rounded,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: selectableIconStyle(
          IconButton.styleFrom(
            highlightColor: active,
            iconSize: 20,
            shape: rounded,
          ),
          ink,
          selectionColor: active,
          selectedForeground: accentStrong,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: background,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        isDense: true,
        hintStyle: text.bodyMedium?.copyWith(color: muted),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: BorderSide(color: controlBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: BorderSide(color: accent),
        ),
      ),
      dividerTheme: DividerThemeData(color: border, thickness: 1),
      scrollbarTheme: ScrollbarThemeData(
        thickness: const WidgetStatePropertyAll(5),
        radius: const Radius.circular(3),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.hovered)
              ? accentStrong
              : controlBorder,
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: muted,
        selectedColor: accentStrong,
        selectedTileColor: active,
        titleTextStyle: text.bodyMedium,
        subtitleTextStyle: text.bodySmall,
        minLeadingWidth: 20,
        horizontalTitleGap: 10,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: background,
        selectedColor: active,
        side: BorderSide(color: controlBorder),
        shape: rounded,
        labelStyle: text.labelLarge,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        showCheckmark: false,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: background,
        surfaceTintColor: Colors.transparent,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: border),
        ),
        textStyle: text.bodyMedium,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: border),
        ),
        titleTextStyle: text.titleLarge,
        contentTextStyle: text.bodyMedium,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
        ),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        elevation: 1,
        shape: RoundedRectangleBorder(),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        indicatorColor: active,
        height: 64,
        labelTextStyle: WidgetStatePropertyAll(text.labelSmall),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          textStyle: WidgetStatePropertyAll(text.labelLarge),
          shape: WidgetStatePropertyAll(rounded),
          side: WidgetStatePropertyAll(BorderSide(color: controlBorder)),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.selected) ? active : background,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.selected) ? accentStrong : muted,
          ),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: accent,
        foregroundColor: onAccent,
        elevation: 1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
        ),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: accent,
        selectionColor: accent.withValues(alpha: .16),
        selectionHandleColor: accent,
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 400),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: _QuietPageTransition(),
          TargetPlatform.linux: _QuietPageTransition(),
          TargetPlatform.windows: _QuietPageTransition(),
          TargetPlatform.macOS: _QuietPageTransition(),
          TargetPlatform.iOS: _QuietPageTransition(),
        },
      ),
    );
  }
}

class _QuietPageTransition extends PageTransitionsBuilder {
  const _QuietPageTransition();
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context)) {
      return child;
    }
    return FadeTransition(
      opacity: animation.drive(
        CurveTween(curve: const Interval(0, .45, curve: Curves.easeOut)),
      ),
      child: child,
    );
  }
}

import 'package:flutter/material.dart';
import '../data/display_preferences.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;

/// Shared visual language for PDF, Markdown and all supporting screens.
abstract final class NoterTheme {
  static const accent = Color(0xFF704BE1);
  static const accentStrong = Color(0xFF5835BF);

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
  static const ink = Color(0xFF202036);
  static const secondary = Color(0xFF818197);
  // Small, informative text needs more contrast than decorative muted icons.
  static const muted = Color(0xFF65667C);
  static const background = Colors.white;
  static const workspace = Color(0xFFF7F7FB);
  static const active = Color(0xFFEEE9FF);
  static const border = Color(0xFFE6E5EF);
  static const controlBorder = Color(0xFF74758A);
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

  static bool desktopControls(BuildContext context) =>
      desktopPlatform &&
      MediaQuery.sizeOf(context).width >= 1000 &&
      MediaQuery.sizeOf(context).height >= 600 &&
      MediaQuery.textScalerOf(context).scale(14) <= 21;

  // Windows and Linux also run on touch convertibles.
  static bool compactControlTargets(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.macOS && desktopControls(context);

  static double controlExtent(BuildContext context) =>
      Theme.of(context).listTileTheme.minTileHeight?.clamp(32, 48) ??
      (compactControlTargets(context) ? 36 : 48);

  static double headerHeight(BuildContext context) =>
      Theme.of(context).listTileTheme.minTileHeight == null
      ? (desktopControls(context) ? 48 : 56)
      : (Theme.of(context).appBarTheme.toolbarHeight ?? 48).clamp(32, 56);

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

  static ThemeData personalized(
    Brightness brightness,
    DisplayPreferences? display,
  ) {
    final seed = display?.number('accent') ?? 0;
    final black =
        brightness == Brightness.dark &&
        (display?.flag('amoled', false) ?? false);
    final theme = seed == 0 && !black
        ? (brightness == Brightness.dark ? dark : light)
        : _build(brightness, seed: seed, black: black);
    final d = display?.density;
    if (d == null) return theme;
    final gap = switch (d) {
      PdfDensity.minimal => 4.0,
      PdfDensity.micro => 8.0,
      _ => 12.0,
    };
    final size = d.height + 8;
    final density = switch (d) {
      PdfDensity.minimal => VisualDensity.compact,
      PdfDensity.micro => VisualDensity.comfortable,
      _ => VisualDensity.standard,
    };
    return theme.copyWith(
      visualDensity: density,
      appBarTheme: theme.appBarTheme.copyWith(
        toolbarHeight: d.height,
        iconTheme: IconThemeData(size: d.icon),
      ),
      iconTheme: theme.iconTheme.copyWith(size: d.icon),
      listTileTheme: theme.listTileTheme.copyWith(
        minTileHeight: size,
        minVerticalPadding: gap / 2,
        horizontalTitleGap: gap,
        contentPadding: EdgeInsets.symmetric(horizontal: gap),
        dense: d != PdfDensity.standard,
      ),
      iconButtonTheme: IconButtonThemeData(
        style: theme.iconButtonTheme.style!.copyWith(
          iconSize: WidgetStatePropertyAll(d.icon),
          padding: WidgetStatePropertyAll(EdgeInsets.all(gap / 2)),
          minimumSize: WidgetStatePropertyAll(Size.square(size.clamp(32, 48))),
          tapTargetSize: d == PdfDensity.standard
              ? MaterialTapTargetSize.padded
              : MaterialTapTargetSize.shrinkWrap,
        ),
      ),
    );
  }

  static ThemeData _build(
    Brightness brightness, {
    int seed = 0,
    bool black = false,
  }) {
    final dark = brightness == Brightness.dark;
    final custom = seed == 0
        ? null
        : ColorScheme.fromSeed(seedColor: Color(seed), brightness: brightness);
    final accent =
        custom?.primary ?? (dark ? const Color(0xffb59aff) : NoterTheme.accent);
    final accentStrong =
        custom?.onPrimaryContainer ??
        (dark ? const Color(0xffded2ff) : NoterTheme.accentStrong);
    final ink = dark ? const Color(0xfff6f5ff) : NoterTheme.ink;
    final muted = dark ? const Color(0xffb4b2c7) : NoterTheme.muted;
    final background = black
        ? Colors.black
        : dark
        ? const Color(0xff191922)
        : NoterTheme.background;
    final workspace = black
        ? Colors.black
        : dark
        ? const Color(0xff242430)
        : NoterTheme.workspace;
    final active =
        custom?.primaryContainer ??
        (dark ? const Color(0xff392d5a) : NoterTheme.active);
    final border = dark ? const Color(0xff383744) : NoterTheme.border;
    final controlBorder = dark
        ? const Color(0xff928fa6)
        : NoterTheme.controlBorder;
    final onAccent =
        custom?.onPrimary ?? (dark ? const Color(0xff241640) : Colors.white);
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
      borderRadius: BorderRadius.circular(12),
    );
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: 'Inter',
      fontFamilyFallback: const ['Roboto', 'Noto Sans', 'Arial'],
    );
    final text = base.textTheme
        .apply(bodyColor: ink, displayColor: ink)
        .copyWith(
          headlineMedium: TextStyle(
            fontFamily: 'Manrope',
            letterSpacing: -.55,
            fontSize: 30,
            height: 1.3,
            fontWeight: FontWeight.w800,
            color: ink,
          ),
          headlineSmall: TextStyle(
            fontFamily: 'Manrope',
            letterSpacing: -.55,
            fontSize: 22,
            height: 1.3,
            fontWeight: FontWeight.w800,
            color: ink,
          ),
          titleLarge: TextStyle(
            fontFamily: 'Manrope',
            letterSpacing: -.55,
            fontSize: 18,
            height: 1.3,
            fontWeight: FontWeight.w800,
            color: ink,
          ),
          titleMedium: TextStyle(
            fontFamily: 'Inter',
            fontSize: 14,
            height: 1.4,
            fontWeight: FontWeight.w600,
            color: ink,
          ),
          titleSmall: TextStyle(
            fontFamily: 'Inter',
            fontSize: 13,
            height: 1.4,
            fontWeight: FontWeight.w600,
            color: ink,
          ),
          bodyLarge: TextStyle(
            fontFamily: 'Inter',
            fontSize: 15,
            height: 1.5,
            color: ink,
          ),
          bodyMedium: TextStyle(
            fontFamily: 'Inter',
            fontSize: 14,
            height: 1.45,
            color: ink,
          ),
          bodySmall: TextStyle(
            fontFamily: 'Inter',
            fontSize: 12,
            height: 1.45,
            color: muted,
          ),
          labelLarge: TextStyle(
            fontFamily: 'Inter',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: ink,
          ),
          labelSmall: TextStyle(
            fontFamily: 'Inter',
            fontSize: 11,
            height: 1.4,
            color: muted,
          ),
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
      checkboxTheme: CheckboxThemeData(
        shape: const CircleBorder(),
        side: BorderSide(color: controlBorder, width: 1.5),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        borderRadius: BorderRadius.all(Radius.circular(8)),
      ),
      cardTheme: CardThemeData(
        color: background,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: border),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: rounded,
          backgroundColor: accent,
          foregroundColor: onAccent,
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
        fillColor: workspace,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        isDense: true,
        hintStyle: text.bodyMedium?.copyWith(color: muted),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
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
        backgroundColor: workspace,
        selectedColor: active,
        side: BorderSide(color: border),
        shape: const StadiumBorder(),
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
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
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
          side: WidgetStatePropertyAll(BorderSide(color: border)),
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

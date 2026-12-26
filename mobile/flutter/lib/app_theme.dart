import 'preferences.dart';
import 'package:flutter/material.dart';

// Use the same surfaces online and while the original reader is reverified.
BoxDecoration questionBubble(ColorScheme colors) => BoxDecoration(
  color: colors.surfaceContainerLow,
  borderRadius: BorderRadius.circular(18),
);

BoxDecoration composerSurface(ColorScheme colors) => BoxDecoration(
  color: colors.brightness == Brightness.dark
      ? colors.surfaceContainerLow
      : colors.surface,
  border: Border.all(color: colors.outlineVariant),
  borderRadius: BorderRadius.circular(26),
);

ButtonStyle composerAction(ColorScheme colors, {bool paused = false}) =>
    IconButton.styleFrom(
      backgroundColor: paused
          ? colors.surfaceContainerHighest
          : colors.onSurface,
      foregroundColor: paused ? colors.onSurfaceVariant : colors.surface,
    );

ThemeData theme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff305fdb),
        brightness: brightness,
      ).copyWith(
        primary: Color(dark ? 0xffadc6ff : 0xff2655cf),
        surface: Color(dark ? 0xff141519 : 0xfffdfdff),
        surfaceContainerLow: Color(dark ? 0xff1c1e24 : 0xfff2f4f9),
      );
  return ThemeData(
    useMaterial3: true,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    scaffoldBackgroundColor: scheme.surface,
    listTileTheme: const ListTileThemeData(
      minTileHeight: 52,
      horizontalTitleGap: 12,
      contentPadding: EdgeInsets.symmetric(horizontal: 16),
      minVerticalPadding: 8,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    dialogTheme: DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: .65),
      thickness: 1,
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),

    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {TargetPlatform.android: _AndroidSlide()},
    ),
    colorScheme: scheme,
    appBarTheme: AppBarTheme(
      titleTextStyle: TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      backgroundColor: scheme.surface,
      scrolledUnderElevation: 0,
    ),
    inputDecorationTheme: const InputDecorationTheme(border: InputBorder.none),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 500),
    ),
  );
}

class CodeLayout extends InheritedWidget {
  const CodeLayout({super.key, required this.wrap, required super.child});
  final bool wrap;
  @override
  bool updateShouldNotify(CodeLayout oldWidget) => wrap != oldWidget.wrap;
}

// Each route is a sibling in the root Navigator. Carry only the verified
// reading style, leaving the app's active account and connection page alone.
class ReadingTheme extends StatelessWidget {
  const ReadingTheme(this.prefs, this.child, {super.key});
  final DisplayPreferences prefs;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mode = switch (prefs.theme) {
      'light' => Brightness.light,
      'dark' => Brightness.dark,
      _ => MediaQuery.platformBrightnessOf(context),
    };
    return Theme(
      data: theme(mode),
      child: CodeLayout(wrap: prefs.wrapCode, child: child),
    );
  }
}

MaterialPageRoute<T> readingRoute<T>(DisplayPreferences prefs, Widget child) =>
    MaterialPageRoute<T>(builder: (_) => ReadingTheme(prefs, child));

// Translate the incoming surface without taking full-screen texture snapshots
// or scaling the chat behind it. Navigation stays on MaterialPageRoute.
class _AndroidSlide extends PageTransitionsBuilder {
  const _AndroidSlide();
  @override
  Duration get transitionDuration => const Duration(milliseconds: 260);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 220);
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return SlideTransition(
      position: animation.drive(
        Tween(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
      ),
      textDirection: Directionality.of(context),
      child: RepaintBoundary(child: child),
    );
  }
}

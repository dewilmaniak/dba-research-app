import 'package:flutter/material.dart';

/// The look of the app: a deep navy for the brand, one clear blue for everything you can act on,
/// cool greys for the rest. Flat surfaces with fine borders instead of shadows.
abstract final class Brand {
  static const navy = Color(0xFF0B2545); // sidebar, headings
  static const navyLight = Color(0xFF13315C); // selected item on navy
  static const blue = Color(0xFF1F6FEB); // actions
  static const blueDark = Color(0xFF6CA6FF); // actions in dark mode
  static const gold = Color(0xFFE3A008); // favourites only

  // light
  static const canvas = Color(0xFFF4F6FA);
  static const card = Colors.white;
  static const line = Color(0xFFE2E7EF);
  static const ink = Color(0xFF0F1B2D);
  static const muted = Color(0xFF5B6B82);

  // dark
  static const canvasDark = Color(0xFF0A111C);
  static const cardDark = Color(0xFF111B2A);
  static const lineDark = Color(0xFF223147);
  static const inkDark = Color(0xFFE6ECF5);
  static const mutedDark = Color(0xFF93A3BA);
}

ThemeData appTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final accent = dark ? Brand.blueDark : Brand.blue;
  final canvas = dark ? Brand.canvasDark : Brand.canvas;
  final card = dark ? Brand.cardDark : Brand.card;
  final line = dark ? Brand.lineDark : Brand.line;
  final ink = dark ? Brand.inkDark : Brand.ink;
  final muted = dark ? Brand.mutedDark : Brand.muted;

  final scheme = ColorScheme.fromSeed(seedColor: Brand.blue, brightness: brightness).copyWith(
    primary: accent,
    onPrimary: dark ? Brand.canvasDark : Colors.white,
    primaryContainer: dark ? const Color(0xFF15305A) : const Color(0xFFE3EDFF),
    onPrimaryContainer: dark ? const Color(0xFFD6E4FF) : const Color(0xFF0B3A86),
    secondary: dark ? const Color(0xFF9DB4D6) : Brand.navy,
    onSecondary: dark ? Brand.canvasDark : Colors.white,
    secondaryContainer: dark ? const Color(0xFF1A2A42) : const Color(0xFFE6ECF5),
    onSecondaryContainer: dark ? Brand.inkDark : Brand.navy,
    tertiary: Brand.gold,
    surface: card,
    onSurface: ink,
    onSurfaceVariant: muted,
    surfaceContainerLowest: card,
    surfaceContainerLow: dark ? const Color(0xFF0E1724) : const Color(0xFFF8FAFC),
    surfaceContainer: canvas,
    surfaceContainerHigh: dark ? const Color(0xFF162236) : const Color(0xFFEDF1F7),
    surfaceContainerHighest: dark ? const Color(0xFF1B293F) : const Color(0xFFE6EBF3),
    outline: muted,
    outlineVariant: line,
    error: dark ? const Color(0xFFFF8A80) : const Color(0xFFC62828),
  );

  final base = ThemeData(useMaterial3: true, colorScheme: scheme, brightness: brightness);
  final text = base.textTheme.apply(bodyColor: ink, displayColor: ink).copyWith(
        headlineSmall: base.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.4, height: 1.25),
        titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
        titleMedium: base.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.1),
        titleSmall: base.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        labelLarge: base.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
      );
  final radius = BorderRadius.circular(12);
  const buttonShape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(10)));
  const buttonPadding = EdgeInsets.symmetric(horizontal: 16, vertical: 12);

  return base.copyWith(
    scaffoldBackgroundColor: canvas,
    canvasColor: canvas,
    textTheme: text,
    dividerTheme: DividerThemeData(color: line, thickness: 1, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: canvas,
      surfaceTintColor: Colors.transparent,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleSpacing: 20,
      titleTextStyle: text.titleLarge?.copyWith(color: ink, fontSize: 22),
    ),
    cardTheme: CardThemeData(
      color: card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: line)),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: radius),
      selectedColor: accent,
      selectedTileColor: scheme.primaryContainer.withValues(alpha: dark ? 0.6 : 1),
      iconColor: muted,
      subtitleTextStyle: text.bodySmall?.copyWith(color: muted, height: 1.35),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: card,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      hintStyle: TextStyle(color: muted),
      prefixIconColor: muted,
      border: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: line)),
      enabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: line)),
      focusedBorder: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide(color: accent, width: 1.6)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: buttonShape, padding: buttonPadding, textStyle: text.labelLarge),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
          shape: buttonShape,
          padding: buttonPadding,
          foregroundColor: ink,
          side: BorderSide(color: line),
          backgroundColor: card,
          textStyle: text.labelLarge),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: buttonShape, textStyle: text.labelLarge),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(shape: buttonShape, foregroundColor: muted),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        shape: buttonShape,
        side: BorderSide(color: line),
        backgroundColor: card,
        selectedBackgroundColor: scheme.primaryContainer,
        selectedForegroundColor: scheme.onPrimaryContainer,
        visualDensity: VisualDensity.compact,
      ),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      side: BorderSide(color: line),
      backgroundColor: card,
      selectedColor: scheme.primaryContainer,
      labelStyle: text.labelMedium?.copyWith(color: ink, fontWeight: FontWeight.w600),
      padding: const EdgeInsets.symmetric(horizontal: 4),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      titleTextStyle: text.titleLarge?.copyWith(color: ink, fontSize: 20),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: card,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: radius, side: BorderSide(color: line)),
      elevation: 6,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF23344F) : Brand.navy,
      contentTextStyle: const TextStyle(color: Colors.white),
      actionTextColor: const Color(0xFF9CC2FF),
      shape: RoundedRectangleBorder(borderRadius: radius),
      width: 520,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: dark ? const Color(0xFF23344F) : Brand.navy, borderRadius: BorderRadius.circular(6)),
      textStyle: const TextStyle(color: Colors.white, fontSize: 12),
      waitDuration: const Duration(milliseconds: 400),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: card,
      surfaceTintColor: Colors.transparent,
      indicatorColor: scheme.primaryContainer,
      height: 66,
      labelTextStyle: WidgetStateProperty.resolveWith((s) => text.labelSmall?.copyWith(
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? ink : muted)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: accent, linearTrackColor: line),
    badgeTheme: BadgeThemeData(backgroundColor: accent, textColor: Colors.white),
    switchTheme: SwitchThemeData(
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
  );
}

/// A small label for a journal rating ("AJG 4", "VHB A+"): the best grades stand out.
class RatingBadge extends StatelessWidget {
  const RatingBadge(this.label, {super.key, this.top = false});

  final String label;

  /// One of the best grades (AJG 4/4*, VHB A+/A).
  final bool top;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: top ? s.primaryContainer : s.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w700, color: top ? s.onPrimaryContainer : s.onSurfaceVariant, letterSpacing: 0.2)),
    );
  }
}

/// True for the grades that count as top journals.
bool isTopRating({String? ajg, String? vhb}) => {'4', '4*'}.contains(ajg) || {'A+', 'A'}.contains(vhb);

/// A titled block of the page: a card with a small heading and optional action on the right.
class Section extends StatelessWidget {
  const Section({super.key, required this.title, this.trailing, required this.child, this.subtitle});

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final s = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 12, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(title.toUpperCase(),
                style: t.labelMedium?.copyWith(letterSpacing: 0.9, fontWeight: FontWeight.w700, color: s.onSurfaceVariant)),
            if (subtitle != null) ...[
              const SizedBox(width: 8),
              Expanded(child: Text(subtitle!, style: t.bodySmall?.copyWith(color: s.onSurfaceVariant), overflow: TextOverflow.ellipsis)),
            ] else
              const Spacer(),
            ?trailing,
          ]),
          const SizedBox(height: 10),
          Padding(padding: const EdgeInsets.only(right: 6), child: child),
        ]),
      ),
    );
  }
}

import 'package:flutter/material.dart';

/// One colour palette for the whole app. Chosen in Settings > Appearance; the app rebuilds with it.
class Palette {
  const Palette({
    required this.id,
    required this.name,
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.surface2,
    required this.border,
    required this.text,
    required this.muted,
    required this.accent,
    required this.accent2,
    required this.me,
    required this.ai,
    required this.incoming,
    required this.outgoing,
    required this.ok,
    required this.warn,
    required this.alarm,
    required this.chart,
  });

  final String id, name;
  final Brightness brightness;
  final Color bg, surface, surface2, border, text, muted;
  final Color accent; // primary actions, selected tab
  final Color accent2; // secondary highlights
  final Color me; // what you say
  final Color ai; // the assistant
  final Color incoming; // what people write to you
  final Color outgoing; // what went out on Telegram
  final Color ok, warn, alarm;
  final List<Color> chart; // categorical colours for charts, in order

  bool get isDark => brightness == Brightness.dark;

  /// Deep navy with indigo and teal: calm, easy on the eyes in a dim room.
  static const midnight = Palette(
    id: 'midnight',
    name: 'Midnight',
    brightness: Brightness.dark,
    bg: Color(0xFF0B1020),
    surface: Color(0xFF131A2E),
    surface2: Color(0xFF1B2440),
    border: Color(0xFF2A3658),
    text: Color(0xFFE8EDF7),
    muted: Color(0xFF94A3C4),
    accent: Color(0xFF7C8CFF),
    accent2: Color(0xFF2DD4BF),
    me: Color(0xFF7C8CFF),
    ai: Color(0xFFB794F6),
    incoming: Color(0xFFFFB454),
    outgoing: Color(0xFF2DD4BF),
    ok: Color(0xFF34D399),
    warn: Color(0xFFF5A524),
    alarm: Color(0xFFF2555A),
    chart: [Color(0xFF7C8CFF), Color(0xFF2DD4BF), Color(0xFFFFB454), Color(0xFFB794F6), Color(0xFFF472B6), Color(0xFF60A5FA)],
  );

  /// Dark teal and cyan.
  static const ocean = Palette(
    id: 'ocean',
    name: 'Ocean',
    brightness: Brightness.dark,
    bg: Color(0xFF061A1F),
    surface: Color(0xFF0C252C),
    surface2: Color(0xFF113039),
    border: Color(0xFF1E4651),
    text: Color(0xFFE4F3F1),
    muted: Color(0xFF8DB5B1),
    accent: Color(0xFF22D3EE),
    accent2: Color(0xFF4ADE80),
    me: Color(0xFF22D3EE),
    ai: Color(0xFFA5B4FC),
    incoming: Color(0xFFFBBF24),
    outgoing: Color(0xFF4ADE80),
    ok: Color(0xFF4ADE80),
    warn: Color(0xFFFBBF24),
    alarm: Color(0xFFFB7185),
    chart: [Color(0xFF22D3EE), Color(0xFF4ADE80), Color(0xFFFBBF24), Color(0xFFA5B4FC), Color(0xFFFB7185), Color(0xFF38BDF8)],
  );

  /// Warm plum and coral.
  static const sunset = Palette(
    id: 'sunset',
    name: 'Sunset',
    brightness: Brightness.dark,
    bg: Color(0xFF160F1C),
    surface: Color(0xFF211729),
    surface2: Color(0xFF2B1F36),
    border: Color(0xFF433152),
    text: Color(0xFFF6ECF3),
    muted: Color(0xFFBBA3B9),
    accent: Color(0xFFFF8A65),
    accent2: Color(0xFFFFD166),
    me: Color(0xFFFF8A65),
    ai: Color(0xFFC4A1FF),
    incoming: Color(0xFFFFD166),
    outgoing: Color(0xFF5EEAD4),
    ok: Color(0xFF5EEAD4),
    warn: Color(0xFFFFD166),
    alarm: Color(0xFFFF5D73),
    chart: [Color(0xFFFF8A65), Color(0xFF5EEAD4), Color(0xFFFFD166), Color(0xFFC4A1FF), Color(0xFFFF5D73), Color(0xFF93C5FD)],
  );

  /// Light: bright rooms and outdoors.
  static const daylight = Palette(
    id: 'daylight',
    name: 'Daylight',
    brightness: Brightness.light,
    bg: Color(0xFFF4F6FB),
    surface: Color(0xFFFFFFFF),
    surface2: Color(0xFFECF0F7),
    border: Color(0xFFD7DEEA),
    text: Color(0xFF111827),
    muted: Color(0xFF5B6576),
    accent: Color(0xFF4F46E5),
    accent2: Color(0xFF0D9488),
    me: Color(0xFF4F46E5),
    ai: Color(0xFF7C3AED),
    incoming: Color(0xFFD97706),
    outgoing: Color(0xFF0D9488),
    ok: Color(0xFF059669),
    warn: Color(0xFFD97706),
    alarm: Color(0xFFDC2626),
    chart: [Color(0xFF4F46E5), Color(0xFF0D9488), Color(0xFFD97706), Color(0xFF7C3AED), Color(0xFFDB2777), Color(0xFF2563EB)],
  );

  static const all = [midnight, ocean, sunset, daylight];

  static Palette byId(String? id) => all.firstWhere((p) => p.id == id, orElse: () => midnight);
}

/// The colours of the current palette ([current] is set by the app before it builds; see main.dart).
class AppColors {
  static Palette current = Palette.midnight;

  static Color get bg => current.bg;
  static Color get surface => current.surface;
  static Color get surface2 => current.surface2;
  static Color get border => current.border;
  static Color get text => current.text;
  static Color get muted => current.muted;
  static Color get accent => current.accent;
  static Color get accent2 => current.accent2;

  static Color get ok => current.ok;
  static Color get warn => current.warn;
  static Color get alarm => current.alarm;

  // who said it
  static Color get srcSurgeonA => current.me; // you
  static Color get srcAi => current.ai; // the assistant
  static Color get srcSurgeonB => current.incoming; // people writing to you
  static Color get outgoing => current.outgoing; // sent on Telegram
  static Color get srcRecord => current.accent2;
  static Color get srcDevice => current.accent2;
  static Color get srcSimulated => current.muted;
  static Color get spo2 => current.accent2;

  /// Text on an accent-coloured background.
  static Color get onAccent => current.isDark ? const Color(0xFF0B1020) : Colors.white;
}

ThemeData buildTheme([Palette? palette]) {
  final p = palette ?? AppColors.current;
  final scheme = ColorScheme.fromSeed(seedColor: p.accent, brightness: p.brightness).copyWith(
    surface: p.surface,
    primary: p.accent,
    onPrimary: p.isDark ? const Color(0xFF0B1020) : Colors.white,
    secondary: p.accent2,
    error: p.alarm,
    outline: p.border,
    surfaceContainerHighest: p.surface2,
  );
  final base = p.isDark ? Typography.whiteMountainView : Typography.blackMountainView;
  return ThemeData(
    useMaterial3: true,
    brightness: p.brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.bg,
    cardTheme: CardThemeData(
      color: p.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: p.border)),
    ),
    dividerColor: p.border,
    dividerTheme: DividerThemeData(color: p.border, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      foregroundColor: p.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(color: p.text, fontSize: 22, fontWeight: FontWeight.w700),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface2,
      hintStyle: TextStyle(color: p.muted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide(color: p.border)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide(color: p.border)),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide(color: p.accent, width: 1.4)),
    ),
    textTheme: base.apply(bodyColor: p.text, displayColor: p.text),
    iconTheme: IconThemeData(color: p.text),
    chipTheme: ChipThemeData(
      backgroundColor: p.surface2,
      side: BorderSide(color: p.border),
      labelStyle: TextStyle(color: p.text, fontSize: 13),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.surface,
      indicatorColor: p.accent.withValues(alpha: 0.18),
      surfaceTintColor: Colors.transparent,
      height: 66,
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontSize: 11.5, fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? p.accent : p.muted)),
      iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(color: s.contains(WidgetState.selected) ? p.accent : p.muted)),
    ),
    listTileTheme: ListTileThemeData(iconColor: p.muted, textColor: p.text),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent : p.muted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent.withValues(alpha: 0.35) : p.surface2),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent.withValues(alpha: 0.18) : p.surface),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent : p.muted),
        side: WidgetStatePropertyAll(BorderSide(color: p.border)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.isDark ? p.surface2 : const Color(0xFF1F2937),
      contentTextStyle: const TextStyle(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: p.surface, surfaceTintColor: Colors.transparent),
    dialogTheme: DialogThemeData(backgroundColor: p.surface, surfaceTintColor: Colors.transparent),
    popupMenuTheme: PopupMenuThemeData(color: p.surface2),
  );
}

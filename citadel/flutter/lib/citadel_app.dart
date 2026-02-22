import 'package:flutter/material.dart';

import 'line_health/line_health_indicator.dart';
import 'screens/settings.dart';
import 'state/citadel_ui_controller.dart';

class CitadelDesktopApp extends StatefulWidget {
  const CitadelDesktopApp({
    super.key,
    required this.controller,
  });

  final CitadelUiController controller;

  @override
  State<CitadelDesktopApp> createState() => _CitadelDesktopAppState();
}

class _CitadelDesktopAppState extends State<CitadelDesktopApp> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.controller.bootstrap();
      widget.controller.refreshAudioState();
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, Widget? child) {
        final _Palette palette = _paletteFor(
          widget.controller.personalization.theme,
        );
        final double scale = widget.controller.personalization.fontScale;
        final double safeScale =
            scale.isFinite ? scale.clamp(0.85, 1.3).toDouble() : 1.0;
        final ThemeData theme = _buildTheme(
          palette: palette,
        );
        final bool compact = widget.controller.personalization.compactMode;
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'VoiceSource',
          theme: theme,
          builder: (BuildContext context, Widget? child) {
            final MediaQueryData media = MediaQuery.of(context);
            return MediaQuery(
              data: media.copyWith(
                textScaler: TextScaler.linear(safeScale),
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
          home: Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  palette.background,
                  palette.backgroundWash,
                ],
              ),
            ),
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: SafeArea(
                child: Padding(
                  padding: EdgeInsets.all(compact ? 12 : 18),
                  child: Column(
                    children: <Widget>[
                      _StatusHeader(
                        controller: widget.controller,
                        palette: palette,
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: CitadelSettingsScreen(
                          controller: widget.controller,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  static ThemeData _buildTheme({
    required _Palette palette,
  }) {
    final TextTheme base = ThemeData.dark(useMaterial3: true).textTheme;
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: 'CormorantGaramond',
      textTheme: base.apply(
        bodyColor: palette.text,
        displayColor: palette.text,
      ),
      scaffoldBackgroundColor: Colors.transparent,
      colorScheme: ColorScheme.fromSeed(
        seedColor: palette.primary,
        brightness: Brightness.dark,
        primary: palette.primary,
        secondary: palette.accent,
        surface: palette.surface,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: palette.surface,
        shadowColor: Colors.transparent,
      ),
    );
  }
}

class _StatusHeader extends StatelessWidget {
  const _StatusHeader({
    required this.controller,
    required this.palette,
  });

  final CitadelUiController controller;
  final _Palette palette;

  @override
  Widget build(BuildContext context) {
    final bool unlocked = controller.vaultUnlocked;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius:
            BorderRadius.circular(controller.personalization.cornerRadius),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'VoiceSource',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Settings',
                  style: TextStyle(
                    color: palette.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          LineHealthIndicator(state: controller.lineHealthState),
          const SizedBox(width: 10),
          Container(
            key: const Key('vaultStateChip'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color:
                  unlocked ? const Color(0xFFE5F6EA) : const Color(0xFFFBE2E4),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: unlocked
                    ? const Color(0xFF66A675)
                    : const Color(0xFFB56A75),
              ),
            ),
            child: Text(
              unlocked ? 'Vault Unlocked' : 'Vault Locked',
              style: TextStyle(
                color: unlocked
                    ? const Color(0xFF205A2F)
                    : const Color(0xFF7A2233),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

_Palette _paletteFor(CitadelAccentTheme theme) {
  return switch (theme) {
    CitadelAccentTheme.sand => const _Palette(
        background: Color(0xFF1C1829),
        backgroundWash: Color(0xFF110F1A),
        surface: Color(0xFF241F34),
        border: Color(0xFF5D5278),
        primary: Color(0xFFE5C88B),
        accent: Color(0xFFFFD89C),
        text: Color(0xFFF8ECD3),
        textMuted: Color(0xFFC6B48E),
      ),
    CitadelAccentTheme.ocean => const _Palette(
        background: Color(0xFF11162F),
        backgroundWash: Color(0xFF0A0D20),
        surface: Color(0xFF171D3B),
        border: Color(0xFF2D3F73),
        primary: Color(0xFF62E3CF),
        accent: Color(0xFF7D95FF),
        text: Color(0xFFE6EDFF),
        textMuted: Color(0xFFAAB9E5),
      ),
    CitadelAccentTheme.ember => const _Palette(
        background: Color(0xFF1C1014),
        backgroundWash: Color(0xFF130B0D),
        surface: Color(0xFF2B171E),
        border: Color(0xFF6C3A49),
        primary: Color(0xFFFFB087),
        accent: Color(0xFFFF7E90),
        text: Color(0xFFFFE6DF),
        textMuted: Color(0xFFE5ADA2),
      ),
    CitadelAccentTheme.forest => const _Palette(
        background: Color(0xFF0F1A1D),
        backgroundWash: Color(0xFF0A1214),
        surface: Color(0xFF15262A),
        border: Color(0xFF2F4F55),
        primary: Color(0xFF74E7BB),
        accent: Color(0xFF4EB893),
        text: Color(0xFFDFFDF4),
        textMuted: Color(0xFF9FC5BA),
      ),
  };
}

class _Palette {
  const _Palette({
    required this.background,
    required this.backgroundWash,
    required this.surface,
    required this.border,
    required this.primary,
    required this.accent,
    required this.text,
    required this.textMuted,
  });

  final Color background;
  final Color backgroundWash;
  final Color surface;
  final Color border;
  final Color primary;
  final Color accent;
  final Color text;
  final Color textMuted;
}

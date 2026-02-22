import 'package:flutter/material.dart';

import 'line_health/scout_line_health_indicator.dart';
import 'screens/chat.dart';
import 'screens/conversation.dart';
import 'screens/scan_qr.dart';
import 'screens/session.dart';
import 'screens/settings.dart';
import 'state/scout_ui_controller.dart';

class ScoutMobileApp extends StatefulWidget {
  const ScoutMobileApp({
    super.key,
    required this.controller,
  });

  final ScoutUiController controller;

  @override
  State<ScoutMobileApp> createState() => _ScoutMobileAppState();
}

class _ScoutMobileAppState extends State<ScoutMobileApp> {
  int _selectedTab = 0;
  _ConversationRoute? _conversation;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await widget.controller.bootstrap(
        citadelSessionId: 'citadel-local-session',
        deviceId: 'scout-device',
      );
      await widget.controller.refreshProductData();
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'VoiceSource Scout',
      theme: _buildTheme(),
      home: AnimatedBuilder(
        animation: widget.controller,
        builder: (BuildContext context, Widget? child) {
          return Container(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                center: Alignment.topLeft,
                radius: 1.6,
                colors: <Color>[
                  Color(0xFF1B1F44),
                  Color(0xFF11142C),
                  Color(0xFF0A0D20),
                ],
              ),
            ),
            child: Scaffold(
              backgroundColor: Colors.transparent,
              appBar: AppBar(
                elevation: 0,
                backgroundColor: Colors.transparent,
                title: const Text(
                  'VoiceSource',
                  key: Key('scoutHeaderTitle'),
                ),
                actions: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Center(
                      child: ScoutLineHealthIndicator(
                        state: widget.controller.lineHealthState,
                      ),
                    ),
                  ),
                ],
              ),
              body: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  child: Column(
                    children: <Widget>[
                      _TopStatusBar(controller: widget.controller),
                      const SizedBox(height: 10),
                      Expanded(child: _buildBody()),
                      if (widget.controller.lastError != null) ...<Widget>[
                        const SizedBox(height: 8),
                        Text(
                          widget.controller.lastError!,
                          key: const Key('scoutLastErrorLabel'),
                          style: const TextStyle(
                            color: Color(0xFFFF8DA2),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              bottomNavigationBar: NavigationBar(
                selectedIndex: _selectedTab,
                onDestinationSelected: (int index) {
                  setState(() {
                    _selectedTab = index;
                    if (index != 0) {
                      _conversation = null;
                    }
                  });
                },
                destinations: const <NavigationDestination>[
                  NavigationDestination(
                    icon: Icon(Icons.chat_bubble_outline),
                    selectedIcon: Icon(Icons.chat_bubble),
                    label: 'Chats',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.call_outlined),
                    selectedIcon: Icon(Icons.call),
                    label: 'Session',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.qr_code_scanner_outlined),
                    selectedIcon: Icon(Icons.qr_code_scanner),
                    label: 'Pairing',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.settings_outlined),
                    selectedIcon: Icon(Icons.settings),
                    label: 'Settings',
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBody() {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: const Color(0xAA0E1230),
        border: Border.all(color: const Color(0xFF2C3D73)),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x442A4DA8),
            blurRadius: 24,
            spreadRadius: 1,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: IndexedStack(
          index: _selectedTab,
          children: <Widget>[
            _buildChatBody(),
            ScoutSessionScreen(controller: widget.controller),
            ScoutQrScanScreen(
              controller: widget.controller,
              onTicketConsumed: widget.controller.consumePairTicket,
            ),
            ScoutSettingsScreen(controller: widget.controller),
          ],
        ),
      ),
    );
  }

  Widget _buildChatBody() {
    final _ConversationRoute? conversation = _conversation;
    if (conversation == null) {
      return ScoutChatScreen(
        controller: widget.controller,
        onOpenConversation: ({
          required ScoutContact contact,
          required String conversationId,
        }) async {
          await widget.controller.openConversation(
            contactId: contact.contactId,
            conversationId: conversationId,
          );
          if (!mounted) {
            return;
          }
          setState(() {
            _conversation = _ConversationRoute(
              contactId: contact.contactId,
              conversationId: conversationId,
            );
          });
        },
      );
    }
    return ScoutConversationScreen(
      controller: widget.controller,
      contactId: conversation.contactId,
      conversationId: conversation.conversationId,
      onBack: () {
        setState(() {
          _conversation = null;
        });
      },
    );
  }

  ThemeData _buildTheme() {
    const Color base = Color(0xFF11162F);
    const Color surface = Color(0xFF181E3B);
    const Color primary = Color(0xFF63E6CF);
    const Color secondary = Color(0xFF7A8DFF);
    const Color text = Color(0xFFE6ECFF);
    final ColorScheme scheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.dark,
      primary: primary,
      secondary: secondary,
      surface: surface,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: 'CormorantGaramond',
      colorScheme: scheme,
      scaffoldBackgroundColor: base,
      textTheme: ThemeData.dark().textTheme.apply(
            bodyColor: text,
            displayColor: text,
          ),
      appBarTheme: const AppBarTheme(
        foregroundColor: text,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0x66192349),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF2D3C6C)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF2D3C6C)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: primary, width: 1.4),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: const Color(0xFF10162F),
        labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>(
          (Set<WidgetState> states) {
            final bool selected = states.contains(WidgetState.selected);
            return TextStyle(
              color: selected ? const Color(0xFF8CF3DE) : const Color(0xFFB4C0EA),
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            );
          },
        ),
      ),
      cardTheme: const CardThemeData(
        color: Color(0xFF171D39),
        shadowColor: Color(0x442743A8),
      ),
    );
  }
}

class _TopStatusBar extends StatelessWidget {
  const _TopStatusBar({required this.controller});

  final ScoutUiController controller;

  @override
  Widget build(BuildContext context) {
    final Color connectedColor = controller.sessionActive
        ? const Color(0xFF69F3CD)
        : const Color(0xFFFFA0B2);
    return Container(
      key: const Key('scoutStatusSummary'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: const Color(0xB8151B37),
        border: Border.all(color: const Color(0xFF2C3D73)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          _StatusChip(
            label: controller.sessionActive ? 'Session active' : 'Session idle',
            color: connectedColor,
          ),
          _StatusChip(
            label: controller.foregroundServiceUxLabel,
            color: const Color(0xFF88B1FF),
          ),
          _StatusChip(
            label: controller.pairingStatusUx,
            color: const Color(0xFFC39DFF),
          ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({
    required this.label,
    required this.color,
  });

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.75)),
        color: color.withValues(alpha: 0.12),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _ConversationRoute {
  const _ConversationRoute({
    required this.contactId,
    required this.conversationId,
  });

  final String contactId;
  final String conversationId;
}

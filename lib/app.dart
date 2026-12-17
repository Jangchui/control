import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'core/state/control_controller.dart';
import 'features/devices/devices_screen.dart';
import 'features/files/files_screen.dart';
import 'features/input/remote_input_screen.dart';
import 'features/mirroring/mirroring_screen.dart';
import 'features/sync/sync_screen.dart';

class ControlApp extends StatefulWidget {
  const ControlApp({
    super.key,
    this.controller,
    this.autoStartServices = true,
  });

  final ControlController? controller;
  final bool autoStartServices;

  @override
  State<ControlApp> createState() => _ControlAppState();
}

class _ControlAppState extends State<ControlApp>
    with WidgetsBindingObserver {
  late final ControlController _controller;
  late final bool _ownsController;
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? ControlController();
    if (widget.autoStartServices) {
      unawaited(_controller.startServices());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_controller.onAppResumed());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  ThemeData _buildTheme(Brightness brightness) {
    final isLight = brightness == Brightness.light;
    final surfaceBg =
        isLight ? const Color(0xFFF8FAFC) : const Color(0xFF0B0F19);
    final cardBg = isLight ? Colors.white : const Color(0xFF161B26);
    final borderColor =
        isLight ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B);
    final primary =
        isLight ? const Color(0xFF0F6B70) : const Color(0xFF2DD4BF);
    final secondary =
        isLight ? const Color(0xFF059669) : const Color(0xFF34D399);
    final tertiary =
        isLight ? const Color(0xFF0284C7) : const Color(0xFF38BDF8);

    final baseScheme = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: brightness,
    );
    final scheme = baseScheme.copyWith(
      primary: primary,
      onPrimary: isLight ? Colors.white : const Color(0xFF042F2E),
      primaryContainer:
          isLight ? const Color(0xFFCCFBF1) : const Color(0xFF134E4A),
      onPrimaryContainer:
          isLight ? const Color(0xFF0F4C4F) : const Color(0xFF99F6E4),
      secondary: secondary,
      onSecondary: isLight ? Colors.white : const Color(0xFF022C22),
      secondaryContainer:
          isLight ? const Color(0xFFD1FAE5) : const Color(0xFF064E3B),
      onSecondaryContainer:
          isLight ? const Color(0xFF065F46) : const Color(0xFFA7F3D0),
      tertiary: tertiary,
      tertiaryContainer:
          isLight ? const Color(0xFFE0F2FE) : const Color(0xFF0C4A6E),
      onTertiaryContainer:
          isLight ? const Color(0xFF075985) : const Color(0xFFBAE6FD),
      surface: cardBg,
      surfaceContainerHighest:
          isLight ? const Color(0xFFF1F5F9) : const Color(0xFF1E293B),
      onSurface: isLight ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
      onSurfaceVariant:
          isLight ? const Color(0xFF64748B) : const Color(0xFF94A3B8),
      outlineVariant: borderColor,
      error: isLight ? const Color(0xFFDC2626) : const Color(0xFFF87171),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: surfaceBg,
      appBarTheme: AppBarTheme(
        backgroundColor: surfaceBg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
          letterSpacing: -0.2,
        ),
      ),
      cardTheme: CardThemeData(
        color: cardBg,
        elevation: 0,
        margin: EdgeInsets.zero,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: borderColor),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: borderColor,
        thickness: 1,
        space: 24,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return scheme.onPrimary;
          return scheme.onSurfaceVariant;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return primary;
          return scheme.surfaceContainerHighest;
        }),
      ),
      chipTheme: ChipThemeData(
        selectedColor: scheme.primaryContainer,
        checkmarkColor: scheme.onPrimaryContainer,
        side: BorderSide(color: borderColor),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          side: BorderSide(color: borderColor),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: cardBg,
        surfaceTintColor: Colors.transparent,
        indicatorColor: primary.withValues(alpha: 0.14),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? primary : scheme.onSurfaceVariant,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? primary : scheme.onSurfaceVariant,
          );
        }),
        height: 64,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: cardBg,
        indicatorColor: primary.withValues(alpha: 0.14),
        selectedIconTheme: IconThemeData(color: primary),
        unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
        selectedLabelTextStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: primary,
        ),
        unselectedLabelTextStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isReceiver = _controller.isReceiverRole;
    final tabs = isReceiver
        ? [
            (
              icon: Icons.qr_code_2,
              label: 'Receiver',
              page: DevicesScreen(controller: _controller),
            ),
            (
              icon: Icons.folder_shared,
              label: 'Files',
              page: FilesScreen(controller: _controller),
            ),
            (
              icon: Icons.sync,
              label: 'Activity',
              page: SyncScreen(controller: _controller),
            ),
            (
              icon: Icons.cast,
              label: 'Mirror',
              page: MirroringScreen(controller: _controller),
            ),
          ]
        : [
            (
              icon: Icons.devices,
              label: 'Receivers',
              page: DevicesScreen(controller: _controller),
            ),
            (
              icon: Icons.mouse,
              label: 'Control',
              page: RemoteInputScreen(controller: _controller),
            ),
            (
              icon: Icons.folder_shared,
              label: 'Files',
              page: FilesScreen(controller: _controller),
            ),
            (
              icon: Icons.sync,
              label: 'Sync',
              page: SyncScreen(controller: _controller),
            ),
            (
              icon: Icons.cast,
              label: 'Mirror',
              page: MirroringScreen(controller: _controller),
            ),
          ];

    final safeIndex = _selectedIndex.clamp(0, tabs.length - 1);
    final isWide = MediaQuery.sizeOf(context).width >= 720;

    final content = Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => tabs[safeIndex].page,
        ),
      ),
    );

    return MaterialApp(
      title: 'Control',
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      home: Scaffold(
        appBar: AppBar(
          title: Text(isReceiver ? 'Control Receiver' : 'Control'),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  final scheme = Theme.of(context).colorScheme;
                  final connected = _controller.isConnected;
                  final latency = _controller.latencyMs;
                  final peerLabel =
                      _controller.activePeer?.deviceName ?? 'Connected';
                  final statusLabel = connected
                      ? (latency != null
                          ? '$peerLabel · ${latency}ms'
                          : peerLabel)
                      : (isReceiver ? 'Ready' : 'Idle');

                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: connected
                          ? scheme.secondaryContainer
                          : scheme.surfaceContainerHighest
                              .withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: connected
                                ? scheme.secondary
                                : (_controller.servicesRunning
                                    ? scheme.primary
                                    : scheme.outline),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: connected
                                ? scheme.onSecondaryContainer
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
        body: isWide
            ? Row(
                children: [
                  NavigationRail(
                    selectedIndex: safeIndex,
                    onDestinationSelected: (i) =>
                        setState(() => _selectedIndex = i),
                    labelType: NavigationRailLabelType.all,
                    destinations: [
                      for (final d in tabs)
                        NavigationRailDestination(
                          icon: Icon(d.icon),
                          label: Text(d.label),
                        ),
                    ],
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: content),
                ],
              )
            : content,
        bottomNavigationBar: isWide
            ? null
            : NavigationBar(
                selectedIndex: safeIndex,
                onDestinationSelected: (i) =>
                    setState(() => _selectedIndex = i),
                destinations: [
                  for (final d in tabs)
                    NavigationDestination(
                      icon: Icon(d.icon),
                      label: d.label,
                    ),
                ],
              ),
      ),
    );
  }
}

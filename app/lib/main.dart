import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'backend.dart';
import 'paths.dart';
import 'routes/page_transitions.dart';
import 'screens/logs_screen.dart';
import 'services/app_log.dart';
import 'services/apple_music_auth.dart';
import 'services/audio_handler.dart';
import 'services/extension_settings.dart';
import 'services/library_store.dart';
import 'services/player_controller.dart';
import 'services/provider_guard.dart';
import 'services/proxy_service.dart';
import 'services/user_profile_store.dart';
import 'shell/app_shell.dart';
import 'widgets/common.dart';

const String ns3Version = '1.0.0+1';

/// Primary seed color extracted from the Android wallpaper (Android 12+).
final ValueNotifier<Color?> wallpaperSeed = ValueNotifier<Color?>(null);

Future<void> _loadWallpaperColor() async {
  try {
    final palette = await DynamicColorPlugin.getCorePalette();
    if (palette != null) {
      wallpaperSeed.value = Color(palette.primary.get(40));
      AppLog.instance.info('theme', 'wallpaper dynamic color loaded');
    }
  } catch (error, stack) {
    AppLog.instance.warn(
      'theme',
      'wallpaper dynamic color unavailable',
      error: error,
      stack: stack,
    );
  }
}

void _extensionManagerLog(
  String level,
  String tag,
  String message, [
  Object? error,
  StackTrace? stack,
]) {
  switch (level) {
    case 'error':
      AppLog.instance.error(tag, message, error, stack);
      break;
    case 'warn':
      AppLog.instance.warn(tag, message, error: error, stack: stack);
      break;
    case 'debug':
      AppLog.instance.debug(tag, message);
      break;
    default:
      AppLog.instance.info(tag, message);
  }
}

Future<void> _applyExtensionPostSync(
  BackendClient client, {
  required bool refreshAppleSession,
}) async {
  if (refreshAppleSession &&
      AppleMusicAuthService.hasSharedOwnerSession &&
      client.extensionInfo(kAppleMusicSource) != null) {
    await AppleMusicAuthService.applySharedOwnerSession(client);
  }
  if (client.extensions.isNotEmpty) {
    await ExtensionSettings.instance.load(client);
    await ProxyService.instance.syncFromStore(client);
  }
}

Future<void> _syncExtensionsInBackground(BackendClient client) async {
  final summary = await client.syncDefaultRegistry();
  if (summary.changed) {
    final appleChanged = summary.installed.contains(kAppleMusicSource) ||
        summary.updated.contains(kAppleMusicSource);
    await _applyExtensionPostSync(client, refreshAppleSession: appleChanged);
  }
}

/// Starts the extension manager from locally installed packages and connects
/// to the remote ns3 extension registry.
///
/// On a fresh install with no local extensions, downloads and installs the
/// official registry packages during boot (failing softly if offline). On
/// subsequent launches, boots immediately from disk and checks for updates in
/// the background so extension fixes ship without updating the app.
Future<BackendClient> bootBackend({
  void Function(String status)? onStatus,
}) async {
  ExtensionManager? manager;
  try {
    final basePath = await filesDir();
    final created = ExtensionManager(
      basePath: basePath,
      log: _extensionManagerLog,
    );
    manager = created;
    await created.initialize();

    final client = BackendClient.fromManager(created);
    if (client.extensions.isEmpty) {
      final summary = await client.syncDefaultRegistry(onStatus: onStatus);
      await _applyExtensionPostSync(
        client,
        refreshAppleSession: summary.installed.contains(kAppleMusicSource),
      );
    } else {
      await _applyExtensionPostSync(client, refreshAppleSession: true);
      unawaited(_syncExtensionsInBackground(client));
    }

    final loadedCount = created.extensions.where((info) => info.loaded).length;
    AppLog.instance.info(
      'boot',
      'backend ready (${created.extensions.length} extensions, '
          '$loadedCount loaded, region=${ExtensionSettings.instance.region})',
    );
    return client;
  } catch (error, stack) {
    manager?.dispose();
    AppLog.instance.error('boot', 'backend boot failed', error, stack);
    rethrow;
  }
}

Future<void> _logStartupInfo() async {
  final info = await systemInfo();
  AppLog.instance.info(
    'app',
    'ns3 $ns3Version • ${info['manufacturer'] ?? '?'} ${info['model'] ?? '?'} '
        '• Android ${info['release'] ?? '?'} (SDK ${info['sdk'] ?? '?'})',
  );
  AppLog.instance.info(
    'app',
    'notifications granted=${info['notificationsGranted']} '
        'enabled=${info['notificationsEnabled']} '
        'batteryUnrestricted=${info['ignoringBatteryOptimizations']}',
  );
}

Future<void> _bootstrap() async {
  AppLog.instance.info('app', 'startup');
  await _logStartupInfo();

  // Enables background playback and the media notification controls.
  // Keeping the service in the foreground while paused prevents Android 12+
  // from blocking a later resume in the background (which used to kill the
  // process / stop playback between tracks).
  final handler = Ns3AudioHandler();
  try {
    await AudioService.init(
      builder: () => handler,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.music.ns3.channel.audio',
        androidNotificationChannelName: 'ns3 playback',
        androidNotificationChannelDescription: 'ns3 playback controls',
        androidNotificationIcon: 'drawable/ic_notification',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: false,
        androidResumeOnClick: true,
      ),
    );
    AppLog.instance.info(
      'audio',
      'AudioService initialized (stopForegroundOnPause=false)',
    );
  } catch (error, stack) {
    AppLog.instance.error('audio', 'AudioService init failed', error, stack);
    debugPrint('AudioService init failed: $error');
  }
  audioHandler = handler;

  try {
    await LibraryStore.instance.load();
    await UserProfileStore.instance.load();
    PlayerController.instance.loadPreferences();
    AppLog.instance.info('app', 'library loaded');
  } catch (error, stack) {
    AppLog.instance.error('app', 'library load failed', error, stack);
  }
  await _loadWallpaperColor();
  runApp(const Ns3App());
}

void main() {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    // Draw behind the system status and navigation bars on Android (edge to edge).
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await AppLog.instance.init();
    AppLog.instance.installErrorHandlers();
    await _bootstrap();
  }, (error, stack) {
    AppLog.instance.error('zone', 'uncaught zone error', error, stack);
  });
}

/// Material 3 Expressive theme built from the wallpaper-derived seed color
/// when dynamic color is enabled, or from the selected ns3 accent otherwise.
ThemeData ns3Theme(
  Brightness brightness, [
  Color seedColor = const Color(0xFFD7F36B),
  bool amoledBlack = false,
]) {
  final baseScheme = ColorScheme.fromSeed(
    seedColor: seedColor,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.expressive,
  );
  final isAmoled = brightness == Brightness.dark && amoledBlack;
  final scheme = isAmoled
      ? baseScheme.copyWith(
          surface: const Color(0xFF000000),
          surfaceContainerLowest: const Color(0xFF000000),
          // Keep elevated dark surfaces slightly above the near-black OLED
          // response trough so cards and text do not black-smear while scrolling.
          surfaceContainerLow: const Color(0xFF121215),
          surfaceContainer: const Color(0xFF18181C),
          surfaceContainerHigh: const Color(0xFF222226),
        )
      : baseScheme;

  const appFont = 'Inter';
  const appFontFallback = <String>['Noto Sans Arabic'];

  return ThemeData(
    useMaterial3: true,
    fontFamily: appFont,
    fontFamilyFallback: appFontFallback,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    pageTransitionsTheme: appPageTransitionsTheme,
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: Colors.transparent,
    hoverColor: Colors.transparent,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: appFont,
        fontFamilyFallback: appFontFallback,
        color: scheme.onSurface,
        fontSize: 22,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.2,
      ),
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: scheme.brightness == Brightness.dark
            ? Brightness.light
            : Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: scheme.brightness == Brightness.dark
            ? Brightness.light
            : Brightness.dark,
        systemNavigationBarContrastEnforced: false,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainer,
      indicatorColor: scheme.primaryContainer,
      height: 72,
      elevation: 0,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      indicatorShape: const StadiumBorder(),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
          size: 24,
        );
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontFamily: appFont,
          fontFamilyFallback: appFontFallback,
          fontSize: 12,
          fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
          color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
        );
      }),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: 0.35),
      thickness: 1,
      space: 1,
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 6,
      activeTrackColor: scheme.primary,
      inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.16),
      thumbColor: scheme.primary,
      overlayColor: scheme.primary.withValues(alpha: 0.14),
    ),
    tabBarTheme: TabBarThemeData(
      indicatorSize: TabBarIndicatorSize.tab,
      indicator: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      dividerColor: Colors.transparent,
      dividerHeight: 0,
      labelColor: scheme.onPrimaryContainer,
      unselectedLabelColor: scheme.onSurfaceVariant,
      labelStyle: const TextStyle(
        fontFamily: appFont,
        fontFamilyFallback: appFontFallback,
        fontSize: 14,
        fontWeight: FontWeight.w800,
      ),
      unselectedLabelStyle: const TextStyle(
        fontFamily: appFont,
        fontFamilyFallback: appFontFallback,
        fontSize: 14,
        fontWeight: FontWeight.w600,
      ),
      overlayColor: WidgetStatePropertyAll(
        scheme.onSurface.withValues(alpha: 0.04),
      ),
      splashBorderRadius: BorderRadius.circular(999),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      modalBackgroundColor: scheme.surfaceContainerLow,
      elevation: 0,
      modalElevation: 0,
      showDragHandle: true,
      dragHandleColor: scheme.onSurfaceVariant.withValues(alpha: 0.4),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      clipBehavior: Clip.antiAlias,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerHigh,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHigh,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(28),
        borderSide: BorderSide.none,
      ),
    ),
    searchBarTheme: SearchBarThemeData(
      elevation: const WidgetStatePropertyAll(0),
      backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      shadowColor: const WidgetStatePropertyAll(Colors.transparent),
      side: const WidgetStatePropertyAll(BorderSide.none),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 8),
      ),
      textStyle: WidgetStatePropertyAll(
        TextStyle(
          fontFamily: appFont,
          fontFamilyFallback: appFontFallback,
          fontSize: 16,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
        ),
      ),
      hintStyle: WidgetStatePropertyAll(
        TextStyle(
          fontFamily: appFont,
          fontFamilyFallback: appFontFallback,
          color: scheme.onSurfaceVariant,
          fontWeight: FontWeight.w500,
          fontSize: 15,
        ),
      ),
      constraints: const BoxConstraints(minHeight: 56),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: const StadiumBorder(),
        side: BorderSide.none,
        splashFactory: NoSplash.splashFactory,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
        textStyle: const TextStyle(
          fontFamily: appFont,
          fontFamilyFallback: appFontFallback,
          fontSize: 15,
          fontWeight: FontWeight.w700,
        ),
      ).copyWith(
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.22);
          }
          if (states.contains(WidgetState.hovered)) {
            return scheme.primary.withValues(alpha: 0.14);
          }
          return Colors.transparent;
        }),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: const StadiumBorder(),
        side: BorderSide.none,
        backgroundColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        splashFactory: NoSplash.splashFactory,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        textStyle: const TextStyle(
          fontFamily: appFont,
          fontFamilyFallback: appFontFallback,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ).copyWith(
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.24);
          }
          if (states.contains(WidgetState.hovered)) {
            return scheme.primary.withValues(alpha: 0.14);
          }
          return Colors.transparent;
        }),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: const StadiumBorder(),
        splashFactory: NoSplash.splashFactory,
        textStyle: const TextStyle(
          fontFamily: appFont,
          fontFamilyFallback: appFontFallback,
          fontWeight: FontWeight.w700,
        ),
      ).copyWith(
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.22);
          }
          if (states.contains(WidgetState.hovered)) {
            return scheme.primary.withValues(alpha: 0.12);
          }
          return Colors.transparent;
        }),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        side: BorderSide.none,
        splashFactory: NoSplash.splashFactory,
      ).copyWith(
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return scheme.primary.withValues(alpha: 0.22);
          }
          if (states.contains(WidgetState.hovered)) {
            return scheme.primary.withValues(alpha: 0.12);
          }
          return Colors.transparent;
        }),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: BorderSide.none,
      showCheckmark: false,
      backgroundColor: Colors.transparent,
      selectedColor: Colors.transparent,
      labelStyle: TextStyle(
        fontFamily: appFont,
        fontFamilyFallback: appFontFallback,
        color: WidgetStateColor.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.onSurfaceVariant,
        ),
        fontWeight: FontWeight.w700,
        fontSize: 13.5,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: TextStyle(
        fontFamily: appFont,
        fontFamilyFallback: appFontFallback,
        color: scheme.onInverseSurface,
        fontWeight: FontWeight.w600,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
  );
}

class Ns3App extends StatelessWidget {
  const Ns3App({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([LibraryStore.instance, wallpaperSeed]),
      builder: (context, _) {
        final store = LibraryStore.instance;
        final seed = (store.dynamicColor && wallpaperSeed.value != null)
            ? wallpaperSeed.value!
            : store.seedColor;
        final brightness = switch (store.themeMode) {
          ThemeMode.light => Brightness.light,
          ThemeMode.dark => Brightness.dark,
          ThemeMode.system => MediaQuery.platformBrightnessOf(context),
        };
        final darkIcons = brightness == Brightness.dark;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness:
                darkIcons ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarIconBrightness:
                darkIcons ? Brightness.light : Brightness.dark,
            systemNavigationBarContrastEnforced: false,
          ),
          child: MaterialApp(
            title: 'ns3',
            debugShowCheckedModeBanner: false,
            theme: ns3Theme(Brightness.light, seed),
            darkTheme: ns3Theme(Brightness.dark, seed, store.amoledBlack),
            themeMode: store.themeMode,
            home: const BootScreen(),
          ),
        );
      },
    );
  }
}

class BootScreen extends StatefulWidget {
  const BootScreen({super.key});

  @override
  State<BootScreen> createState() => _BootScreenState();
}

class _BootScreenState extends State<BootScreen> {
  String _bootStatus = '';
  late Future<BackendClient> _backend = _startBackend();

  Future<BackendClient> _startBackend() => bootBackend(
        onStatus: (status) {
          if (mounted) setState(() => _bootStatus = status);
        },
      );

  void _retry() {
    setState(() {
      _bootStatus = '';
      _backend = _startBackend();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return FutureBuilder<BackendClient>(
      future: _backend,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Icon(
                        Icons.error_outline_rounded,
                        size: 38,
                        color: scheme.onErrorContainer,
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Text(
                      'Could not start ns3',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '${snapshot.error}',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 18),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        FilledButton.icon(
                          onPressed: _retry,
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Retry'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const LogsScreen(),
                            ),
                          ),
                          icon: const Icon(Icons.article_outlined),
                          label: const Text('View logs'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        if (!snapshot.hasData) {
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Ns3Logo(size: 84),
                  const SizedBox(height: 22),
                  Text(
                    'ns3',
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.5,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Music, without limits',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 36),
                  const SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                  if (_bootStatus.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      _bootStatus,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        return AppShell(backend: snapshot.data!);
      },
    );
  }
}

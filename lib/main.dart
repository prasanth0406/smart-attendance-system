import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/constants/app_constants.dart';
import 'core/network/resilient_http_client.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'core/utils/app_utils.dart';
import 'providers/auth_provider.dart';
import 'providers/student_provider.dart';
import 'providers/teacher_provider.dart';
import 'services/reminder_service.dart';
import 'services/session_timeout_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  installResilientHttpOverrides();

  try {
    await dotenv.load(fileName: '.env');
  } catch (_) {
    // Allow --dart-define configuration when .env is absent.
  }

  final url = AppConstants.supabaseUrl;
  final anonKey = AppConstants.supabaseAnonKey;

  if (url.isEmpty || anonKey.isEmpty) {
    throw StateError(
      'Missing SUPABASE_URL or SUPABASE_ANON_KEY. '
      'Configure .env or pass --dart-define.',
    );
  }

  await Supabase.initialize(
    url: url,
    publishableKey: anonKey,
    httpClient: createResilientHttpClient(),
  );

  try {
    await ReminderService.instance.initialize();
  } catch (_) {
    // Non-fatal: reminders retry initialization on shell load.
  }

  runApp(const SmartAttendanceApp());
}

/// Root application widget configuring Providers, Material 3 themes,
/// SessionTimeoutService, and GoRouter.
class SmartAttendanceApp extends StatefulWidget {
  const SmartAttendanceApp({super.key});

  @override
  State<SmartAttendanceApp> createState() => _SmartAttendanceAppState();
}

class _SmartAttendanceAppState extends State<SmartAttendanceApp> {
  final GlobalKey<NavigatorState> _rootNavigatorKey =
      GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _rootScaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();

  late final SessionTimeoutService _sessionTimeoutService;
  late final AuthProvider _authProvider;
  late final TeacherProvider _teacherProvider;
  late final StudentProvider _studentProvider;
  late final GoRouter _router;

  @override
  void initState() {
    super.initState();
    _sessionTimeoutService = SessionTimeoutService();
    _authProvider = AuthProvider(sessionTimeout: _sessionTimeoutService);
    _teacherProvider = TeacherProvider();
    _studentProvider = StudentProvider();
    _router = createAppRouter(
      _authProvider,
      navigatorKey: _rootNavigatorKey,
    );

    _sessionTimeoutService.setOnTimeout(_handleSessionExpired);
    _initAuth();
  }

  Future<void> _initAuth() async {
    await _authProvider.init();
    if (!mounted) return;
    if (_authProvider.consumeSessionExpiredNotice()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _showSessionExpiredSnackBar();
      });
    }
  }

  Future<void> _handleSessionExpired() async {
    await _sessionTimeoutService.runCleanupHooks();

    final nav = _rootNavigatorKey.currentState;
    if (nav != null) {
      nav.popUntil((route) => route.isFirst);
    }

    try {
      await Supabase.instance.client.removeAllChannels();
    } catch (_) {}

    _teacherProvider.reset();
    _studentProvider.reset();
    await _authProvider.signOut();

    _router.go('/login');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showSessionExpiredSnackBar();
    });
  }

  void _showSessionExpiredSnackBar() {
    final messenger = _rootScaffoldMessengerKey.currentState;
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppTheme.absentColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.all(16),
        content: const Row(
          children: [
            Icon(Icons.timer_off_outlined, color: Colors.white, size: 20),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Session expired. Please sign in again.',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _sessionTimeoutService.setOnTimeout(null);
    _router.dispose();
    _authProvider.dispose();
    _teacherProvider.dispose();
    _studentProvider.dispose();
    _sessionTimeoutService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<SessionTimeoutService>.value(
          value: _sessionTimeoutService,
        ),
        ChangeNotifierProvider<AuthProvider>.value(value: _authProvider),
        ChangeNotifierProvider<TeacherProvider>.value(value: _teacherProvider),
        ChangeNotifierProvider<StudentProvider>.value(value: _studentProvider),
      ],
      child: Consumer<AuthProvider>(
        builder: (context, auth, _) {
          return MaterialApp.router(
            title: AppConstants.appTitle,
            debugShowCheckedModeBanner: false,
            scaffoldMessengerKey: _rootScaffoldMessengerKey,
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: auth.themeMode,
            routerConfig: _router,
            builder: (context, child) {
              return Stack(
                children: [
                  ?child,
                  const _SessionCountdownOverlay(),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _SessionCountdownOverlay extends StatelessWidget {
  const _SessionCountdownOverlay();

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final timeout = context.watch<SessionTimeoutService>();
    if (!auth.isAuthenticated || !timeout.isRunning) {
      return const SizedBox.shrink();
    }

    final isWarning = timeout.isWarning;
    final theme = Theme.of(context);
    final bgColor = isWarning
        ? AppTheme.absentColor
        : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.94);
    final fgColor = isWarning ? Colors.white : theme.colorScheme.onSurface;
    final borderColor =
        isWarning ? AppTheme.absentColor : theme.colorScheme.outlineVariant;

    return Positioned(
      top: 0,
      right: 12,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(top: kToolbarHeight + 4),
          child: IgnorePointer(
            child: Material(
              color: Colors.transparent,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: borderColor),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.timer_outlined, size: 14, color: fgColor),
                    const SizedBox(width: 4),
                    Text(
                      AppUtils.formatCountdown(timeout.remaining),
                      style: TextStyle(
                        color: fgColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

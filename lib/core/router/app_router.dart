import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../models/attendance_session.dart';
import '../../models/classroom.dart';
import '../../models/user_profile.dart';
import '../../providers/auth_provider.dart';
import '../../screens/auth/login_screen.dart';
import '../../screens/auth/otp_verify_screen.dart';
import '../../screens/auth/signup_screen.dart';
import '../../screens/auth/splash_screen.dart';
import '../../screens/student/face_enroll_screen.dart';
import '../../screens/student/mark_attendance_screen.dart';
import '../../screens/student/student_class_detail_screen.dart';
import '../../screens/student/student_shell_screen.dart';
import '../../screens/teacher/class_detail_screen.dart';
import '../../screens/teacher/session_detail_screen.dart';
import '../../screens/teacher/start_attendance_screen.dart';
import '../../screens/teacher/teacher_shell_screen.dart';

/// Builds the application router with role-based route guards.
GoRouter createAppRouter(
  AuthProvider authProvider, {
  GlobalKey<NavigatorState>? navigatorKey,
}) {
  return GoRouter(
    navigatorKey: navigatorKey,
    initialLocation: '/splash',
    refreshListenable: authProvider,
    redirect: (context, state) {
      final location = state.matchedLocation;

      if (authProvider.status == AuthStatus.initial) {
        return location == '/splash' ? null : '/splash';
      }

      if (!authProvider.isAuthenticated) {
        if (authProvider.pendingOtpChallenge != null) {
          return location == '/otp-verify' ? null : '/otp-verify';
        }
        if (location == '/login' || location == '/signup') {
          return null;
        }
        return '/login';
      }

      final isTeacher = authProvider.profile!.role == UserRole.teacher;
      final needsFaceRegistration =
          !isTeacher && authProvider.needsFaceRegistration;
      final defaultHome = isTeacher
          ? '/teacher'
          : (needsFaceRegistration ? '/student/face-enroll' : '/student');

      if (location == '/splash' ||
          location == '/login' ||
          location == '/otp-verify' ||
          location == '/signup') {
        return defaultHome;
      }

      if (isTeacher && !location.startsWith('/teacher')) {
        return '/teacher';
      }
      if (!isTeacher) {
        if (needsFaceRegistration && location != '/student/face-enroll') {
          return '/student/face-enroll';
        }
        if (!needsFaceRegistration && location == '/student/face-enroll') {
          return '/student';
        }
        if (!location.startsWith('/student')) {
          return '/student';
        }
      }

      return null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/login',
        builder: (context, state) => const LoginScreen(),
      ),
      GoRoute(
        path: '/otp-verify',
        builder: (context, state) => const OtpVerifyScreen(),
      ),
      GoRoute(
        path: '/signup',
        builder: (context, state) {
          final roleParam = state.uri.queryParameters['role'];
          final initialRole = roleParam != null
              ? UserRole.fromString(roleParam)
              : null;
          return SignUpScreen(initialRole: initialRole);
        },
      ),
      GoRoute(
        path: '/teacher',
        builder: (context, state) => const TeacherShellScreen(),
        routes: [
          GoRoute(
            path: 'class/:classId',
            builder: (context, state) {
              final classId = state.pathParameters['classId']!;
              final classroom = state.extra is Classroom
                  ? state.extra as Classroom
                  : null;
              return ClassDetailScreen(
                classId: classId,
                classroom: classroom,
              );
            },
          ),
          GoRoute(
            path: 'start-attendance',
            builder: (context, state) {
              final classId = state.uri.queryParameters['classId'];
              final session = state.extra is AttendanceSession
                  ? state.extra as AttendanceSession
                  : null;
              return StartAttendanceScreen(
                initialClassId: classId,
                activeSession: session,
              );
            },
          ),
          GoRoute(
            path: 'session/:sessionId',
            builder: (context, state) {
              final sessionId = state.pathParameters['sessionId']!;
              final session = state.extra is AttendanceSession
                  ? state.extra as AttendanceSession
                  : null;
              return SessionDetailScreen(
                sessionId: sessionId,
                initialSession: session,
              );
            },
          ),
        ],
      ),
      GoRoute(
        path: '/student',
        builder: (context, state) => const StudentShellScreen(),
        routes: [
          GoRoute(
            path: 'face-enroll',
            builder: (context, state) => const FaceEnrollScreen(),
          ),
          GoRoute(
            path: 'mark-attendance',
            builder: (context, state) {
              final sessionId = state.uri.queryParameters['sessionId'];
              return MarkAttendanceScreen(initialSessionId: sessionId);
            },
          ),
          GoRoute(
            path: 'class/:classId',
            builder: (context, state) {
              final classId = state.pathParameters['classId']!;
              final classroom = state.extra is Classroom
                  ? state.extra as Classroom
                  : null;
              return StudentClassDetailScreen(
                classId: classId,
                initialClass: classroom,
              );
            },
          ),
        ],
      ),
    ],
  );
}

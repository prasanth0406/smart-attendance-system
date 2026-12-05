import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_attendance_system/core/utils/app_utils.dart';
import 'package:smart_attendance_system/models/attendance_record.dart';
import 'package:smart_attendance_system/models/report_models.dart';
import 'package:smart_attendance_system/models/user_profile.dart';
import 'package:smart_attendance_system/widgets/status_badge.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('AppUtils', () {
    test('generateClassCode returns 6 uppercase alphanumeric chars', () {
      final code = AppUtils.generateClassCode();
      expect(code.length, 6);
      expect(RegExp(r'^[A-Z0-9]{6}$').hasMatch(code), isTrue);
    });

    test('generateSessionCode returns 6 numeric digits', () {
      final code = AppUtils.generateSessionCode();
      expect(code.length, 6);
      expect(RegExp(r'^\d{6}$').hasMatch(code), isTrue);
    });

    test('parseDynamicQrPayload parses JSON {"s": ..., "t": ...} cleanly', () {
      final jsonStr = AppUtils.buildDynamicQrJson(
        sessionId: '75a33bc6-59c6-4187-998a-3a7616c2da78',
        token: '220fb6b287',
      );
      final parsed = AppUtils.parseDynamicQrPayload(jsonStr);
      expect(parsed, isNotNull);
      expect(parsed!.sessionId, '75a33bc6-59c6-4187-998a-3a7616c2da78');
      expect(parsed.token, '220fb6b287');
      expect(AppUtils.parseDynamicQrPayload('not-json'), isNull);
    });

    test('computeTimeSlot and computeSecondsRemainingInSlot align to 10s slots',
        () {
      final t1 = DateTime.fromMillisecondsSinceEpoch(1700000012000, isUtc: true);
      final t2 = DateTime.fromMillisecondsSinceEpoch(1700000019000, isUtc: true);
      final t3 = DateTime.fromMillisecondsSinceEpoch(1700000020000, isUtc: true);

      expect(AppUtils.computeTimeSlot(t1), 170000001);
      expect(AppUtils.computeSecondsRemainingInSlot(t1), 8);
      expect(AppUtils.computeTimeSlot(t2), 170000001);
      expect(AppUtils.computeSecondsRemainingInSlot(t2), 1);
      expect(AppUtils.computeTimeSlot(t3), 170000002);
      expect(AppUtils.computeSecondsRemainingInSlot(t3), 10);
    });

    test('buildBleProof generates deterministic uuid:slot:digest format', () {
      const uuid = '55F3669E-1531-4DDE-A77A-C97F465F93B5';
      final proof = AppUtils.buildBleProof(bleUuid: uuid, slot: 179647890);
      final parts = proof.split(':');
      expect(parts.length, 3);
      expect(parts[0], uuid.toLowerCase());
      expect(parts[1], '179647890');
      expect(parts[2].length, 16);
      expect(RegExp(r'^[0-9a-f]{16}$').hasMatch(parts[2]), isTrue);

      final bytes = AppUtils.buildBleServiceDataBytes(
        bleUuid: uuid,
        slot: 179647890,
      );
      expect(bytes.length, 8);
    });

    test('formatCountdown formats mm:ss properly', () {
      expect(
        AppUtils.formatCountdown(const Duration(minutes: 4, seconds: 9)),
        '04:09',
      );
      expect(AppUtils.formatCountdown(const Duration(seconds: -3)), '00:00');
    });

    test('extractErrorMessage masks network errors and strips RPC prefixes',
        () {
      const authNetErr = AuthException(
        'ClientException with SocketException: Failed host lookup: example.supabase.co',
      );
      expect(
        AppUtils.extractErrorMessage(authNetErr),
        'Unable to reach the server. Please check your internet connection and try again.',
      );

      const rpcErr = PostgrestException(
        message: 'invalid_token: Token expired or invalid. Please scan again.',
      );
      expect(
        AppUtils.extractErrorMessage(rpcErr),
        'Token expired or invalid. Please scan again.',
      );
    });
  });

  group('StudentAttendanceSummary', () {
    final student = UserProfile(
      id: 'student-1',
      fullName: 'Test Student',
      email: 'student@example.com',
      role: UserRole.student,
      rollNumber: 'R-101',
      createdAt: DateTime(2026),
    );

    test('flags low attendance below 75%', () {
      final summary = StudentAttendanceSummary(
        student: student,
        totalSessions: 4,
        presentCount: 2,
        lateCount: 0,
        absentCount: 2,
      );
      expect(summary.percentage, 50.0);
      expect(summary.isLowAttendance, isTrue);
    });

    test('does not flag attendance at or above 75%', () {
      final summary = StudentAttendanceSummary(
        student: student,
        totalSessions: 4,
        presentCount: 2,
        lateCount: 1,
        absentCount: 1,
      );
      expect(summary.percentage, 75.0);
      expect(summary.isLowAttendance, isFalse);
    });
  });

  testWidgets('StatusBadge renders Present, Late, and Absent labels',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              StatusBadge(status: AttendanceStatus.present),
              StatusBadge(status: AttendanceStatus.late),
              StatusBadge(status: AttendanceStatus.absent),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Present'), findsOneWidget);
    expect(find.text('Late'), findsOneWidget);
    expect(find.text('Absent'), findsOneWidget);
  });
}

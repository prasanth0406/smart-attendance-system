import '../core/constants/app_constants.dart';
import 'attendance_record.dart';
import 'attendance_session.dart';
import 'classroom.dart';
import 'user_profile.dart';

/// Aggregated per-student attendance summary for teacher reports.
class StudentAttendanceSummary {
  const StudentAttendanceSummary({
    required this.student,
    required this.totalSessions,
    required this.presentCount,
    required this.lateCount,
    required this.absentCount,
  });

  final UserProfile student;
  final int totalSessions;
  final int presentCount;
  final int lateCount;
  final int absentCount;

  int get attendedCount => presentCount + lateCount;

  double get percentage {
    if (totalSessions == 0) return 100.0;
    return (attendedCount / totalSessions) * 100.0;
  }

  bool get isLowAttendance =>
      totalSessions > 0 && percentage < AppConstants.lowAttendanceThreshold;
}

/// Aggregated per-session attendance summary for teacher reports.
class SessionReportSummary {
  const SessionReportSummary({
    required this.session,
    required this.presentCount,
    required this.lateCount,
    required this.absentCount,
    required this.totalEnrolled,
  });

  final AttendanceSession session;
  final int presentCount;
  final int lateCount;
  final int absentCount;
  final int totalEnrolled;
}

/// Complete report payload for a selected class.
class ClassAttendanceReport {
  const ClassAttendanceReport({
    required this.classroom,
    required this.studentSummaries,
    required this.sessionSummaries,
  });

  final Classroom classroom;
  final List<StudentAttendanceSummary> studentSummaries;
  final List<SessionReportSummary> sessionSummaries;

  int get lowAttendanceCount =>
      studentSummaries.where((s) => s.isLowAttendance).length;
}

/// Summary metrics displayed on the teacher dashboard.
class TeacherDashboardStats {
  const TeacherDashboardStats({
    required this.totalClasses,
    required this.totalStudents,
    required this.todaySessions,
    required this.activeSessions,
    required this.recentSessions,
  });

  final int totalClasses;
  final int totalStudents;
  final int todaySessions;
  final List<AttendanceSession> activeSessions;
  final List<AttendanceSession> recentSessions;
}

/// Student record row paired with session student info for session editing.
class SessionStudentEntry {
  const SessionStudentEntry({
    required this.student,
    this.record,
  });

  final UserProfile student;
  final AttendanceRecord? record;

  AttendanceStatus get effectiveStatus =>
      record?.status ?? AttendanceStatus.absent;
}

import 'attendance_record.dart';
import 'attendance_session.dart';
import 'classroom.dart';
import 'report_models.dart';

/// Lifecycle status for a class scheduled on a given day.
enum ScheduledClassStatus {
  upcoming,
  live,
  done;

  static ScheduledClassStatus fromRaw(String? raw) {
    switch ((raw ?? '').toLowerCase()) {
      case 'live':
        return ScheduledClassStatus.live;
      case 'done':
        return ScheduledClassStatus.done;
      default:
        return ScheduledClassStatus.upcoming;
    }
  }

  String get label {
    switch (this) {
      case ScheduledClassStatus.upcoming:
        return 'Upcoming';
      case ScheduledClassStatus.live:
        return 'Live';
      case ScheduledClassStatus.done:
        return 'Done';
    }
  }
}

/// Class scheduled to run on the target dashboard date.
class TodayScheduledClass {
  const TodayScheduledClass({
    required this.id,
    required this.name,
    required this.subject,
    required this.classCode,
    this.startTime,
    this.endTime,
    this.timezone = 'Asia/Kolkata',
    this.enrolledCount = 0,
    this.activeSessionId,
    this.status = ScheduledClassStatus.upcoming,
  });

  final String id;
  final String name;
  final String subject;
  final String classCode;
  final String? startTime;
  final String? endTime;
  final String timezone;
  final int enrolledCount;
  final String? activeSessionId;
  final ScheduledClassStatus status;

  String get timeRangeLabel {
    final start = Classroom.formatTimeString(startTime);
    final end = Classroom.formatTimeString(endTime);
    if (start.isEmpty && end.isEmpty) return 'Time not set';
    if (end.isEmpty) return start;
    return '$start - $end';
  }

  factory TodayScheduledClass.fromJson(Map<String, dynamic> json) {
    return TodayScheduledClass(
      id: json['id'] as String,
      name: (json['name'] as String?) ?? '',
      subject: (json['subject'] as String?) ?? '',
      classCode: (json['class_code'] as String?) ?? '',
      startTime: json['start_time'] as String?,
      endTime: json['end_time'] as String?,
      timezone: (json['timezone'] as String?) ?? 'Asia/Kolkata',
      enrolledCount: (json['enrolled_count'] as num?)?.toInt() ?? 0,
      activeSessionId: json['active_session_id'] as String?,
      status: ScheduledClassStatus.fromRaw(json['status'] as String?),
    );
  }
}

/// Compact summary of the most recent session of a class.
class LastSessionBrief {
  const LastSessionBrief({
    required this.id,
    required this.startsAt,
    required this.isActive,
    required this.presentCount,
    required this.lateCount,
    required this.absentCount,
  });

  final String id;
  final DateTime startsAt;
  final bool isActive;
  final int presentCount;
  final int lateCount;
  final int absentCount;

  factory LastSessionBrief.fromJson(Map<String, dynamic> json) {
    return LastSessionBrief(
      id: json['id'] as String,
      startsAt:
          DateTime.tryParse((json['starts_at'] as String?) ?? '') ??
          DateTime.now(),
      isActive: (json['is_active'] as bool?) ?? false,
      presentCount: (json['present_count'] as num?)?.toInt() ?? 0,
      lateCount: (json['late_count'] as num?)?.toInt() ?? 0,
      absentCount: (json['absent_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Dashboard class card with overall percentage, last session stats, and <75% count.
class TeacherClassCard {
  const TeacherClassCard({
    required this.classroom,
    required this.lowAttendanceCount,
    this.lastSession,
  });

  final Classroom classroom;
  final int lowAttendanceCount;
  final LastSessionBrief? lastSession;

  factory TeacherClassCard.fromJson(Map<String, dynamic> json) {
    final last = json['last_session'];
    return TeacherClassCard(
      classroom: Classroom.fromJson(json),
      lowAttendanceCount: (json['low_attendance_count'] as num?)?.toInt() ?? 0,
      lastSession: last is Map<String, dynamic>
          ? LastSessionBrief.fromJson(last)
          : null,
    );
  }
}

/// One day's aggregated attendance point for the 7/30 day trend chart.
class DailyAttendancePoint {
  const DailyAttendancePoint({
    required this.date,
    required this.presentCount,
    required this.lateCount,
    required this.absentCount,
    required this.totalRecords,
    this.attendancePercentage,
  });

  final String date; // YYYY-MM-DD
  final int presentCount;
  final int lateCount;
  final int absentCount;
  final int totalRecords;
  final double? attendancePercentage;

  DateTime? get parsedDate => DateTime.tryParse(date);

  factory DailyAttendancePoint.fromJson(Map<String, dynamic> json) {
    return DailyAttendancePoint(
      date: (json['date'] as String?) ?? '',
      presentCount: (json['present_count'] as num?)?.toInt() ?? 0,
      lateCount: (json['late_count'] as num?)?.toInt() ?? 0,
      absentCount: (json['absent_count'] as num?)?.toInt() ?? 0,
      totalRecords: (json['total_records'] as num?)?.toInt() ?? 0,
      attendancePercentage: (json['attendance_percentage'] as num?)?.toDouble(),
    );
  }
}

/// Comprehensive teacher dashboard payload returned by `get_teacher_dashboard`.
class TeacherDashboardOverview {
  const TeacherDashboardOverview({
    required this.date,
    required this.timezone,
    required this.totalClasses,
    required this.totalStudents,
    required this.todaySessionsCount,
    required this.todayPresent,
    required this.todayLate,
    required this.todayAbsent,
    required this.todayScheduledClasses,
    required this.classCards,
    required this.activeSessions,
    required this.recentSessions,
    required this.dailyTrend,
    required this.fetchedAt,
  });

  final String date; // YYYY-MM-DD
  final String timezone;
  final int totalClasses;
  final int totalStudents;
  final int todaySessionsCount;
  final int todayPresent;
  final int todayLate;
  final int todayAbsent;
  final List<TodayScheduledClass> todayScheduledClasses;
  final List<TeacherClassCard> classCards;
  final List<AttendanceSession> activeSessions;
  final List<SessionReportSummary> recentSessions;
  final List<DailyAttendancePoint> dailyTrend;
  final DateTime fetchedAt;

  factory TeacherDashboardOverview.fromJson(Map<String, dynamic> json) {
    final todayList = (json['today_scheduled_classes'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(TodayScheduledClass.fromJson)
        .toList();
    final cardsList = (json['class_cards'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(TeacherClassCard.fromJson)
        .toList();
    final activeList = (json['active_sessions'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map((row) => AttendanceSession.fromJson(row))
        .toList();
    final recentList = (json['recent_sessions'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(
          (row) => SessionReportSummary(
            session: AttendanceSession.fromJson({
              'id': row['session_id'] ?? row['id'],
              'class_id': row['class_id'] ?? '',
              'teacher_id': row['teacher_id'] ?? '',
              'session_code': row['session_code'] ?? '',
              'starts_at': row['starts_at'],
              'expires_at': row['expires_at'] ?? row['starts_at'],
              'is_active': row['is_active'] ?? false,
              'created_at': row['created_at'] ?? row['starts_at'],
              'class_name': row['class_name'],
              'subject': row['subject'],
            }),
            presentCount: (row['present_count'] as num?)?.toInt() ?? 0,
            lateCount: (row['late_count'] as num?)?.toInt() ?? 0,
            absentCount: (row['absent_count'] as num?)?.toInt() ?? 0,
            totalEnrolled:
                ((row['present_count'] as num?)?.toInt() ?? 0) +
                ((row['late_count'] as num?)?.toInt() ?? 0) +
                ((row['absent_count'] as num?)?.toInt() ?? 0),
          ),
        )
        .toList();
    final trendList = (json['daily_trend'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(DailyAttendancePoint.fromJson)
        .toList();

    return TeacherDashboardOverview(
      date: (json['date'] as String?) ?? '',
      timezone: (json['timezone'] as String?) ?? 'Asia/Kolkata',
      totalClasses: (json['total_classes'] as num?)?.toInt() ?? 0,
      totalStudents: (json['total_students'] as num?)?.toInt() ?? 0,
      todaySessionsCount: (json['today_sessions_count'] as num?)?.toInt() ?? 0,
      todayPresent: (json['today_present'] as num?)?.toInt() ?? 0,
      todayLate: (json['today_late'] as num?)?.toInt() ?? 0,
      todayAbsent: (json['today_absent'] as num?)?.toInt() ?? 0,
      todayScheduledClasses: todayList,
      classCards: cardsList,
      activeSessions: activeList,
      recentSessions: recentList,
      dailyTrend: trendList,
      fetchedAt: DateTime.now(),
    );
  }
}

/// Column definition for each session in `get_class_attendance_sheet`.
class SheetSessionColumn {
  const SheetSessionColumn({
    required this.id,
    required this.startsAt,
    required this.expiresAt,
    required this.isActive,
    this.finalizedAt,
    required this.localDate,
    required this.presentCount,
    required this.lateCount,
    required this.absentCount,
  });

  final String id;
  final DateTime startsAt;
  final DateTime expiresAt;
  final bool isActive;
  final DateTime? finalizedAt;
  final String localDate;
  final int presentCount;
  final int lateCount;
  final int absentCount;

  factory SheetSessionColumn.fromJson(Map<String, dynamic> json) {
    return SheetSessionColumn(
      id: json['id'] as String,
      startsAt:
          DateTime.tryParse((json['starts_at'] as String?) ?? '') ??
          DateTime.now(),
      expiresAt:
          DateTime.tryParse((json['expires_at'] as String?) ?? '') ??
          DateTime.now(),
      isActive: (json['is_active'] as bool?) ?? false,
      finalizedAt: json['finalized_at'] != null
          ? DateTime.tryParse(json['finalized_at'] as String)
          : null,
      localDate: (json['local_date'] as String?) ?? '',
      presentCount: (json['present_count'] as num?)?.toInt() ?? 0,
      lateCount: (json['late_count'] as num?)?.toInt() ?? 0,
      absentCount: (json['absent_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One student's aggregated attendance metrics and per-session statuses.
class SheetStudentRow {
  const SheetStudentRow({
    required this.studentId,
    this.rollNumber,
    required this.name,
    required this.email,
    required this.joinedAt,
    required this.presentCount,
    required this.lateCount,
    required this.absentCount,
    required this.totalSessions,
    required this.percentage,
    this.marks,
    required this.sessionStatuses,
  });

  final String studentId;
  final String? rollNumber;
  final String name;
  final String email;
  final DateTime joinedAt;
  final int presentCount;
  final int lateCount;
  final int absentCount;
  final int totalSessions;
  final double percentage;
  final double? marks;
  final Map<String, AttendanceStatus?> sessionStatuses;

  bool get isLowAttendance => totalSessions > 0 && percentage < 75.0;

  factory SheetStudentRow.fromJson(Map<String, dynamic> json) {
    final rawStatuses = json['session_statuses'];
    final statusMap = <String, AttendanceStatus?>{};
    if (rawStatuses is Map<String, dynamic>) {
      for (final entry in rawStatuses.entries) {
        final rawVal = entry.value as String?;
        statusMap[entry.key] = rawVal != null
            ? AttendanceStatus.fromString(rawVal)
            : null;
      }
    }

    return SheetStudentRow(
      studentId: json['student_id'] as String,
      rollNumber: json['roll_number'] as String?,
      name: (json['name'] as String?) ?? 'Student',
      email: (json['email'] as String?) ?? '',
      joinedAt:
          DateTime.tryParse((json['joined_at'] as String?) ?? '') ??
          DateTime.now(),
      presentCount: (json['present_count'] as num?)?.toInt() ?? 0,
      lateCount: (json['late_count'] as num?)?.toInt() ?? 0,
      absentCount: (json['absent_count'] as num?)?.toInt() ?? 0,
      totalSessions: (json['total_sessions'] as num?)?.toInt() ?? 0,
      percentage: (json['percentage'] as num?)?.toDouble() ?? 0.0,
      marks: (json['marks'] as num?)?.toDouble(),
      sessionStatuses: statusMap,
    );
  }
}

/// Full class attendance sheet payload returned by `get_class_attendance_sheet`.
class ClassAttendanceSheet {
  const ClassAttendanceSheet({
    required this.classroom,
    required this.sessions,
    required this.students,
  });

  final Classroom classroom;
  final List<SheetSessionColumn> sessions;
  final List<SheetStudentRow> students;

  factory ClassAttendanceSheet.fromJson(Map<String, dynamic> json) {
    final classMap = json['class'] as Map<String, dynamic>? ?? const {};
    final sessionList = (json['sessions'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(SheetSessionColumn.fromJson)
        .toList();
    final studentList = (json['students'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(SheetStudentRow.fromJson)
        .toList();

    return ClassAttendanceSheet(
      classroom: Classroom.fromJson(classMap),
      sessions: sessionList,
      students: studentList,
    );
  }
}

/// Student's session-by-session item from `get_my_class_attendance`.
class StudentClassSessionItem {
  const StudentClassSessionItem({
    required this.sessionId,
    required this.startsAt,
    required this.localDate,
    required this.isActive,
    this.status,
    this.markedAt,
  });

  final String sessionId;
  final DateTime startsAt;
  final String localDate;
  final bool isActive;
  final AttendanceStatus? status;
  final DateTime? markedAt;

  factory StudentClassSessionItem.fromJson(Map<String, dynamic> json) {
    final rawStatus = json['status'] as String?;
    return StudentClassSessionItem(
      sessionId: json['session_id'] as String,
      startsAt:
          DateTime.tryParse((json['starts_at'] as String?) ?? '') ??
          DateTime.now(),
      localDate: (json['local_date'] as String?) ?? '',
      isActive: (json['is_active'] as bool?) ?? false,
      status: rawStatus != null ? AttendanceStatus.fromString(rawStatus) : null,
      markedAt: json['marked_at'] != null
          ? DateTime.tryParse(json['marked_at'] as String)
          : null,
    );
  }
}

/// Student's own marks & session history returned by `get_my_class_attendance`.
class StudentClassDetailData {
  const StudentClassDetailData({
    required this.classroom,
    required this.joinedAt,
    required this.presentCount,
    required this.lateCount,
    required this.absentCount,
    required this.totalSessions,
    required this.percentage,
    this.marks,
    this.attendanceMaxMarks,
    required this.lateCountsAs,
    required this.sessions,
  });

  final Classroom classroom;
  final DateTime joinedAt;
  final int presentCount;
  final int lateCount;
  final int absentCount;
  final int totalSessions;
  final double percentage;
  final double? marks;
  final double? attendanceMaxMarks;
  final double lateCountsAs;
  final List<StudentClassSessionItem> sessions;

  factory StudentClassDetailData.fromJson(Map<String, dynamic> json) {
    final classMap = json['class'] as Map<String, dynamic>? ?? const {};
    final sessionsList = (json['sessions'] as List? ?? [])
        .whereType<Map<String, dynamic>>()
        .map(StudentClassSessionItem.fromJson)
        .toList();

    return StudentClassDetailData(
      classroom: Classroom.fromJson(classMap),
      joinedAt:
          DateTime.tryParse((json['joined_at'] as String?) ?? '') ??
          DateTime.now(),
      presentCount: (json['present_count'] as num?)?.toInt() ?? 0,
      lateCount: (json['late_count'] as num?)?.toInt() ?? 0,
      absentCount: (json['absent_count'] as num?)?.toInt() ?? 0,
      totalSessions: (json['total_sessions'] as num?)?.toInt() ?? 0,
      percentage: (json['percentage'] as num?)?.toDouble() ?? 0.0,
      marks: (json['marks'] as num?)?.toDouble(),
      attendanceMaxMarks: (json['attendance_max_marks'] as num?)?.toDouble(),
      lateCountsAs: (json['late_counts_as'] as num?)?.toDouble() ?? 1.0,
      sessions: sessionsList,
    );
  }
}

/// Represents a class created by a teacher or joined by a student.
class Classroom {
  const Classroom({
    required this.id,
    required this.teacherId,
    required this.name,
    required this.subject,
    required this.classCode,
    required this.createdAt,
    this.teacherName,
    this.enrolledCount = 0,
    this.attendancePercentage,
    this.daysOfWeek = const [],
    this.startTime,
    this.endTime,
    this.timezone = 'Asia/Kolkata',
    this.attendanceMaxMarks,
    this.lateCountsAs = 1.0,
    this.presentCount,
    this.lateCount,
    this.absentCount,
    this.totalSessions,
    this.marks,
    this.joinedAt,
  });

  final String id;
  final String teacherId;
  final String name;
  final String subject;
  final String classCode;
  final DateTime createdAt;
  final String? teacherName;
  final int enrolledCount;
  final double? attendancePercentage;

  /// ISO days of week: 1 = Mon .. 7 = Sun.
  final List<int> daysOfWeek;

  /// Stored as HH:mm:ss or HH:mm (24h local class time).
  final String? startTime;
  final String? endTime;
  final String timezone;
  final double? attendanceMaxMarks;
  final double lateCountsAs;

  // Optional per-student breakdown returned by student summary RPCs.
  final int? presentCount;
  final int? lateCount;
  final int? absentCount;
  final int? totalSessions;
  final double? marks;
  final DateTime? joinedAt;

  static const Map<int, String> weekdayShortLabels = {
    1: 'Mon',
    2: 'Tue',
    3: 'Wed',
    4: 'Thu',
    5: 'Fri',
    6: 'Sat',
    7: 'Sun',
  };

  /// Rounds [value] to 2 decimal places consistently with SQL `ROUND(..., 2)`.
  static double round2(double value) => (value * 100).roundToDouble() / 100.0;

  /// Computes attendance percentage:
  /// `(present + late * lateCountsAs) / totalSessions * 100`, rounded to 2 decimals.
  static double computePercentage({
    required int presentCount,
    required int lateCount,
    required int totalSessions,
    double lateCountsAs = 1.0,
  }) {
    if (totalSessions <= 0) return 0.0;
    final weighted = presentCount + (lateCount * lateCountsAs);
    return round2((weighted / totalSessions) * 100.0);
  }

  /// Computes attendance marks:
  /// `percentage / 100 * maxMarks`, rounded to 2 decimals (`null` if unset).
  static double? computeMarks({
    required double percentage,
    double? maxMarks,
  }) {
    if (maxMarks == null) return null;
    return round2((percentage / 100.0) * maxMarks);
  }

  /// Parses `HH:mm` or `HH:mm:ss` into `(hour, minute)`.
  static (int hour, int minute)? parseTimeParts(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parts = raw.trim().split(':');
    if (parts.length < 2) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return null;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
    return (hour, minute);
  }

  /// Formats `HH:mm:ss` into `10:00 AM`.
  static String formatTimeString(String? raw) {
    final parts = parseTimeParts(raw);
    if (parts == null) return '';
    final (hour, minute) = parts;
    final period = hour >= 12 ? 'PM' : 'AM';
    final hour12 = hour % 12 == 0 ? 12 : hour % 12;
    final minStr = minute.toString().padLeft(2, '0');
    return '$hour12:$minStr $period';
  }

  /// Formats marks/decimals without unnecessary trailing `.00` (`5.00` -> `5`, `4.25` -> `4.25`).
  static String formatCompactNumber(double value) {
    final rounded = round2(value);
    if ((rounded - rounded.roundToDouble()).abs() < 0.005) {
      return rounded.round().toString();
    }
    final text = rounded.toStringAsFixed(2);
    return text.endsWith('0') ? text.substring(0, text.length - 1) : text;
  }

  bool get hasSchedule =>
      daysOfWeek.isNotEmpty && startTime != null && endTime != null;

  String get daysSummary {
    if (daysOfWeek.isEmpty) return '';
    final sorted = [...daysOfWeek]..sort();
    return sorted.map((d) => weekdayShortLabels[d] ?? '$d').join(', ');
  }

  String get timeRangeSummary {
    final start = formatTimeString(startTime);
    final end = formatTimeString(endTime);
    if (start.isEmpty && end.isEmpty) return '';
    if (end.isEmpty) return start;
    return '$start - $end';
  }

  String get scheduleSummary {
    if (!hasSchedule) return 'Schedule not set';
    return '$daysSummary • $timeRangeSummary';
  }

  factory Classroom.fromJson(Map<String, dynamic> json) {
    final enrollments = json['enrollments'];
    int parsedCount = (json['enrolled_count'] as num?)?.toInt() ?? 0;
    if (parsedCount == 0 && enrollments is List && enrollments.isNotEmpty) {
      final first = enrollments.first;
      if (first is Map<String, dynamic> && first['count'] != null) {
        parsedCount = (first['count'] as num).toInt();
      } else {
        parsedCount = enrollments.length;
      }
    }

    final profiles = json['profiles'];
    String? resolvedTeacherName = json['teacher_name'] as String?;
    if (resolvedTeacherName == null && profiles is Map<String, dynamic>) {
      resolvedTeacherName = profiles['full_name'] as String?;
    }

    final rawDays = json['days_of_week'];
    final parsedDays = <int>[];
    if (rawDays is List) {
      for (final d in rawDays) {
        final v = (d as num?)?.toInt();
        if (v != null && v >= 1 && v <= 7) {
          parsedDays.add(v);
        }
      }
    }
    parsedDays.sort();

    final pct = (json['attendance_percentage'] ?? json['percentage']) as num?;

    return Classroom(
      id: json['id'] as String,
      teacherId: (json['teacher_id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      subject: (json['subject'] as String?) ?? '',
      classCode: (json['class_code'] as String?) ?? '',
      createdAt:
          DateTime.tryParse((json['created_at'] as String?) ?? '') ??
          DateTime.now(),
      teacherName: resolvedTeacherName,
      enrolledCount: parsedCount,
      attendancePercentage: pct?.toDouble(),
      daysOfWeek: parsedDays,
      startTime: json['start_time'] as String?,
      endTime: json['end_time'] as String?,
      timezone: ((json['timezone'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['timezone'] as String).trim()
          : 'Asia/Kolkata',
      attendanceMaxMarks: (json['attendance_max_marks'] as num?)?.toDouble(),
      lateCountsAs: (json['late_counts_as'] as num?)?.toDouble() ?? 1.0,
      presentCount: (json['present_count'] as num?)?.toInt(),
      lateCount: (json['late_count'] as num?)?.toInt(),
      absentCount: (json['absent_count'] as num?)?.toInt(),
      totalSessions: (json['total_sessions'] as num?)?.toInt(),
      marks: (json['marks'] as num?)?.toDouble(),
      joinedAt: json['joined_at'] != null
          ? DateTime.tryParse(json['joined_at'] as String)
          : null,
    );
  }

  Classroom copyWith({
    String? name,
    String? subject,
    String? teacherName,
    int? enrolledCount,
    double? attendancePercentage,
    List<int>? daysOfWeek,
    String? startTime,
    String? endTime,
    String? timezone,
    double? attendanceMaxMarks,
    bool clearMaxMarks = false,
    double? lateCountsAs,
    int? presentCount,
    int? lateCount,
    int? absentCount,
    int? totalSessions,
    double? marks,
    DateTime? joinedAt,
  }) {
    return Classroom(
      id: id,
      teacherId: teacherId,
      name: name ?? this.name,
      subject: subject ?? this.subject,
      classCode: classCode,
      createdAt: createdAt,
      teacherName: teacherName ?? this.teacherName,
      enrolledCount: enrolledCount ?? this.enrolledCount,
      attendancePercentage: attendancePercentage ?? this.attendancePercentage,
      daysOfWeek: daysOfWeek ?? this.daysOfWeek,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      timezone: timezone ?? this.timezone,
      attendanceMaxMarks: clearMaxMarks
          ? null
          : (attendanceMaxMarks ?? this.attendanceMaxMarks),
      lateCountsAs: lateCountsAs ?? this.lateCountsAs,
      presentCount: presentCount ?? this.presentCount,
      lateCount: lateCount ?? this.lateCount,
      absentCount: absentCount ?? this.absentCount,
      totalSessions: totalSessions ?? this.totalSessions,
      marks: clearMaxMarks ? null : (marks ?? this.marks),
      joinedAt: joinedAt ?? this.joinedAt,
    );
  }
}

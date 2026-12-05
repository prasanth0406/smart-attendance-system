/// Status of an attendance record.
enum AttendanceStatus {
  present('present', 'Present'),
  late('late', 'Late'),
  absent('absent', 'Absent');

  const AttendanceStatus(this.value, this.label);
  final String value;
  final String label;

  static AttendanceStatus fromString(String? raw) {
    return AttendanceStatus.values.firstWhere(
      (s) => s.value == raw?.toLowerCase().trim(),
      orElse: () => AttendanceStatus.absent,
    );
  }
}

/// Attendance record stored in `public.attendance_records`.
class AttendanceRecord {
  const AttendanceRecord({
    required this.id,
    required this.sessionId,
    required this.classId,
    required this.studentId,
    required this.status,
    required this.markedAt,
    this.studentName,
    this.studentEmail,
    this.rollNumber,
    this.className,
    this.subject,
  });

  final String id;
  final String sessionId;
  final String classId;
  final String studentId;
  final AttendanceStatus status;
  final DateTime markedAt;
  final String? studentName;
  final String? studentEmail;
  final String? rollNumber;
  final String? className;
  final String? subject;

  factory AttendanceRecord.fromJson(Map<String, dynamic> json) {
    final profile = json['profiles'];
    final classroom = json['classes'];
    return AttendanceRecord(
      id: json['id'] as String,
      sessionId: json['session_id'] as String,
      classId: json['class_id'] as String,
      studentId: json['student_id'] as String,
      status: AttendanceStatus.fromString(json['status'] as String?),
      markedAt: DateTime.tryParse((json['marked_at'] as String?) ?? '') ??
          DateTime.now(),
      studentName: profile is Map<String, dynamic>
          ? profile['full_name'] as String?
          : json['student_name'] as String?,
      studentEmail: profile is Map<String, dynamic>
          ? profile['email'] as String?
          : null,
      rollNumber: profile is Map<String, dynamic>
          ? profile['roll_number'] as String?
          : json['roll_number'] as String?,
      className: classroom is Map<String, dynamic>
          ? classroom['name'] as String?
          : json['class_name'] as String?,
      subject: classroom is Map<String, dynamic>
          ? classroom['subject'] as String?
          : json['subject'] as String?,
    );
  }
}

/// Result returned from the `mark_attendance` RPC.
class MarkAttendanceResult {
  const MarkAttendanceResult({
    required this.recordId,
    required this.sessionId,
    required this.classId,
    required this.className,
    required this.subject,
    required this.status,
    required this.markedAt,
  });

  final String recordId;
  final String sessionId;
  final String classId;
  final String className;
  final String subject;
  final AttendanceStatus status;
  final DateTime markedAt;

  factory MarkAttendanceResult.fromJson(Map<String, dynamic> json) {
    return MarkAttendanceResult(
      recordId: (json['record_id'] as String?) ?? '',
      sessionId: (json['session_id'] as String?) ?? '',
      classId: (json['class_id'] as String?) ?? '',
      className: (json['class_name'] as String?) ?? '',
      subject: (json['subject'] as String?) ?? '',
      status: AttendanceStatus.fromString(json['status'] as String?),
      markedAt: DateTime.tryParse((json['marked_at'] as String?) ?? '') ??
          DateTime.now(),
    );
  }
}

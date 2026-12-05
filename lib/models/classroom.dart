/// Represents a class created by a teacher.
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

  factory Classroom.fromJson(Map<String, dynamic> json) {
    final profile = json['profiles'];
    String? resolvedTeacherName = json['teacher_name'] as String?;
    if (resolvedTeacherName == null && profile is Map<String, dynamic>) {
      resolvedTeacherName = profile['full_name'] as String?;
    }

    int count = (json['enrolled_count'] as int?) ?? 0;
    final enrollments = json['enrollments'];
    if (enrollments is List && enrollments.isNotEmpty) {
      final first = enrollments.first;
      if (first is Map<String, dynamic> && first['count'] is int) {
        count = first['count'] as int;
      } else {
        count = enrollments.length;
      }
    }

    return Classroom(
      id: json['id'] as String,
      teacherId: (json['teacher_id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      subject: (json['subject'] as String?) ?? '',
      classCode: (json['class_code'] as String?) ?? '',
      createdAt: DateTime.tryParse((json['created_at'] as String?) ?? '') ??
          DateTime.now(),
      teacherName: resolvedTeacherName,
      enrolledCount: count,
      attendancePercentage: (json['attendance_percentage'] as num?)?.toDouble(),
    );
  }

  Classroom copyWith({
    String? name,
    String? subject,
    String? teacherName,
    int? enrolledCount,
    double? attendancePercentage,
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
    );
  }
}

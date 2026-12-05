import 'classroom.dart';
import 'user_profile.dart';

/// Represents a student's enrollment in a class.
class Enrollment {
  const Enrollment({
    required this.id,
    required this.classId,
    required this.studentId,
    required this.joinedAt,
    this.student,
    this.classroom,
  });

  final String id;
  final String classId;
  final String studentId;
  final DateTime joinedAt;
  final UserProfile? student;
  final Classroom? classroom;

  factory Enrollment.fromJson(Map<String, dynamic> json) {
    final studentJson = json['profiles'];
    final classJson = json['classes'];
    return Enrollment(
      id: json['id'] as String,
      classId: json['class_id'] as String,
      studentId: json['student_id'] as String,
      joinedAt: DateTime.tryParse((json['joined_at'] as String?) ?? '') ??
          DateTime.now(),
      student: studentJson is Map<String, dynamic>
          ? UserProfile.fromJson(studentJson)
          : null,
      classroom: classJson is Map<String, dynamic>
          ? Classroom.fromJson(classJson)
          : null,
    );
  }
}

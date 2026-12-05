/// Role assigned to a user account.
enum UserRole {
  teacher('teacher', 'Teacher'),
  student('student', 'Student');

  const UserRole(this.value, this.label);
  final String value;
  final String label;

  static UserRole fromString(String? raw) {
    return UserRole.values.firstWhere(
      (r) => r.value == raw?.toLowerCase().trim(),
      orElse: () => UserRole.student,
    );
  }
}

/// Profile record stored in `public.profiles`.
class UserProfile {
  const UserProfile({
    required this.id,
    required this.fullName,
    required this.email,
    required this.role,
    this.rollNumber,
    this.employeeId,
    required this.createdAt,
  });

  final String id;
  final String fullName;
  final String email;
  final UserRole role;
  final String? rollNumber;
  final String? employeeId;
  final DateTime createdAt;

  String? get identifier => role == UserRole.student ? rollNumber : employeeId;

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: json['id'] as String,
      fullName: (json['full_name'] as String?) ?? '',
      email: (json['email'] as String?) ?? '',
      role: UserRole.fromString(json['role'] as String?),
      rollNumber: json['roll_number'] as String?,
      employeeId: json['employee_id'] as String?,
      createdAt: DateTime.tryParse((json['created_at'] as String?) ?? '') ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'full_name': fullName,
      'email': email,
      'role': role.value,
      'roll_number': rollNumber,
      'employee_id': employeeId,
      'created_at': createdAt.toIso8601String(),
    };
  }

  UserProfile copyWith({
    String? fullName,
    String? email,
    UserRole? role,
    String? rollNumber,
    String? employeeId,
  }) {
    return UserProfile(
      id: id,
      fullName: fullName ?? this.fullName,
      email: email ?? this.email,
      role: role ?? this.role,
      rollNumber: rollNumber ?? this.rollNumber,
      employeeId: employeeId ?? this.employeeId,
      createdAt: createdAt,
    );
  }
}

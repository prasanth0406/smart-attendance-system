import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/utils/app_utils.dart';
import '../models/attendance_analytics_models.dart';
import '../models/attendance_record.dart';
import '../models/attendance_session.dart';
import '../models/classroom.dart';
import '../models/enrollment.dart';
import '../models/report_models.dart';
import '../models/user_profile.dart';

/// Handles all Supabase database & realtime operations for classes, sessions, and attendance.
class AttendanceService {
  AttendanceService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;
  Duration _serverClockOffset = Duration.zero;

  Future<Duration> _syncServerClockOffset() async {
    try {
      final raw = await _client.rpc('get_server_time');
      final parsed = DateTime.tryParse(raw.toString())?.toUtc();
      if (parsed != null) {
        _serverClockOffset = parsed.difference(DateTime.now().toUtc());
      }
    } catch (_) {
      // Keep existing offset if RPC fails transiently.
    }
    return _serverClockOffset;
  }

  // ===========================================================================
  // TEACHER OPERATIONS
  // ===========================================================================

  /// Fetches all classes owned by [teacherId] along with enrollment counts.
  Future<List<Classroom>> fetchTeacherClasses(String teacherId) async {
    final rows = await _client
        .from('classes')
        .select('*, enrollments(count)')
        .eq('teacher_id', teacherId)
        .order('created_at', ascending: false);

    return (rows as List<dynamic>)
        .map((e) => Classroom.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Creates a new class with a unique 6-character join code and optional schedule.
  Future<Classroom> createClass({
    required String teacherId,
    required String name,
    required String subject,
    List<int>? daysOfWeek,
    String? startTime,
    String? endTime,
    String timezone = 'Asia/Kolkata',
    double? attendanceMaxMarks,
    double lateCountsAs = 1.0,
  }) async {
    for (int attempt = 0; attempt < 5; attempt++) {
      final code = AppUtils.generateClassCode();
      try {
        final payload = <String, dynamic>{
          'teacher_id': teacherId,
          'name': name.trim(),
          'subject': subject.trim(),
          'class_code': code,
          'timezone': timezone,
          'late_counts_as': lateCountsAs,
          'days_of_week': ?daysOfWeek,
          'start_time': ?startTime,
          'end_time': ?endTime,
          'attendance_max_marks': attendanceMaxMarks,
        };
        final row = await _client
            .from('classes')
            .insert(payload)
            .select('*, enrollments(count)')
            .single();
        return Classroom.fromJson(row);
      } on PostgrestException catch (e) {
        if (e.code == '23505' && attempt < 4) {
          continue; // Retry if generated code collides.
        }
        rethrow;
      }
    }
    throw Exception('Could not generate a unique class code. Please retry.');
  }

  /// Updates schedule and grading settings for an existing class.
  Future<Classroom> updateClassSettings({
    required String classId,
    required List<int> daysOfWeek,
    required String? startTime,
    required String? endTime,
    String timezone = 'Asia/Kolkata',
    double? attendanceMaxMarks,
    double lateCountsAs = 1.0,
  }) async {
    final row = await _client
        .from('classes')
        .update({
          'days_of_week': daysOfWeek,
          'start_time': startTime,
          'end_time': endTime,
          'timezone': timezone,
          'attendance_max_marks': attendanceMaxMarks,
          'late_counts_as': lateCountsAs,
        })
        .eq('id', classId)
        .select('*, enrollments(count)')
        .single();
    return Classroom.fromJson(row);
  }

  /// Deletes a class owned by the current teacher.
  Future<void> deleteClass(String classId) async {
    await _client.from('classes').delete().eq('id', classId);
  }

  /// Fetches all students enrolled in [classId].
  Future<List<Enrollment>> fetchEnrolledStudents(String classId) async {
    final rows = await _client
        .from('enrollments')
        .select('*, profiles(*)')
        .eq('class_id', classId)
        .order('joined_at', ascending: true);

    return (rows as List<dynamic>)
        .map((e) => Enrollment.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Fetches dashboard statistics for [teacherId].
  Future<TeacherDashboardStats> fetchTeacherDashboardStats(
    String teacherId,
  ) async {
    final classes = await fetchTeacherClasses(teacherId);
    final classIds = classes.map((c) => c.id).toList();

    int totalStudents = 0;
    if (classIds.isNotEmpty) {
      final enrollmentRows = await _client
          .from('enrollments')
          .select('student_id')
          .inFilter('class_id', classIds);
      final uniqueStudents = (enrollmentRows as List<dynamic>)
          .map((e) => (e as Map<String, dynamic>)['student_id'] as String)
          .toSet();
      totalStudents = uniqueStudents.length;
    }

    final offset = await _syncServerClockOffset();
    final sessionRows = await _client
        .from('attendance_sessions')
        .select('*, classes(name, subject)')
        .eq('teacher_id', teacherId)
        .order('starts_at', ascending: false)
        .limit(30);

    final sessions = (sessionRows as List<dynamic>)
        .map(
          (e) => AttendanceSession.fromJson(
            e as Map<String, dynamic>,
            clockOffset: offset,
          ),
        )
        .toList();

    final serverNowLocal = DateTime.now().toUtc().add(offset).toLocal();
    final todayStart = DateTime(
      serverNowLocal.year,
      serverNowLocal.month,
      serverNowLocal.day,
    );
    final todaySessions = sessions.where((s) {
      final local = s.startsAt.toLocal();
      return !local.isBefore(todayStart);
    }).length;

    final activeSessions = sessions.where((s) => s.isCurrentlyActive).toList();

    return TeacherDashboardStats(
      totalClasses: classes.length,
      totalStudents: totalStudents,
      todaySessions: todaySessions,
      activeSessions: activeSessions,
      recentSessions: sessions.take(6).toList(),
    );
  }

  /// Starts a new live attendance session for [classId] using the server clock.
  Future<AttendanceSession> startAttendanceSession({
    required String classId,
    required String teacherId,
    required int durationMinutes,
    bool requireBle = true,
  }) async {
    final sessionCode = AppUtils.generateSessionCode();
    final row = await _client.rpc(
      'start_attendance_session',
      params: {
        'p_class_id': classId,
        'p_session_code': sessionCode,
        'p_duration_minutes': durationMinutes,
        'p_require_ble': requireBle,
      },
    );

    final session = AttendanceSession.fromJson(row as Map<String, dynamic>);
    _serverClockOffset = session.clockOffset;
    return session;
  }

  /// Fetches the current rotating QR token and slot timing for [sessionId].
  Future<QrTokenData> fetchCurrentQrToken(String sessionId) async {
    final row = await _client.rpc(
      'get_current_qr_token',
      params: {'p_session_id': sessionId},
    );
    final data = QrTokenData.fromJson(row as Map<String, dynamic>);
    _serverClockOffset = data.clockOffset;
    return data;
  }

  /// Ends an active session and automatically marks unrecorded students absent.
  Future<void> endAttendanceSession(String sessionId) async {
    await _client.rpc(
      'finalize_session',
      params: {'p_session_id': sessionId},
    );
  }

  /// Streams realtime attendance_records updates for [sessionId].
  Stream<List<AttendanceRecord>> streamSessionRecords(String sessionId) {
    return _client
        .from('attendance_records')
        .stream(primaryKey: ['id'])
        .eq('session_id', sessionId)
        .order('marked_at', ascending: false)
        .map(
          (rows) => rows.map(AttendanceRecord.fromJson).toList(),
        );
  }

  /// Fetches a single session by ID with class metadata.
  Future<AttendanceSession> fetchSessionById(String sessionId) async {
    final row = await _client
        .from('attendance_sessions')
        .select('*, classes(name, subject)')
        .eq('id', sessionId)
        .single();
    return AttendanceSession.fromJson(row);
  }

  /// Fetches all enrolled students and their attendance status for [sessionId].
  Future<List<SessionStudentEntry>> fetchSessionStudentEntries(
    AttendanceSession session,
  ) async {
    final enrollments = await fetchEnrolledStudents(session.classId);
    final recordRows = await _client
        .from('attendance_records')
        .select('*, profiles(*)')
        .eq('session_id', session.id);

    final recordsByStudent = <String, AttendanceRecord>{};
    for (final raw in recordRows as List<dynamic>) {
      final rec = AttendanceRecord.fromJson(raw as Map<String, dynamic>);
      recordsByStudent[rec.studentId] = rec;
    }

    return enrollments
        .where((e) => e.student != null)
        .map(
          (e) => SessionStudentEntry(
            student: e.student!,
            record: recordsByStudent[e.studentId],
          ),
        )
        .toList();
  }

  /// Manually updates or inserts a student's attendance status for [sessionId].
  Future<void> upsertStudentAttendance({
    required String sessionId,
    required String studentId,
    required AttendanceStatus status,
  }) async {
    await _client.rpc(
      'teacher_upsert_attendance',
      params: {
        'p_session_id': sessionId,
        'p_student_id': studentId,
        'p_status': status.value,
      },
    );
  }

  /// Builds a complete attendance report (by date & by student) for [classroom].
  Future<ClassAttendanceReport> fetchClassReport(Classroom classroom) async {
    final enrollments = await fetchEnrolledStudents(classroom.id);

    final offset = await _syncServerClockOffset();
    final sessionRows = await _client
        .from('attendance_sessions')
        .select('*, classes(name, subject)')
        .eq('class_id', classroom.id)
        .order('starts_at', ascending: false);

    final sessions = (sessionRows as List<dynamic>)
        .map(
          (e) => AttendanceSession.fromJson(
            e as Map<String, dynamic>,
            clockOffset: offset,
          ),
        )
        .toList();

    final recordRows = await _client
        .from('attendance_records')
        .select()
        .eq('class_id', classroom.id);

    final records = (recordRows as List<dynamic>)
        .map((e) => AttendanceRecord.fromJson(e as Map<String, dynamic>))
        .toList();

    // Index records by (sessionId -> studentId -> record).
    final recordMap = <String, Map<String, AttendanceRecord>>{};
    for (final r in records) {
      recordMap.putIfAbsent(r.sessionId, () => {})[r.studentId] = r;
    }

    final students = enrollments
        .map((e) => e.student)
        .whereType<UserProfile>()
        .toList();

    final sessionSummaries = sessions.map((session) {
      final map = recordMap[session.id] ?? {};
      int present = 0;
      int late = 0;
      int absent = 0;

      for (final student in students) {
        final rec = map[student.id];
        if (rec != null) {
          switch (rec.status) {
            case AttendanceStatus.present:
              present++;
            case AttendanceStatus.late:
              late++;
            case AttendanceStatus.absent:
              absent++;
          }
        } else if (!session.isCurrentlyActive) {
          absent++;
        }
      }

      return SessionReportSummary(
        session: session,
        presentCount: present,
        lateCount: late,
        absentCount: absent,
        totalEnrolled: students.length,
      );
    }).toList();

    final studentSummaries = students.map((student) {
      int present = 0;
      int late = 0;
      int absent = 0;
      int total = 0;

      for (final session in sessions) {
        final rec = recordMap[session.id]?[student.id];
        if (rec != null) {
          total++;
          switch (rec.status) {
            case AttendanceStatus.present:
              present++;
            case AttendanceStatus.late:
              late++;
            case AttendanceStatus.absent:
              absent++;
          }
        } else if (!session.isCurrentlyActive) {
          total++;
          absent++;
        }
      }

      return StudentAttendanceSummary(
        student: student,
        totalSessions: total,
        presentCount: present,
        lateCount: late,
        absentCount: absent,
      );
    }).toList()
      ..sort((a, b) => a.percentage.compareTo(b.percentage));

    return ClassAttendanceReport(
      classroom: classroom,
      studentSummaries: studentSummaries,
      sessionSummaries: sessionSummaries,
    );
  }

  // ===========================================================================
  // STUDENT OPERATIONS
  // ===========================================================================

  /// Fetches enrolled classes for [studentId] with accurate DB-computed attendance & marks.
  Future<List<Classroom>> fetchStudentClasses(String studentId) async {
    final response = await _client.rpc('get_my_classes_attendance');
    final rows = response as List<dynamic>? ?? const [];
    return rows
        .whereType<Map<String, dynamic>>()
        .map(Classroom.fromJson)
        .toList();
  }

  /// Fetches student's own detailed attendance, marks, and session history for [classId].
  Future<StudentClassDetailData> fetchMyClassAttendance(String classId) async {
    final response = await _client.rpc(
      'get_my_class_attendance',
      params: {'p_class_id': classId},
    );
    return StudentClassDetailData.fromJson(response as Map<String, dynamic>);
  }

  /// Looks up a class by its 6-character join code and enrolls the student.
  Future<Classroom> joinClassByCode({
    required String studentId,
    required String classCode,
  }) async {
    final normalized = classCode.trim().toUpperCase();
    final lookupRaw = await _client.rpc(
      'lookup_class_by_code',
      params: {'p_class_code': normalized},
    );

    final data = lookupRaw as Map<String, dynamic>;
    if (data['already_enrolled'] == true) {
      throw Exception('You are already enrolled in "${data['name']}".');
    }

    final classId = data['id'] as String;
    await _client.from('enrollments').insert({
      'class_id': classId,
      'student_id': studentId,
    });

    return Classroom(
      id: classId,
      teacherId: '',
      name: (data['name'] as String?) ?? '',
      subject: (data['subject'] as String?) ?? '',
      classCode: (data['class_code'] as String?) ?? normalized,
      createdAt: DateTime.now(),
      teacherName: data['teacher_name'] as String?,
      attendancePercentage: 100.0,
    );
  }

  /// Fetches active, unexpired sessions for classes the student is enrolled in.
  /// RLS enforces `is_active = true AND expires_at > now()` using the server clock.
  Future<List<AttendanceSession>> fetchActiveSessionsForStudent(
    String studentId,
  ) async {
    final offset = await _syncServerClockOffset();
    final rows = await _client
        .from('attendance_sessions')
        .select('*, classes(name, subject)')
        .eq('is_active', true)
        .order('starts_at', ascending: false);

    final sessions = (rows as List<dynamic>)
        .map(
          (e) => AttendanceSession.fromJson(
            e as Map<String, dynamic>,
            clockOffset: offset,
          ),
        )
        .where((s) => s.isCurrentlyActive)
        .toList();

    if (sessions.isEmpty) return [];

    final sessionIds = sessions.map((s) => s.id).toList();
    final recordRows = await _client
        .from('attendance_records')
        .select('session_id, status')
        .eq('student_id', studentId)
        .inFilter('session_id', sessionIds);

    final markedMap = <String, String>{};
    for (final raw in recordRows as List<dynamic>) {
      final map = raw as Map<String, dynamic>;
      markedMap[map['session_id'] as String] = map['status'] as String;
    }

    return sessions.map((s) {
      final status = markedMap[s.id];
      return s.copyWith(
        alreadyMarked: status != null,
        markedStatus: status,
      );
    }).toList();
  }

  /// Marks attendance for the current student using the rotating `mark_attendance` RPC.
  Future<MarkAttendanceResult> markAttendance({
    required String sessionId,
    required String token,
    String? bleProof,
  }) async {
    final response = await _client.rpc(
      'mark_attendance',
      params: {
        'p_session_id': sessionId,
        'p_token': token.trim(),
        'p_ble_proof': bleProof,
      },
    );
    return MarkAttendanceResult.fromJson(response as Map<String, dynamic>);
  }

  /// Fetches all attendance records for [studentId] with class info.
  Future<List<AttendanceRecord>> fetchStudentHistory(String studentId) async {
    final rows = await _client
        .from('attendance_records')
        .select('*, classes(name, subject)')
        .eq('student_id', studentId)
        .order('marked_at', ascending: false);

    return (rows as List<dynamic>)
        .map((e) => AttendanceRecord.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Fetches timezone-aware teacher dashboard metrics, today's schedule, class cards, and trend.
  Future<TeacherDashboardOverview> fetchTeacherDashboardOverview({
    String? dateIso,
  }) async {
    final response = await _client.rpc(
      'get_teacher_dashboard',
      params: dateIso != null ? {'p_date': dateIso} : null,
    );
    return TeacherDashboardOverview.fromJson(
      response as Map<String, dynamic>,
    );
  }

  /// Fetches the live attendance sheet (students, counts, marks, and per-session statuses) for [classId].
  Future<ClassAttendanceSheet> fetchClassAttendanceSheet(String classId) async {
    final response = await _client.rpc(
      'get_class_attendance_sheet',
      params: {'p_class_id': classId},
    );
    return ClassAttendanceSheet.fromJson(response as Map<String, dynamic>);
  }

  /// Fetches attendance sheets across all [classes] for summary export.
  Future<List<ClassAttendanceSheet>> fetchAllClassSheets(
    List<Classroom> classes,
  ) async {
    return Future.wait(
      classes.map((c) => fetchClassAttendanceSheet(c.id)),
    );
  }

  SupabaseClient get supabaseClient => _client;
}

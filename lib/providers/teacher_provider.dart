import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/utils/app_utils.dart';
import '../models/attendance_analytics_models.dart';
import '../models/attendance_record.dart';
import '../models/attendance_session.dart';
import '../models/classroom.dart';
import '../models/enrollment.dart';
import '../models/report_models.dart';
import '../services/attendance_service.dart';

/// State provider for all Teacher workflows (dashboard, classes, live sessions, reports).
class TeacherProvider extends ChangeNotifier {
  TeacherProvider({AttendanceService? service})
      : _service = service ?? AttendanceService();

  final AttendanceService _service;

  bool _isLoadingDashboard = false;
  bool _isLoadingClasses = false;
  bool _isLoadingReport = false;
  bool _isLoadingSheet = false;
  bool _isSubmitting = false;
  String? _errorMessage;

  TeacherDashboardStats? _dashboardStats;
  TeacherDashboardOverview? _dashboardOverview;
  ClassAttendanceSheet? _classSheet;
  List<Classroom> _classes = [];
  Classroom? _selectedReportClass;
  ClassAttendanceReport? _classReport;
  DateTime? _lastDashboardUpdated;

  RealtimeChannel? _dashboardRealtimeChannel;
  Timer? _realtimeDebounce;
  String? _realtimeTeacherId;

  bool get isLoadingDashboard => _isLoadingDashboard;
  bool get isLoadingClasses => _isLoadingClasses;
  bool get isLoadingReport => _isLoadingReport;
  bool get isLoadingSheet => _isLoadingSheet;
  bool get isSubmitting => _isSubmitting;
  String? get errorMessage => _errorMessage;

  TeacherDashboardStats? get dashboardStats => _dashboardStats;
  TeacherDashboardOverview? get dashboardOverview => _dashboardOverview;
  ClassAttendanceSheet? get classSheet => _classSheet;
  List<Classroom> get classes => _classes;
  Classroom? get selectedReportClass => _selectedReportClass;
  ClassAttendanceReport? get classReport => _classReport;
  DateTime? get lastDashboardUpdated => _lastDashboardUpdated;

  void reset() {
    unsubscribeDashboardRealtime();
    _dashboardStats = null;
    _dashboardOverview = null;
    _classSheet = null;
    _classes = [];
    _selectedReportClass = null;
    _classReport = null;
    _lastDashboardUpdated = null;
    _errorMessage = null;
    notifyListeners();
  }

  Future<void> loadDashboard(String teacherId, {bool silent = false}) async {
    if (!silent) {
      _isLoadingDashboard = true;
      _errorMessage = null;
      notifyListeners();
    }

    try {
      final overview = await _service.fetchTeacherDashboardOverview();
      _dashboardOverview = overview;
      _lastDashboardUpdated = overview.fetchedAt;
      _dashboardStats = TeacherDashboardStats(
        totalClasses: overview.totalClasses,
        totalStudents: overview.totalStudents,
        todaySessions: overview.todaySessionsCount,
        activeSessions: overview.activeSessions,
        recentSessions: overview.recentSessions.map((r) => r.session).toList(),
      );
      if (overview.classCards.isNotEmpty) {
        _classes = overview.classCards.map((c) => c.classroom).toList();
      }
    } catch (e) {
      if (!silent) {
        _errorMessage = AppUtils.extractErrorMessage(e);
      }
    } finally {
      if (!silent) {
        _isLoadingDashboard = false;
      }
      notifyListeners();
    }
  }

  void subscribeDashboardRealtime(String teacherId) {
    if (_realtimeTeacherId == teacherId && _dashboardRealtimeChannel != null) {
      return;
    }
    unsubscribeDashboardRealtime();
    _realtimeTeacherId = teacherId;

    void scheduleRefresh() {
      _realtimeDebounce?.cancel();
      _realtimeDebounce = Timer(const Duration(milliseconds: 500), () {
        if (_realtimeTeacherId != null) {
          loadDashboard(_realtimeTeacherId!, silent: true);
        }
      });
    }

    final client = _service.supabaseClient;
    _dashboardRealtimeChannel = client
        .channel('teacher_dashboard_$teacherId')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'attendance_records',
          callback: (_) => scheduleRefresh(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'attendance_sessions',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'teacher_id',
            value: teacherId,
          ),
          callback: (_) => scheduleRefresh(),
        )
        .subscribe();
  }

  void unsubscribeDashboardRealtime() {
    _realtimeDebounce?.cancel();
    _realtimeDebounce = null;
    _realtimeTeacherId = null;
    final channel = _dashboardRealtimeChannel;
    _dashboardRealtimeChannel = null;
    if (channel != null) {
      _service.supabaseClient.removeChannel(channel);
    }
  }

  Future<void> loadClasses(String teacherId) async {
    _isLoadingClasses = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _classes = await _service.fetchTeacherClasses(teacherId);
      if (_selectedReportClass != null) {
        final match = _classes.where((c) => c.id == _selectedReportClass!.id);
        _selectedReportClass = match.isNotEmpty
            ? match.first
            : (_classes.isNotEmpty ? _classes.first : null);
      } else if (_classes.isNotEmpty) {
        _selectedReportClass = _classes.first;
      }
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
    } finally {
      _isLoadingClasses = false;
      notifyListeners();
    }
  }

  Future<Classroom?> createClass({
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
    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final created = await _service.createClass(
        teacherId: teacherId,
        name: name,
        subject: subject,
        daysOfWeek: daysOfWeek,
        startTime: startTime,
        endTime: endTime,
        timezone: timezone,
        attendanceMaxMarks: attendanceMaxMarks,
        lateCountsAs: lateCountsAs,
      );
      _classes = [created, ..._classes];
      _selectedReportClass ??= created;
      await loadDashboard(teacherId, silent: true);
      return created;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return null;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<Classroom?> updateClassSettings({
    required String teacherId,
    required String classId,
    required List<int> daysOfWeek,
    required String? startTime,
    required String? endTime,
    String timezone = 'Asia/Kolkata',
    double? attendanceMaxMarks,
    double lateCountsAs = 1.0,
  }) async {
    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final updated = await _service.updateClassSettings(
        classId: classId,
        daysOfWeek: daysOfWeek,
        startTime: startTime,
        endTime: endTime,
        timezone: timezone,
        attendanceMaxMarks: attendanceMaxMarks,
        lateCountsAs: lateCountsAs,
      );
      _classes = _classes
          .map((c) => c.id == classId ? updated : c)
          .toList();
      if (_selectedReportClass?.id == classId) {
        _selectedReportClass = updated;
      }
      await Future.wait([
        loadDashboard(teacherId, silent: true),
        if (_classSheet?.classroom.id == classId)
          loadClassSheet(classId, silent: true),
      ]);
      return updated;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return null;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<bool> deleteClass({
    required String teacherId,
    required String classId,
  }) async {
    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      await _service.deleteClass(classId);
      _classes = _classes.where((c) => c.id != classId).toList();
      if (_selectedReportClass?.id == classId) {
        _selectedReportClass = _classes.isNotEmpty ? _classes.first : null;
        _classReport = null;
      }
      _dashboardStats = await _service.fetchTeacherDashboardStats(teacherId);
      return true;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return false;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<List<Enrollment>> fetchClassStudents(String classId) {
    return _service.fetchEnrolledStudents(classId);
  }

  Future<AttendanceSession?> startSession({
    required String classId,
    required String teacherId,
    required int durationMinutes,
    bool requireBle = true,
  }) async {
    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final session = await _service.startAttendanceSession(
        classId: classId,
        teacherId: teacherId,
        durationMinutes: durationMinutes,
        requireBle: requireBle,
      );
      return session;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return null;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<QrTokenData> fetchCurrentQrToken(String sessionId) {
    return _service.fetchCurrentQrToken(sessionId);
  }

  Future<bool> endSession(String sessionId) async {
    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      await _service.endAttendanceSession(sessionId);
      return true;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return false;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Stream<List<AttendanceRecord>> streamSessionRecords(String sessionId) {
    return _service.streamSessionRecords(sessionId);
  }

  Future<AttendanceSession> fetchSessionById(String sessionId) {
    return _service.fetchSessionById(sessionId);
  }

  Future<List<SessionStudentEntry>> fetchSessionEntries(
    AttendanceSession session,
  ) {
    return _service.fetchSessionStudentEntries(session);
  }

  Future<bool> updateStudentStatus({
    required String sessionId,
    required String studentId,
    required AttendanceStatus status,
  }) async {
    try {
      await _service.upsertStudentAttendance(
        sessionId: sessionId,
        studentId: studentId,
        status: status,
      );
      return true;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      notifyListeners();
      return false;
    }
  }

  Future<void> selectReportClass(Classroom classroom) async {
    _selectedReportClass = classroom;
    await loadClassReport(classroom);
  }

  Future<void> loadClassReport(Classroom classroom) async {
    _isLoadingReport = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _classReport = await _service.fetchClassReport(classroom);
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
    } finally {
      _isLoadingReport = false;
      notifyListeners();
    }
  }

  Future<ClassAttendanceSheet?> loadClassSheet(
    String classId, {
    bool silent = false,
  }) async {
    if (!silent) {
      _isLoadingSheet = true;
      _errorMessage = null;
      notifyListeners();
    }

    try {
      final sheet = await _service.fetchClassAttendanceSheet(classId);
      _classSheet = sheet;
      return sheet;
    } catch (e) {
      if (!silent) {
        _errorMessage = AppUtils.extractErrorMessage(e);
      }
      return null;
    } finally {
      if (!silent) {
        _isLoadingSheet = false;
      }
      notifyListeners();
    }
  }

  Future<List<ClassAttendanceSheet>> fetchAllClassSheets(
    String teacherId,
  ) async {
    if (_classes.isEmpty) {
      await loadClasses(teacherId);
    }
    return _service.fetchAllClassSheets(_classes);
  }
}

import 'package:flutter/foundation.dart';

import '../core/utils/app_utils.dart';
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
  bool _isSubmitting = false;
  String? _errorMessage;

  TeacherDashboardStats? _dashboardStats;
  List<Classroom> _classes = [];
  Classroom? _selectedReportClass;
  ClassAttendanceReport? _classReport;

  bool get isLoadingDashboard => _isLoadingDashboard;
  bool get isLoadingClasses => _isLoadingClasses;
  bool get isLoadingReport => _isLoadingReport;
  bool get isSubmitting => _isSubmitting;
  String? get errorMessage => _errorMessage;

  TeacherDashboardStats? get dashboardStats => _dashboardStats;
  List<Classroom> get classes => _classes;
  Classroom? get selectedReportClass => _selectedReportClass;
  ClassAttendanceReport? get classReport => _classReport;

  void reset() {
    _dashboardStats = null;
    _classes = [];
    _selectedReportClass = null;
    _classReport = null;
    _errorMessage = null;
    notifyListeners();
  }

  Future<void> loadDashboard(String teacherId) async {
    _isLoadingDashboard = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _dashboardStats = await _service.fetchTeacherDashboardStats(teacherId);
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
    } finally {
      _isLoadingDashboard = false;
      notifyListeners();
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
  }) async {
    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final created = await _service.createClass(
        teacherId: teacherId,
        name: name,
        subject: subject,
      );
      _classes = [created, ..._classes];
      _selectedReportClass ??= created;
      // Refresh dashboard stats silently.
      _dashboardStats = await _service.fetchTeacherDashboardStats(teacherId);
      return created;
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
}

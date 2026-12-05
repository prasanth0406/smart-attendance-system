import 'package:flutter/foundation.dart';

import '../core/utils/app_utils.dart';
import '../models/attendance_record.dart';
import '../models/attendance_session.dart';
import '../models/classroom.dart';
import '../services/attendance_service.dart';

/// State provider for all Student workflows (home, joined classes, mark attendance, history).
class StudentProvider extends ChangeNotifier {
  StudentProvider({AttendanceService? service})
      : _service = service ?? AttendanceService();

  final AttendanceService _service;

  bool _isLoading = false;
  bool _isSubmitting = false;
  String? _errorMessage;
  bool _lastErrorRequiresFace = false;

  List<Classroom> _classes = [];
  List<AttendanceSession> _activeSessions = [];
  List<AttendanceRecord> _history = [];

  bool get isLoading => _isLoading;
  bool get isSubmitting => _isSubmitting;
  String? get errorMessage => _errorMessage;
  bool get lastErrorRequiresFace => _lastErrorRequiresFace;

  List<Classroom> get classes => _classes;
  List<AttendanceSession> get activeSessions => _activeSessions;
  List<AttendanceRecord> get history => _history;

  double get overallAttendancePercentage {
    if (_history.isEmpty) return 100.0;
    final attended = _history
        .where(
          (r) =>
              r.status == AttendanceStatus.present ||
              r.status == AttendanceStatus.late,
        )
        .length;
    return (attended / _history.length) * 100.0;
  }

  int get totalPresent =>
      _history.where((r) => r.status == AttendanceStatus.present).length;
  int get totalLate =>
      _history.where((r) => r.status == AttendanceStatus.late).length;
  int get totalAbsent =>
      _history.where((r) => r.status == AttendanceStatus.absent).length;

  void reset() {
    _classes = [];
    _activeSessions = [];
    _history = [];
    _errorMessage = null;
    _lastErrorRequiresFace = false;
    notifyListeners();
  }

  /// Loads classes, active sessions, and attendance history in parallel.
  Future<void> loadAll(String studentId) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final results = await Future.wait([
        _service.fetchStudentClasses(studentId),
        _service.fetchActiveSessionsForStudent(studentId),
        _service.fetchStudentHistory(studentId),
      ]);

      _classes = results[0] as List<Classroom>;
      _activeSessions = results[1] as List<AttendanceSession>;
      _history = results[2] as List<AttendanceRecord>;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<Classroom?> joinClass({
    required String studentId,
    required String classCode,
  }) async {
    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final joined = await _service.joinClassByCode(
        studentId: studentId,
        classCode: classCode,
      );
      await loadAll(studentId);
      return joined;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return null;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<MarkAttendanceResult?> markAttendance({
    required String studentId,
    required String sessionId,
    required String token,
    String? bleProof,
  }) async {
    _isSubmitting = true;
    _errorMessage = null;
    _lastErrorRequiresFace = false;
    notifyListeners();

    try {
      final result = await _service.markAttendance(
        sessionId: sessionId,
        token: token,
        bleProof: bleProof,
      );
      // Refresh active sessions and history after marking.
      await loadAll(studentId);
      return result;
    } catch (e) {
      _lastErrorRequiresFace = AppUtils.isFaceRequiredError(e);
      _errorMessage = AppUtils.extractErrorMessage(e);
      return null;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }
}

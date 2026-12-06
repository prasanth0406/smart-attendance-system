import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/utils/app_utils.dart';
import '../models/user_profile.dart';
import '../services/auth_service.dart';
import '../services/face_auth_service.dart';
import '../services/session_timeout_service.dart';

enum AuthStatus {
  initial,
  authenticated,
  unauthenticated,
}

/// Manages authentication state, role verification, student-only face
/// enrollment helpers, profile data, and theme mode.
class AuthProvider extends ChangeNotifier {
  AuthProvider({
    AuthService? authService,
    FaceAuthService? faceAuthService,
    this.sessionTimeout,
  })  : _authService = authService ?? AuthService(),
        _faceAuthService = faceAuthService ?? FaceAuthService();

  final AuthService _authService;
  final FaceAuthService _faceAuthService;
  final SessionTimeoutService? sessionTimeout;
  StreamSubscription<AuthState>? _authSub;

  AuthStatus _status = AuthStatus.initial;
  UserProfile? _profile;
  bool _isLoading = false;
  String? _errorMessage;
  bool _suppressAuthEvents = false;
  ThemeMode _themeMode = ThemeMode.system;

  bool _hasFaceEnrolled = false;
  bool _needsFaceRegistration = false;
  bool _faceRegistrationFromSignUp = false;
  bool _pendingSessionExpiredNotice = false;
  OtpChallengeResult? _pendingOtpChallenge;
  String? _pendingOtpCode;

  AuthStatus get status => _status;
  UserProfile? get profile => _profile;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  String? get pendingOtpErrorCode => _pendingOtpCode;
  OtpChallengeResult? get pendingOtpChallenge => _pendingOtpChallenge;
  ThemeMode get themeMode => _themeMode;
  bool get isAuthenticated =>
      _status == AuthStatus.authenticated && _profile != null;

  bool get hasFaceEnrolled =>
      _profile?.role == UserRole.student && _hasFaceEnrolled;
  bool get needsFaceRegistration =>
      _profile?.role == UserRole.student && _needsFaceRegistration;
  bool get faceRegistrationFromSignUp => _faceRegistrationFromSignUp;

  /// Returns whether a cold-start session expired and clears the flag.
  bool consumeSessionExpiredNotice() {
    final pending = _pendingSessionExpiredNotice;
    _pendingSessionExpiredNotice = false;
    return pending;
  }

  void toggleThemeMode() {
    if (_themeMode == ThemeMode.dark) {
      _themeMode = ThemeMode.light;
    } else {
      _themeMode = ThemeMode.dark;
    }
    notifyListeners();
  }

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    notifyListeners();
  }

  void clearError() {
    if (_errorMessage != null || _pendingOtpCode != null) {
      _errorMessage = null;
      _pendingOtpCode = null;
      notifyListeners();
    }
  }

  /// Clears any pending teacher email-OTP challenge and returns to login.
  void cancelOtpChallenge() {
    _pendingOtpChallenge = null;
    _errorMessage = null;
    _pendingOtpCode = null;
    notifyListeners();
  }

  Future<void> _refreshFaceEnrollmentStatus(UserProfile user) async {
    if (user.role != UserRole.student) {
      _hasFaceEnrolled = false;
      return;
    }
    try {
      _hasFaceEnrolled = await _faceAuthService.hasFaceEnrolled();
    } catch (_) {
      _hasFaceEnrolled = false;
    }
  }

  /// Checks whether the signed-in student has enrolled face data on the server.
  Future<bool> checkStudentFaceEnrolled() async {
    final current = _profile;
    if (current == null || current.role != UserRole.student) {
      _hasFaceEnrolled = false;
      return false;
    }
    _hasFaceEnrolled = await _faceAuthService.hasFaceEnrolled();
    notifyListeners();
    return _hasFaceEnrolled;
  }

  /// Initializes session restoration and auth state subscription.
  Future<void> init() async {
    await _restoreSession();

    _authSub?.cancel();
    _authSub = _authService.onAuthStateChange.listen((data) async {
      if (_suppressAuthEvents) return;

      final event = data.event;
      if (event == AuthChangeEvent.signedOut) {
        _profile = null;
        _status = AuthStatus.unauthenticated;
        _hasFaceEnrolled = false;
        _needsFaceRegistration = false;
        _faceRegistrationFromSignUp = false;
        unawaited(sessionTimeout?.cancel());
        notifyListeners();
      } else if (event == AuthChangeEvent.signedIn ||
          event == AuthChangeEvent.tokenRefreshed) {
        final user = data.session?.user;
        if (user != null && _profile?.id != user.id) {
          await _loadProfileForUser(user.id);
        }
      }
    });
  }

  Future<void> _restoreSession() async {
    final session = _authService.currentSession;
    final user = _authService.currentUser;
    if (session == null || user == null) {
      await sessionTimeout?.cancel();
      _profile = null;
      _status = AuthStatus.unauthenticated;
      _hasFaceEnrolled = false;
      _needsFaceRegistration = false;
      _faceRegistrationFromSignUp = false;
      notifyListeners();
      return;
    }

    if (sessionTimeout != null) {
      final restoreStatus = await sessionTimeout!.restoreSession();
      if (restoreStatus != SessionRestoreStatus.resumed) {
        _suppressAuthEvents = true;
        try {
          await _authService.signOut();
        } catch (_) {
          // Ignore sign-out errors while clearing an expired local session.
        } finally {
          _suppressAuthEvents = false;
        }
        _profile = null;
        _status = AuthStatus.unauthenticated;
        _hasFaceEnrolled = false;
        _needsFaceRegistration = false;
        _faceRegistrationFromSignUp = false;
        _pendingSessionExpiredNotice =
            restoreStatus == SessionRestoreStatus.expired;
        notifyListeners();
        return;
      }
    }

    await _loadProfileForUser(user.id);
  }

  Future<void> _loadProfileForUser(String userId) async {
    try {
      final loaded = await _authService.fetchProfile(userId);
      if (loaded != null) {
        _profile = loaded;
        _status = AuthStatus.authenticated;
        await _refreshFaceEnrollmentStatus(loaded);
        _needsFaceRegistration =
            loaded.role == UserRole.student && !_hasFaceEnrolled;
        _faceRegistrationFromSignUp = false;
      } else {
        await _authService.signOut();
        _profile = null;
        _status = AuthStatus.unauthenticated;
        _hasFaceEnrolled = false;
        _needsFaceRegistration = false;
        _faceRegistrationFromSignUp = false;
      }
    } catch (_) {
      _profile = null;
      _status = AuthStatus.unauthenticated;
      _hasFaceEnrolled = false;
      _needsFaceRegistration = false;
      _faceRegistrationFromSignUp = false;
    }
    notifyListeners();
  }

  /// Starts sign-in via `login-start`.
  /// - Teachers enter [pendingOtpChallenge] and navigate to `/otp-verify`.
  /// - Students verify immediately and enter `/student`.
  Future<bool> signIn({
    required String email,
    required String password,
    required UserRole expectedRole,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    _pendingOtpCode = null;
    _pendingOtpChallenge = null;
    _suppressAuthEvents = true;
    notifyListeners();

    try {
      final result = await _authService.signInWithRole(
        email: email,
        password: password,
        expectedRole: expectedRole,
      );
      if (result.requiresOtp && result.otpChallenge != null) {
        _pendingOtpChallenge = result.otpChallenge;
        _status = AuthStatus.unauthenticated;
        return true;
      }

      _profile = result.profile;
      _status = AuthStatus.authenticated;
      if (result.profile != null) {
        await _refreshFaceEnrollmentStatus(result.profile!);
        _needsFaceRegistration =
            result.profile!.role == UserRole.student && !_hasFaceEnrolled;
        _faceRegistrationFromSignUp = false;
        await sessionTimeout?.startSession();
      }
      return true;
    } on RoleMismatchException catch (e) {
      _profile = null;
      _status = AuthStatus.unauthenticated;
      _errorMessage = e.message;
      return false;
    } on OtpAuthException catch (e) {
      _profile = null;
      _status = AuthStatus.unauthenticated;
      _pendingOtpCode = e.code;
      _errorMessage = e.message;
      return false;
    } catch (e) {
      _profile = null;
      _status = AuthStatus.unauthenticated;
      _errorMessage = AppUtils.extractErrorMessage(e);
      return false;
    } finally {
      _suppressAuthEvents = false;
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Verifies the teacher's 6-digit OTP via `login-verify` -> `verifyOTP`.
  Future<bool> verifyTeacherOtp(String otp) async {
    final challenge = _pendingOtpChallenge;
    if (challenge == null) return false;

    _isLoading = true;
    _errorMessage = null;
    _pendingOtpCode = null;
    _suppressAuthEvents = true;
    notifyListeners();

    try {
      final profile = await _authService.verifyTeacherOtp(
        challenge: challenge,
        otp: otp,
      );
      _pendingOtpChallenge = null;
      _profile = profile;
      _status = AuthStatus.authenticated;
      await _refreshFaceEnrollmentStatus(profile);
      await sessionTimeout?.startSession();
      return true;
    } on RoleMismatchException catch (e) {
      _pendingOtpChallenge = null;
      _profile = null;
      _status = AuthStatus.unauthenticated;
      _errorMessage = e.message;
      return false;
    } on OtpAuthException catch (e) {
      _pendingOtpCode = e.code;
      _errorMessage = e.message;
      return false;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return false;
    } finally {
      _suppressAuthEvents = false;
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Resends a fresh teacher OTP email and updates countdown parameters.
  Future<OtpChallengeResult?> resendTeacherOtp() async {
    final challenge = _pendingOtpChallenge;
    if (challenge == null) return null;

    _isLoading = true;
    _errorMessage = null;
    _pendingOtpCode = null;
    notifyListeners();

    try {
      final updated = await _authService.resendTeacherOtp(challenge);
      _pendingOtpChallenge = updated;
      return updated;
    } on OtpAuthException catch (e) {
      _pendingOtpCode = e.code;
      _errorMessage = e.message;
      return null;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return null;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Marks the active student as requiring face registration and routes
  /// them to the registration screen before Student Home / Mark Attendance.
  void requireFaceRegistration({String? message}) {
    if (_profile?.role != UserRole.student) return;
    _hasFaceEnrolled = false;
    _needsFaceRegistration = true;
    _faceRegistrationFromSignUp = false;
    if (message != null) {
      _errorMessage = message;
    }
    notifyListeners();
  }

  /// Enrolls 3 pose face samples for the currently signed-in student.
  Future<bool> enrollStudentFaceSamples(List<FaceSamplePayload> samples) async {
    final current = _profile;
    if (current == null || current.role != UserRole.student) {
      _errorMessage = 'Face enrollment is only available for students.';
      notifyListeners();
      return false;
    }

    _errorMessage = null;
    try {
      await _faceAuthService.enrollStudentFace(samples: samples);
      _hasFaceEnrolled = true;
      _needsFaceRegistration = false;
      _faceRegistrationFromSignUp = false;
      notifyListeners();
      return true;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      notifyListeners();
      return false;
    }
  }

  /// Verifies the signed-in student's face against `face-verify`.
  Future<bool> verifyStudentFace(List<double> embedding) async {
    final current = _profile;
    if (current == null || current.role != UserRole.student) {
      _errorMessage = 'Face verification is only available for students.';
      notifyListeners();
      return false;
    }

    _errorMessage = null;
    try {
      await _faceAuthService.verifyStudentFace(embedding: embedding);
      return true;
    } on FaceAuthException catch (e) {
      if (e.isNotRegistered) {
        _hasFaceEnrolled = false;
        _needsFaceRegistration = true;
        _faceRegistrationFromSignUp = false;
      }
      _errorMessage = e.message;
      notifyListeners();
      return false;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      notifyListeners();
      return false;
    }
  }

  /// Creates a new Teacher or Student account.
  Future<SignUpResult?> signUp({
    required String fullName,
    required String email,
    required String password,
    required UserRole role,
    String? rollNumber,
    String? employeeId,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    _suppressAuthEvents = true;
    notifyListeners();

    try {
      final result = await _authService.signUp(
        fullName: fullName,
        email: email,
        password: password,
        role: role,
        rollNumber: rollNumber,
        employeeId: employeeId,
      );

      if (!result.requiresEmailConfirmation && result.profile != null) {
        _profile = result.profile;
        _status = AuthStatus.authenticated;
        await _refreshFaceEnrollmentStatus(result.profile!);
        _needsFaceRegistration =
            result.profile!.role == UserRole.student && !_hasFaceEnrolled;
        _faceRegistrationFromSignUp =
            result.profile!.role == UserRole.student && _needsFaceRegistration;
        await sessionTimeout?.startSession();
      } else {
        _profile = null;
        _status = AuthStatus.unauthenticated;
        _needsFaceRegistration = false;
        _faceRegistrationFromSignUp = false;
      }
      return result;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return null;
    } finally {
      _suppressAuthEvents = false;
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Sends a password reset email.
  Future<bool> sendPasswordReset(String email) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _authService.sendPasswordResetEmail(email);
      return true;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Updates the current user's profile fields.
  Future<bool> updateProfile({
    required String fullName,
    String? rollNumber,
    String? employeeId,
  }) async {
    final current = _profile;
    if (current == null) return false;

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      _profile = await _authService.updateProfile(
        userId: current.id,
        fullName: fullName,
        rollNumber: rollNumber,
        employeeId: employeeId,
      );
      return true;
    } catch (e) {
      _errorMessage = AppUtils.extractErrorMessage(e);
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Signs out the active user.
  Future<void> signOut() async {
    _isLoading = true;
    notifyListeners();
    try {
      await sessionTimeout?.cancel();
      await _authService.signOut();
    } catch (_) {
      // Clear local session state even if network sign-out fails.
    } finally {
      _profile = null;
      _status = AuthStatus.unauthenticated;
      _hasFaceEnrolled = false;
      _needsFaceRegistration = false;
      _faceRegistrationFromSignUp = false;
      _pendingOtpChallenge = null;
      _pendingOtpCode = null;
      _errorMessage = null;
      _isLoading = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }
}

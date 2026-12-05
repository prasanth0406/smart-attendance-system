import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/utils/app_utils.dart';
import '../models/user_profile.dart';
import '../services/auth_service.dart';

enum AuthStatus {
  initial,
  authenticated,
  unauthenticated,
}

/// Manages authentication state, role verification, profile data, and app theme mode.
class AuthProvider extends ChangeNotifier {
  AuthProvider({AuthService? authService})
      : _authService = authService ?? AuthService();

  final AuthService _authService;
  StreamSubscription<AuthState>? _authSub;

  AuthStatus _status = AuthStatus.initial;
  UserProfile? _profile;
  bool _isLoading = false;
  String? _errorMessage;
  bool _suppressAuthEvents = false;
  ThemeMode _themeMode = ThemeMode.system;

  AuthStatus get status => _status;
  UserProfile? get profile => _profile;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;
  ThemeMode get themeMode => _themeMode;
  bool get isAuthenticated =>
      _status == AuthStatus.authenticated && _profile != null;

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
    if (_errorMessage != null) {
      _errorMessage = null;
      notifyListeners();
    }
  }

  /// Initializes session restoration and subscribes to Supabase auth events.
  Future<void> init() async {
    await _restoreSession();

    _authSub?.cancel();
    _authSub = _authService.onAuthStateChange.listen((data) async {
      if (_suppressAuthEvents) return;

      final event = data.event;
      if (event == AuthChangeEvent.signedOut) {
        _profile = null;
        _status = AuthStatus.unauthenticated;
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
      _profile = null;
      _status = AuthStatus.unauthenticated;
      notifyListeners();
      return;
    }

    await _loadProfileForUser(user.id);
  }

  Future<void> _loadProfileForUser(String userId) async {
    try {
      final loaded = await _authService.fetchProfile(userId);
      if (loaded != null) {
        _profile = loaded;
        _status = AuthStatus.authenticated;
      } else {
        await _authService.signOut();
        _profile = null;
        _status = AuthStatus.unauthenticated;
      }
    } catch (_) {
      _profile = null;
      _status = AuthStatus.unauthenticated;
    }
    notifyListeners();
  }

  /// Signs in with email + password and verifies the selected [expectedRole].
  Future<bool> signIn({
    required String email,
    required String password,
    required UserRole expectedRole,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    _suppressAuthEvents = true;
    notifyListeners();

    try {
      final profile = await _authService.signInWithRole(
        email: email,
        password: password,
        expectedRole: expectedRole,
      );
      _profile = profile;
      _status = AuthStatus.authenticated;
      return true;
    } on RoleMismatchException catch (e) {
      _profile = null;
      _status = AuthStatus.unauthenticated;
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

  /// Creates a new Teacher or Student account.
  /// Returns a [SignUpResult] so the UI can inform the user if email confirmation is required.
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
      } else {
        _profile = null;
        _status = AuthStatus.unauthenticated;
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
      await _authService.signOut();
    } finally {
      _profile = null;
      _status = AuthStatus.unauthenticated;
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

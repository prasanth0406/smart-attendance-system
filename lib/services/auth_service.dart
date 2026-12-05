import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/utils/app_utils.dart';
import '../models/user_profile.dart';

/// Result returned when creating a new user account.
class SignUpResult {
  const SignUpResult({
    this.profile,
    required this.requiresEmailConfirmation,
  });

  final UserProfile? profile;
  final bool requiresEmailConfirmation;
}

/// Pending teacher email-OTP challenge issued by `login-start`.
class OtpChallengeResult {
  const OtpChallengeResult({
    required this.requestId,
    required this.email,
    required this.expectedRole,
    required this.expiresInSeconds,
    required this.resendAfterSeconds,
  });

  final String requestId;
  final String email;
  final UserRole expectedRole;
  final int expiresInSeconds;
  final int resendAfterSeconds;

  OtpChallengeResult copyWith({
    String? requestId,
    int? expiresInSeconds,
    int? resendAfterSeconds,
  }) {
    return OtpChallengeResult(
      requestId: requestId ?? this.requestId,
      email: email,
      expectedRole: expectedRole,
      expiresInSeconds: expiresInSeconds ?? this.expiresInSeconds,
      resendAfterSeconds: resendAfterSeconds ?? this.resendAfterSeconds,
    );
  }
}

/// Result returned by `AuthService.signInWithRole`:
/// either an authenticated [profile] (students) or an [otpChallenge] (teachers).
class SignInStartResult {
  const SignInStartResult({
    this.profile,
    this.otpChallenge,
  });

  final UserProfile? profile;
  final OtpChallengeResult? otpChallenge;

  bool get requiresOtp => otpChallenge != null;
}

/// Thrown when an authenticated user's profile role mismatches the chosen portal.
class RoleMismatchException implements Exception {
  const RoleMismatchException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Thrown by OTP verification when the server rejects a code or cooldown.
class OtpAuthException implements Exception {
  const OtpAuthException({
    required this.message,
    this.code,
    this.attemptsRemaining,
    this.retryAfterSeconds,
  });

  final String message;
  final String? code;
  final int? attemptsRemaining;
  final int? retryAfterSeconds;

  @override
  String toString() => message;
}

/// Handles Supabase Authentication, teacher login OTP flow, and user profile CRUD.
class AuthService {
  AuthService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  Session? get currentSession => _client.auth.currentSession;
  User? get currentUser => _client.auth.currentUser;
  Stream<AuthState> get onAuthStateChange => _client.auth.onAuthStateChange;

  /// Fetches the profile row for [userId] from `public.profiles`.
  Future<UserProfile?> fetchProfile(String userId) async {
    final data = await _client
        .from('profiles')
        .select()
        .eq('id', userId)
        .maybeSingle();
    if (data == null) return null;
    return UserProfile.fromJson(data);
  }

  /// Calls `login-start` Edge Function with email + password.
  /// - Teachers (`requires_otp: true`) receive an emailed 6-digit OTP challenge.
  /// - Students (`requires_otp: false`) sign in immediately via `verifyOTP`.
  Future<SignInStartResult> signInWithRole({
    required String email,
    required String password,
    required UserRole expectedRole,
  }) async {
    final trimmedEmail = email.trim();
    final data = await _invokePublicFunction(
      'login-start',
      body: {
        'email': trimmedEmail,
        'password': password,
        'expected_role': expectedRole.value,
      },
      fallbackError: 'Unable to sign in. Please try again.',
    );

    final requiresOtp = data['requires_otp'] == true;
    if (requiresOtp) {
      final requestId = (data['request_id'] ?? '').toString().trim();
      if (requestId.isEmpty) {
        throw const AuthException('Missing verification request ID.');
      }
      return SignInStartResult(
        otpChallenge: OtpChallengeResult(
          requestId: requestId,
          email: trimmedEmail,
          expectedRole: expectedRole,
          expiresInSeconds: (data['expires_in'] as num?)?.toInt() ?? 300,
          resendAfterSeconds: (data['resend_after'] as num?)?.toInt() ?? 60,
        ),
      );
    }

    final tokenHash = (data['token_hash'] ?? '').toString().trim();
    if (tokenHash.isEmpty) {
      throw const AuthException('Unable to complete sign-in token exchange.');
    }

    final profile = await _exchangeTokenAndCheckRole(
      tokenHash: tokenHash,
      expectedRole: expectedRole,
    );
    return SignInStartResult(profile: profile);
  }

  /// Completes teacher OTP sign-in via `login-verify` -> `verifyOTP` -> role check.
  Future<UserProfile> verifyTeacherOtp({
    required OtpChallengeResult challenge,
    required String otp,
  }) async {
    final data = await _invokePublicFunction(
      'login-verify',
      body: {
        'request_id': challenge.requestId,
        'otp': otp.trim(),
      },
      fallbackError: 'Unable to verify login code.',
    );

    final tokenHash = (data['token_hash'] ?? '').toString().trim();
    if (tokenHash.isEmpty) {
      throw const AuthException('Verification did not return a login token.');
    }

    return _exchangeTokenAndCheckRole(
      tokenHash: tokenHash,
      expectedRole: challenge.expectedRole,
    );
  }

  /// Requests a fresh OTP email for [challenge] via `login-resend`.
  Future<OtpChallengeResult> resendTeacherOtp(
    OtpChallengeResult challenge,
  ) async {
    final data = await _invokePublicFunction(
      'login-resend',
      body: {'request_id': challenge.requestId},
      fallbackError: 'Could not resend login code.',
    );

    final newRequestId = (data['request_id'] ?? '').toString().trim();
    if (newRequestId.isEmpty) {
      throw const AuthException('Resend failed: missing request ID.');
    }

    return challenge.copyWith(
      requestId: newRequestId,
      expiresInSeconds: (data['expires_in'] as num?)?.toInt() ?? 300,
      resendAfterSeconds: (data['resend_after'] as num?)?.toInt() ?? 60,
    );
  }

  Future<UserProfile> _exchangeTokenAndCheckRole({
    required String tokenHash,
    required UserRole expectedRole,
  }) async {
    final response = await _client.auth.verifyOTP(
      tokenHash: tokenHash,
      type: OtpType.magiclink,
    );
    final user = response.user ?? _client.auth.currentUser;
    if (user == null) {
      throw const AuthException('Unable to sign in. Please try again.');
    }

    final profile = await fetchProfile(user.id);
    if (profile == null) {
      await _client.auth.signOut();
      throw const AuthException(
        'Account profile was not found. Please contact support.',
      );
    }

    if (profile.role != expectedRole) {
      await _client.auth.signOut();
      throw RoleMismatchException(
        'This account is registered as a ${profile.role.label}. '
        'Please switch to the ${profile.role.label} login tab.',
      );
    }

    return profile;
  }

  Future<Map<String, dynamic>> _invokePublicFunction(
    String name, {
    required Map<String, dynamic> body,
    required String fallbackError,
  }) async {
    try {
      final res = await _client.functions.invoke(name, body: body);
      if (res.status < 200 || res.status >= 300) {
        throw _parseFunctionError(res.data, fallbackError);
      }
      final data = res.data;
      if (data is Map<String, dynamic>) return data;
      if (data is Map) return Map<String, dynamic>.from(data);
      return const {};
    } on FunctionException catch (e) {
      throw _parseFunctionError(e.details, fallbackError);
    } catch (e) {
      if (e is OtpAuthException ||
          e is AuthException ||
          e is RoleMismatchException) {
        rethrow;
      }
      throw AuthException(AppUtils.extractErrorMessage(e));
    }
  }

  Exception _parseFunctionError(dynamic payload, String fallbackError) {
    if (payload is Map) {
      final msg = payload['message']?.toString().trim();
      final text = (msg != null && msg.isNotEmpty) ? msg : fallbackError;
      final code = payload['error']?.toString();
      if (code == 'role_mismatch') {
        return RoleMismatchException(text);
      }
      return OtpAuthException(
        message: text,
        code: code,
        attemptsRemaining: (payload['attempts_remaining'] as num?)?.toInt(),
        retryAfterSeconds: (payload['retry_after'] as num?)?.toInt(),
      );
    }
    return OtpAuthException(message: fallbackError);
  }

  /// Creates a new Teacher or Student account with profile metadata.
  Future<SignUpResult> signUp({
    required String fullName,
    required String email,
    required String password,
    required UserRole role,
    String? rollNumber,
    String? employeeId,
  }) async {
    final response = await _client.auth.signUp(
      email: email.trim(),
      password: password,
      data: {
        'full_name': fullName.trim(),
        'role': role.value,
        if (role == UserRole.student && rollNumber != null)
          'roll_number': rollNumber.trim(),
        if (role == UserRole.teacher && employeeId != null)
          'employee_id': employeeId.trim(),
      },
    );

    final user = response.user;
    if (user == null) {
      throw const AuthException('Sign up failed. Please try again.');
    }

    if (response.session == null) {
      return const SignUpResult(requiresEmailConfirmation: true);
    }

    // Wait briefly if trigger hasn't committed yet (usually immediate in same transaction).
    UserProfile? profile = await fetchProfile(user.id);
    if (profile == null) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      profile = await fetchProfile(user.id);
    }

    return SignUpResult(
      profile: profile,
      requiresEmailConfirmation: false,
    );
  }

  /// Sends a password reset link to [email].
  Future<void> sendPasswordResetEmail(String email) async {
    await _client.auth.resetPasswordForEmail(email.trim());
  }

  /// Updates editable profile fields for the current user.
  Future<UserProfile> updateProfile({
    required String userId,
    required String fullName,
    String? rollNumber,
    String? employeeId,
  }) async {
    final payload = <String, dynamic>{
      'full_name': fullName.trim(),
      if (rollNumber != null) 'roll_number': rollNumber.trim(),
      if (employeeId != null) 'employee_id': employeeId.trim(),
    };

    final updated = await _client
        .from('profiles')
        .update(payload)
        .eq('id', userId)
        .select()
        .single();

    return UserProfile.fromJson(updated);
  }

  /// Signs out the current user.
  Future<void> signOut() async {
    await _client.auth.signOut();
  }
}

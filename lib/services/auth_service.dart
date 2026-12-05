import 'package:supabase_flutter/supabase_flutter.dart';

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

/// Thrown when an authenticated user's profile role mismatches the chosen portal.
class RoleMismatchException implements Exception {
  const RoleMismatchException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Handles Supabase Authentication and user profile retrieval/updates.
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

  /// Signs in with email + password and verifies the account matches [expectedRole].
  Future<UserProfile> signInWithRole({
    required String email,
    required String password,
    required UserRole expectedRole,
  }) async {
    final response = await _client.auth.signInWithPassword(
      email: email.trim(),
      password: password,
    );

    final user = response.user;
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

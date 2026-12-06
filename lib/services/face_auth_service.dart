import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/constants/app_constants.dart';
import '../core/utils/app_utils.dart';
import '../services/face_embedding_service.dart';

/// Thrown by `face-enroll`, `face-verify`, or `face-delete` with server error code.
class FaceAuthException implements Exception {
  const FaceAuthException({
    required this.message,
    this.code,
  });

  final String message;
  final String? code;

  bool get isNotRegistered =>
      code == 'face_not_registered' || code == 'not_enrolled';

  @override
  String toString() => message;
}

/// Single pose + normalized 128-d embedding sent during student enrollment.
class FaceSamplePayload {
  const FaceSamplePayload({
    required this.pose,
    required this.embedding,
  });

  final FacePoseStep pose;
  final List<double> embedding;

  Map<String, dynamic> toJson() => {
        'pose': pose.wireName,
        'embedding': embedding,
      };
}

/// Communicates with Supabase Student Face Attendance RPCs and Edge Functions
/// (`face-enroll`, `face-verify`, `face-delete`).
class FaceAuthService {
  FaceAuthService({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  final SupabaseClient _client;

  /// Returns whether the currently authenticated student has enrolled face data.
  Future<bool> hasFaceEnrolled() async {
    final res = await _client.rpc('has_face_enrolled');
    return res == true;
  }

  /// Sends 3 pose samples (front, left, right) to `face-enroll`.
  Future<void> enrollStudentFace({
    required List<FaceSamplePayload> samples,
  }) async {
    await _invokePost(
      'face-enroll',
      body: {
        'model_version': AppConstants.faceModelVersion,
        'samples': samples.map((s) => s.toJson()).toList(growable: false),
      },
      fallbackError: 'Face setup failed. Ensure good lighting and retry.',
    );
  }

  /// Sends averaged 128-d embedding to `face-verify` for a 5-minute attendance window.
  Future<void> verifyStudentFace({
    required List<double> embedding,
  }) async {
    await _invokePost(
      'face-verify',
      body: {'embedding': embedding},
      fallbackError:
          'Face not recognized. Improve lighting, blink once, and retry.',
    );
  }

  /// Permanently deletes the signed-in student's face embeddings & active verifications.
  Future<void> deleteFaceEnrollment() async {
    await _invokePost(
      'face-delete',
      fallbackError: 'Could not delete your face data.',
    );
  }

  Future<Map<String, dynamic>> _invokePost(
    String functionName, {
    Map<String, dynamic>? body,
    required String fallbackError,
  }) async {
    try {
      final res = await _client.functions.invoke(functionName, body: body);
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
      if (e is FaceAuthException || e is AuthException) rethrow;
      throw FaceAuthException(message: AppUtils.extractErrorMessage(e));
    }
  }

  static FaceAuthException _parseFunctionError(
    dynamic payload,
    String fallbackError,
  ) {
    final code = _extractFunctionCode(payload);
    final msg = _extractFunctionMessage(payload) ?? fallbackError;
    return FaceAuthException(message: msg, code: code);
  }

  static String? _extractFunctionCode(dynamic payload) {
    if (payload is Map) {
      final code = payload['error']?.toString().trim();
      if (code != null && code.isNotEmpty) return code;
    }
    return null;
  }

  static String? _extractFunctionMessage(dynamic payload) {
    if (payload is Map) {
      final msg = payload['message'] ?? payload['error'];
      if (msg != null && msg.toString().trim().isNotEmpty) {
        return msg.toString().trim();
      }
    } else if (payload is String && payload.trim().isNotEmpty) {
      return payload.trim();
    }
    return null;
  }
}

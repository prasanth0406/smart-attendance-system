import 'package:flutter_dotenv/flutter_dotenv.dart';

/// Application-wide constants and environment configuration.
class AppConstants {
  AppConstants._();

  static const String appTitle = 'Smart Attendance System';

  static String get supabaseUrl {
    const fromDefine = String.fromEnvironment('SUPABASE_URL');
    if (fromDefine.isNotEmpty) return fromDefine;
    return dotenv.env['SUPABASE_URL'] ?? '';
  }

  static String get supabaseAnonKey {
    const fromDefine = String.fromEnvironment('SUPABASE_ANON_KEY');
    if (fromDefine.isNotEmpty) return fromDefine;
    return dotenv.env['SUPABASE_ANON_KEY'] ?? '';
  }

  /// Threshold below which student attendance is flagged as low (< 75%).
  static const double lowAttendanceThreshold = 75.0;

  /// Minutes after session start after which check-ins are marked as late.
  static const int lateThresholdMinutes = 10;

  /// Preset session duration choices in minutes.
  static const List<int> sessionDurationOptions = [5, 10, 15];

  /// Dynamic QR & manual code rotation period in seconds.
  static const int qrRotationIntervalSeconds = 10;

  /// Minimum BLE RSSI (dBm) accepted for student proximity verification.
  static const int bleMinRssiDbm = -85;

  /// Timeout for initial student BLE proximity search.
  static const Duration bleScanTimeout = Duration(seconds: 15);

  /// Timeout for fresh quick BLE re-check right after QR scan / code submit.
  static const Duration bleQuickVerifyTimeout = Duration(seconds: 5);

  /// Cosine similarity threshold for face embedding match (0.60 default).
  static const double faceMatchCosineThreshold = 0.60;

  /// Minimum mean pairwise cosine similarity across enrollment samples.
  static const double faceEnrollConsistencyThreshold = 0.65;

  /// Model asset path, geometry, and version identifier stored in `face_embeddings`.
  static const int faceInputSize = 112;
  static const int faceEmbeddingDimensions = 128;
  static const String faceModelAssetPath =
      'assets/models/mobile_facenet.tflite';
  static const String faceModelVersion = 'mobilefacenet_v1_112_128';
}

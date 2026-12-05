import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../constants/app_constants.dart';
import '../theme/app_theme.dart';

/// Parsed payload from a dynamic attendance QR code (`{"s": sessionId, "t": token}`).
class QrScanPayload {
  const QrScanPayload({
    required this.sessionId,
    required this.token,
  });

  final String sessionId;
  final String token;
}

/// Shared helper utilities for formatting, QR parsing, BLE proof, and error display.
class AppUtils {
  AppUtils._();

  static final Random _random = Random.secure();
  static const String _codeChars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  /// Generates a 6-character uppercase alphanumeric class join code.
  static String generateClassCode() {
    return List.generate(
      6,
      (_) => _codeChars[_random.nextInt(_codeChars.length)],
    ).join();
  }

  /// Generates a 6-digit numeric fallback code.
  static String generateSessionCode() {
    final value = 100000 + _random.nextInt(900000);
    return value.toString();
  }

  /// Computes the 10-second time slot number (`floor(epochSeconds / 10)`).
  static int computeTimeSlot(
    DateTime utcNow, {
    Duration clockOffset = Duration.zero,
  }) {
    final aligned = utcNow.toUtc().add(clockOffset);
    final epochSeconds = aligned.millisecondsSinceEpoch / 1000.0;
    return (epochSeconds / AppConstants.qrRotationIntervalSeconds).floor();
  }

  /// Computes remaining whole seconds (1..10) in the current 10-second slot.
  static int computeSecondsRemainingInSlot(
    DateTime utcNow, {
    Duration clockOffset = Duration.zero,
  }) {
    final aligned = utcNow.toUtc().add(clockOffset);
    final epochSeconds = aligned.millisecondsSinceEpoch / 1000.0;
    final slot = (epochSeconds / AppConstants.qrRotationIntervalSeconds).floor();
    final elapsed = epochSeconds - (slot * AppConstants.qrRotationIntervalSeconds);
    final rem = (AppConstants.qrRotationIntervalSeconds - elapsed).ceil();
    return rem.clamp(1, AppConstants.qrRotationIntervalSeconds);
  }

  /// Builds the rotating QR JSON string `{"s": sessionId, "t": token}`.
  static String buildDynamicQrJson({
    required String sessionId,
    required String token,
  }) {
    return jsonEncode({'s': sessionId, 't': token});
  }

  /// Parses dynamic QR JSON (`{"s": "<uuid>", "t": "<token>"}`).
  static QrScanPayload? parseDynamicQrPayload(String raw) {
    final trimmed = raw.trim();
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        final sessionId = (decoded['s'] ?? decoded['session_id'])?.toString().trim();
        final token = (decoded['t'] ?? decoded['token'])?.toString().trim();
        if (sessionId != null &&
            sessionId.isNotEmpty &&
            token != null &&
            token.isNotEmpty) {
          return QrScanPayload(sessionId: sessionId, token: token);
        }
      }
    } catch (_) {
      // Not valid dynamic QR JSON.
    }
    return null;
  }

  /// Builds the BLE proximity proof string `<ble_uuid>:<slot>:<sha256_prefix>`.
  static String buildBleProof({
    required String bleUuid,
    required int slot,
    String? serviceDataHex,
  }) {
    final normalizedUuid = bleUuid.trim().toLowerCase();
    final digestHex = sha256
        .convert(utf8.encode('$normalizedUuid:$slot'))
        .toString()
        .substring(0, 16);
    if (serviceDataHex != null && serviceDataHex.isNotEmpty) {
      return '$normalizedUuid:$slot:$digestHex:$serviceDataHex';
    }
    return '$normalizedUuid:$slot:$digestHex';
  }

  /// Builds a compact 8-byte BLE service data payload for the teacher's scan response.
  static List<int> buildBleServiceDataBytes({
    required String bleUuid,
    required int slot,
  }) {
    final normalizedUuid = bleUuid.trim().toLowerCase();
    final hashBytes = sha256.convert(utf8.encode('$normalizedUuid:$slot')).bytes;
    final byteData = ByteData(8);
    byteData.setUint32(0, slot & 0xFFFFFFFF);
    for (int i = 0; i < 4; i++) {
      byteData.setUint8(4 + i, hashBytes[i]);
    }
    return byteData.buffer.asUint8List();
  }

  /// Converts Supabase/network/RPC errors into concise, user-friendly messages.
  static String extractErrorMessage(Object error) {
    final raw = error.toString();
    final lowerRaw = raw.toLowerCase();
    if (lowerRaw.contains('socketexception') ||
        lowerRaw.contains('failed host lookup') ||
        lowerRaw.contains('no address associated with hostname') ||
        lowerRaw.contains('clientexception') ||
        lowerRaw.contains('handshakeexception') ||
        lowerRaw.contains('connection refused') ||
        lowerRaw.contains('timed out')) {
      return 'Unable to reach the server. Please check your internet connection and try again.';
    }
    if (error is AuthException) {
      final msg = error.message;
      final lowerMsg = msg.toLowerCase();
      if (lowerMsg.contains('invalid login credentials')) {
        return 'Incorrect email or password. Please try again.';
      }
      if (lowerMsg.contains('user already registered')) {
        return 'An account with this email already exists.';
      }
      if (lowerMsg.contains('email not confirmed')) {
        return 'Please confirm your email address before signing in.';
      }
      return msg;
    }
    if (error is PostgrestException) {
      final msg = error.message;
      if (msg.isNotEmpty) {
        return _cleanRpcCodePrefix(msg);
      }
      return 'Database request failed. Please try again.';
    }
    if (raw.startsWith('Exception: ')) {
      return _cleanRpcCodePrefix(raw.substring('Exception: '.length));
    }
    return _cleanRpcCodePrefix(raw);
  }

  /// Returns whether [error] corresponds to a missing or expired face verification.
  static bool isFaceRequiredError(Object error) {
    return error.toString().toLowerCase().contains('face_required');
  }

  static String _cleanRpcCodePrefix(String message) {
    const prefixes = [
      'invalid_token:',
      'expired:',
      'not_enrolled:',
      'already_marked:',
      'ble_required:',
      'face_required:',
    ];
    final trimmed = message.trim();
    final lower = trimmed.toLowerCase();
    for (final prefix in prefixes) {
      if (lower.startsWith(prefix)) {
        return trimmed.substring(prefix.length).trim();
      }
    }
    return trimmed;
  }

  /// Displays a styled floating snackbar.
  static void showSnackBar(
    BuildContext context,
    String message, {
    bool isError = false,
    bool isSuccess = false,
  }) {
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    Color? backgroundColor;
    IconData icon = Icons.info_outline_rounded;
    if (isError) {
      backgroundColor = AppTheme.absentColor;
      icon = Icons.error_outline_rounded;
    } else if (isSuccess) {
      backgroundColor = AppTheme.presentColor;
      icon = Icons.check_circle_outline_rounded;
    }
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: backgroundColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        margin: const EdgeInsets.all(16),
        content: Row(
          children: [
            Icon(icon, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String formatDate(DateTime dt) {
    return DateFormat('EEE, MMM d, yyyy').format(dt.toLocal());
  }

  static String formatShortDate(DateTime dt) {
    return DateFormat('MMM d, yyyy').format(dt.toLocal());
  }

  static String formatTime(DateTime dt) {
    return DateFormat('hh:mm a').format(dt.toLocal());
  }

  static String formatDateTime(DateTime dt) {
    return DateFormat('MMM d, yyyy • hh:mm a').format(dt.toLocal());
  }

  static String formatCountdown(Duration duration) {
    if (duration.isNegative) return '00:00';
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    final hours = duration.inHours;
    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  static String greetingForHour(int hour) {
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }
}

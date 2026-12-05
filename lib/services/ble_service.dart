import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_ble_peripheral/flutter_ble_peripheral.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/constants/app_constants.dart';
import '../core/utils/app_utils.dart';

/// Availability status for student-side BLE scanning.
enum BleCheckState {
  ready,
  unsupported,
  permissionDenied,
  bluetoothOff,
}

/// Result returned when checking student BLE readiness.
class BleReadinessResult {
  const BleReadinessResult({
    required this.state,
    this.message,
  });

  final BleCheckState state;
  final String? message;

  bool get isReady => state == BleCheckState.ready;
}

/// Result returned when a student detects the teacher's BLE advertisement.
class BleProximityResult {
  const BleProximityResult({
    required this.rssi,
    required this.bleProof,
    this.deviceName,
  });

  final int rssi;
  final String bleProof;
  final String? deviceName;
}

/// Exception thrown for clear user-facing BLE failure states.
class BleProximityException implements Exception {
  const BleProximityException(this.message, {this.isBluetoothOff = false});
  final String message;
  final bool isBluetoothOff;

  @override
  String toString() => message;
}

/// Manages BLE peripheral advertising (Teacher) and BLE central scanning (Student).
class BleService {
  BleService();

  final FlutterBlePeripheral _peripheral = FlutterBlePeripheral();
  bool _isAdvertising = false;

  bool get isMobileBleSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  // ===========================================================================
  // TEACHER: BLE PERIPHERAL ADVERTISING
  // ===========================================================================

  /// Returns whether this device hardware/platform supports BLE advertising.
  Future<bool> isAdvertisingSupported() async {
    if (!isMobileBleSupportedPlatform) return false;
    try {
      return await _peripheral.isSupported;
    } catch (_) {
      return false;
    }
  }

  /// Checks whether Bluetooth is turned on for advertising.
  Future<bool> isBluetoothOnForAdvertising() async {
    if (!isMobileBleSupportedPlatform) return false;
    try {
      return await _peripheral.isBluetoothOn;
    } catch (_) {
      return false;
    }
  }

  /// Requests runtime permissions required to advertise BLE on Android/iOS.
  Future<bool> requestAdvertisePermissions() async {
    if (!isMobileBleSupportedPlatform) return false;

    if (Platform.isAndroid) {
      final statuses = await [
        Permission.bluetoothAdvertise,
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
        Permission.locationWhenInUse,
      ].request();

      final advGranted =
          statuses[Permission.bluetoothAdvertise]?.isGranted ?? false;
      final legacyOrConnectGranted =
          (statuses[Permission.bluetoothConnect]?.isGranted ?? false) ||
              (statuses[Permission.locationWhenInUse]?.isGranted ?? false);

      if (!advGranted && !legacyOrConnectGranted) {
        final pluginState = await _peripheral.requestPermission();
        return pluginState == PeripheralBluetoothState.granted ||
            pluginState == PeripheralBluetoothState.ready;
      }
      return true;
    }

    final state = await _peripheral.requestPermission();
    return state == PeripheralBluetoothState.granted ||
        state == PeripheralBluetoothState.ready;
  }

  /// Starts continuous high-power, low-latency BLE advertising for [bleUuid].
  Future<void> startAdvertising({
    required String bleUuid,
    List<int>? rotatingServiceData,
  }) async {
    if (!isMobileBleSupportedPlatform) {
      throw const BleProximityException(
        'BLE advertising is only available on physical Android/iOS phones.',
      );
    }

    final supported = await isAdvertisingSupported();
    if (!supported) {
      throw const BleProximityException(
        'This device does not support BLE advertising.',
      );
    }

    final btOn = await isBluetoothOnForAdvertising();
    if (!btOn) {
      throw const BleProximityException(
        'Please turn on Bluetooth to broadcast proximity for this session.',
        isBluetoothOff: true,
      );
    }

    final granted = await requestAdvertisePermissions();
    if (!granted) {
      throw const BleProximityException(
        'Bluetooth advertising permission was denied. Please grant permission in Settings.',
      );
    }

    await stopAdvertising();

    final coreData = AdvertiseDataCore(serviceUuid: bleUuid);
    const highFreqSettings = AdvertiseSettings(
      advertiseMode: AdvertiseMode.advertiseModeLowLatency,
      txPowerLevel: AdvertiseTxPower.advertiseTxPowerHigh,
      connectable: false,
      timeout: 0,
    );

    final androidSettings = Platform.isAndroid
        ? AndroidAdvertiseSettings(
            advertiseSettings: highFreqSettings,
            advertiseResponseData: rotatingServiceData != null
                ? AndroidAdvertiseData(
                    serviceDataUuid: bleUuid,
                    serviceData: rotatingServiceData,
                  )
                : null,
          )
        : null;

    try {
      final result = await _peripheral.start(
        advertiseData: coreData,
        androidSettings: androidSettings,
      );
      if (result == PeripheralBluetoothState.turnedOff) {
        throw const BleProximityException(
          'Bluetooth is turned off. Please turn it on and try again.',
          isBluetoothOff: true,
        );
      }
      if (result == PeripheralBluetoothState.denied) {
        throw const BleProximityException(
          'Bluetooth permission denied.',
        );
      }
      _isAdvertising = true;
    } on BleProximityException {
      rethrow;
    } catch (_) {
      // Fallback without scan-response service data if the chipset rejects it.
      final fallback = await _peripheral.start(
        advertiseData: coreData,
        androidSettings: Platform.isAndroid
            ? const AndroidAdvertiseSettings(
                advertiseSettings: highFreqSettings,
              )
            : null,
      );
      if (fallback == PeripheralBluetoothState.turnedOff) {
        throw const BleProximityException(
          'Bluetooth is turned off. Please turn it on and try again.',
          isBluetoothOff: true,
        );
      }
      _isAdvertising = true;
    }
  }

  /// Stops BLE advertising safely.
  Future<void> stopAdvertising() async {
    if (!isMobileBleSupportedPlatform) return;
    try {
      if (_isAdvertising || await _peripheral.isAdvertising) {
        await _peripheral.stop();
      }
    } catch (_) {
      // Ignore stop errors during cleanup.
    } finally {
      _isAdvertising = false;
    }
  }

  // ===========================================================================
  // STUDENT: BLE CENTRAL SCANNING
  // ===========================================================================

  /// Requests Bluetooth + Location permissions and ensures the Bluetooth adapter is ON.
  Future<BleReadinessResult> ensureStudentBluetoothReady({
    bool promptToEnable = true,
  }) async {
    if (!isMobileBleSupportedPlatform) {
      return const BleReadinessResult(
        state: BleCheckState.unsupported,
        message: 'Bluetooth proximity requires a physical Android or iOS device.',
      );
    }

    final supported = await FlutterBluePlus.isSupported;
    if (!supported) {
      return const BleReadinessResult(
        state: BleCheckState.unsupported,
        message: 'Bluetooth Low Energy is not supported on this device.',
      );
    }

    if (Platform.isAndroid) {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
      ].request();

      final scanOk = statuses[Permission.bluetoothScan]?.isGranted ?? false;
      final locOk = statuses[Permission.locationWhenInUse]?.isGranted ?? false;
      if (!scanOk && !locOk) {
        return const BleReadinessResult(
          state: BleCheckState.permissionDenied,
          message:
              'Bluetooth & Location permissions are needed to detect your teacher nearby.',
        );
      }
    } else if (Platform.isIOS) {
      final btStatus = await Permission.bluetooth.request();
      if (btStatus.isDenied || btStatus.isPermanentlyDenied) {
        return const BleReadinessResult(
          state: BleCheckState.permissionDenied,
          message:
              'Bluetooth permission was denied. Enable Bluetooth access in Settings.',
        );
      }
    }

    BluetoothAdapterState adapterState = await FlutterBluePlus.adapterState.first;
    if (adapterState != BluetoothAdapterState.on) {
      if (Platform.isAndroid && promptToEnable) {
        try {
          await FlutterBluePlus.turnOn();
          adapterState = await FlutterBluePlus.adapterState
              .where((s) => s != BluetoothAdapterState.turningOn)
              .first
              .timeout(const Duration(seconds: 6));
        } catch (_) {
          // User cancelled or failed to enable.
        }
      }
    }

    if (adapterState != BluetoothAdapterState.on) {
      return const BleReadinessResult(
        state: BleCheckState.bluetoothOff,
        message: 'Bluetooth is turned off. Please turn on Bluetooth to continue.',
      );
    }

    return const BleReadinessResult(state: BleCheckState.ready);
  }

  /// Scans for the teacher's advertisement matching [bleUuid] with RSSI >= [minRssi].
  /// Uses a filtered hardware scan first, then falls back to an unfiltered low-latency
  /// scan if needed (for Android chipsets where hardware UUID filters miss packets).
  Future<BleProximityResult> scanForTeacher({
    required String bleUuid,
    Duration timeout = AppConstants.bleScanTimeout,
    int minRssi = AppConstants.bleMinRssiDbm,
    Duration clockOffset = Duration.zero,
  }) async {
    final readiness = await ensureStudentBluetoothReady();
    if (!readiness.isReady) {
      throw BleProximityException(
        readiness.message ?? 'Bluetooth is not ready.',
        isBluetoothOff: readiness.state == BleCheckState.bluetoothOff,
      );
    }

    await stopScan();

    final normalizedTarget = bleUuid.trim().toLowerCase();
    final targetGuid = Guid(bleUuid);

    final firstStageMs = (timeout.inMilliseconds * 0.55).round();
    final firstStageTimeout = Duration(milliseconds: firstStageMs);
    final secondStageTimeout = timeout - firstStageTimeout;

    int? weakestSeenRssi;

    Future<BleProximityResult?> runScanPass({
      required List<Guid> withServices,
      required Duration passTimeout,
    }) async {
      final completer = Completer<BleProximityResult?>();
      final sub = FlutterBluePlus.scanResults.listen(
        (results) {
          if (completer.isCompleted) return;
          for (final result in results) {
            final matchesUuid = result.advertisementData.serviceUuids
                    .any((g) => g.str128.toLowerCase() == normalizedTarget) ||
                result.advertisementData.serviceData.keys
                    .any((g) => g.str128.toLowerCase() == normalizedTarget);

            if (!matchesUuid) continue;

            if (result.rssi < minRssi) {
              if (weakestSeenRssi == null || result.rssi > weakestSeenRssi!) {
                weakestSeenRssi = result.rssi;
              }
              continue;
            }

            String? serviceDataHex;
            for (final entry in result.advertisementData.serviceData.entries) {
              if (entry.key.str128.toLowerCase() == normalizedTarget &&
                  entry.value.isNotEmpty) {
                serviceDataHex = entry.value
                    .map((b) => b.toRadixString(16).padLeft(2, '0'))
                    .join();
                break;
              }
            }

            final slot = AppUtils.computeTimeSlot(
              DateTime.now().toUtc(),
              clockOffset: clockOffset,
            );
            final proof = AppUtils.buildBleProof(
              bleUuid: bleUuid,
              slot: slot,
              serviceDataHex: serviceDataHex,
            );

            completer.complete(
              BleProximityResult(
                rssi: result.rssi,
                bleProof: proof,
                deviceName: result.advertisementData.advName.isNotEmpty
                    ? result.advertisementData.advName
                    : result.device.platformName,
              ),
            );
            return;
          }
        },
        onError: (Object err) {
          if (!completer.isCompleted) {
            completer.completeError(
              BleProximityException(AppUtils.extractErrorMessage(err)),
            );
          }
        },
      );

      try {
        await FlutterBluePlus.startScan(
          withServices: withServices,
          timeout: passTimeout,
          continuousUpdates: true,
          androidScanMode: AndroidScanMode.lowLatency,
        );

        return await completer.future.timeout(
          passTimeout,
          onTimeout: () => null,
        );
      } finally {
        await sub.cancel();
        await stopScan();
      }
    }

    // Pass 1: Filtered scan by session bleUuid
    final pass1 = await runScanPass(
      withServices: [targetGuid],
      passTimeout: firstStageTimeout,
    );
    if (pass1 != null) return pass1;

    // Pass 2: Unfiltered low-latency scan (handles Android chipsets whose HW filter drops packets)
    if (secondStageTimeout.inMilliseconds > 500) {
      final pass2 = await runScanPass(
        withServices: const [],
        passTimeout: secondStageTimeout,
      );
      if (pass2 != null) return pass2;
    }

    if (weakestSeenRssi != null) {
      throw BleProximityException(
        'Teacher Bluetooth signal too weak ($weakestSeenRssi dBm). '
        'Move closer to your teacher (needs >= $minRssi dBm) and retry.',
      );
    }

    throw const BleProximityException(
      "Could not detect your teacher's Bluetooth nearby. "
      'Make sure Bluetooth & Location are on and move closer to your teacher.',
    );
  }

  /// Performs a fast BLE proximity verification right before calling `mark_attendance`.
  Future<BleProximityResult> quickVerifyProximity({
    required String bleUuid,
    Duration clockOffset = Duration.zero,
  }) {
    return scanForTeacher(
      bleUuid: bleUuid,
      timeout: AppConstants.bleQuickVerifyTimeout,
      clockOffset: clockOffset,
    );
  }

  /// Stops any active BLE central scan.
  Future<void> stopScan() async {
    if (!isMobileBleSupportedPlatform) return;
    try {
      if (FlutterBluePlus.isScanningNow) {
        await FlutterBluePlus.stopScan();
      }
    } catch (_) {
      // Ignore cleanup errors.
    }
  }

  /// Releases both peripheral advertising and central scanning resources.
  Future<void> dispose() async {
    await stopScan();
    await stopAdvertising();
  }
}

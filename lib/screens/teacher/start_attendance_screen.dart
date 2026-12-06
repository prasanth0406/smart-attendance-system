import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/constants/app_constants.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/attendance_record.dart';
import '../../models/attendance_session.dart';
import '../../models/user_profile.dart';
import '../../providers/auth_provider.dart';
import '../../providers/teacher_provider.dart';
import '../../services/ble_service.dart';
import '../../services/session_timeout_service.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/status_badge.dart';

/// Allows a teacher to configure and run a live attendance session with a
/// 10-second rotating QR code, rotating 6-digit code, optional BLE proximity
/// advertising, realtime student check-in list, and wakelock.
class StartAttendanceScreen extends StatefulWidget {
  const StartAttendanceScreen({
    super.key,
    this.initialClassId,
    this.activeSession,
  });

  final String? initialClassId;
  final AttendanceSession? activeSession;

  @override
  State<StartAttendanceScreen> createState() => _StartAttendanceScreenState();
}

class _StartAttendanceScreenState extends State<StartAttendanceScreen> {
  final BleService _bleService = BleService();

  String? _selectedClassId;
  int _selectedDurationMinutes = 10;
  bool _requireBle = true;
  bool _bleSupported = true;
  bool _checkedBleSupport = false;
  bool _isAdvertisingBle = false;
  String? _bleWarning;

  AttendanceSession? _session;
  QrTokenData? _tokenData;
  DateTime? _slotEndsAtLocal;
  Duration _remaining = Duration.zero;
  double _slotProgress = 1.0;
  int _slotSecondsLeft = AppConstants.qrRotationIntervalSeconds;

  Timer? _countdownTimer;
  Timer? _tokenRefreshTimer;
  Map<String, UserProfile> _enrolledStudents = {};
  bool _isFetchingToken = false;
  SessionTimeoutService? _sessionTimeout;

  bool get _isIos => !kIsWeb && Platform.isIOS;

  @override
  void initState() {
    super.initState();
    _sessionTimeout = context.read<SessionTimeoutService>();
    _sessionTimeout?.registerCleanup(_stopAllTimersAndBle);
    _session = widget.activeSession;
    _tokenData = widget.activeSession?.initialTokenData;
    _selectedClassId = widget.initialClassId ?? _session?.classId;
    if (_session != null) {
      _requireBle = _session!.requireBle;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _checkBleSupport();
      if (!mounted) return;

      final teacherId = context.read<AuthProvider>().profile?.id;
      final teacher = context.read<TeacherProvider>();
      if (teacherId != null && teacher.classes.isEmpty) {
        await teacher.loadClasses(teacherId);
      }
      if (!mounted) return;
      if (_selectedClassId == null && teacher.classes.isNotEmpty) {
        setState(() => _selectedClassId = teacher.classes.first.id);
      }
      if (_session != null) {
        await _activateLiveSession(_session!);
      }
    });
  }

  @override
  void dispose() {
    _sessionTimeout?.unregisterCleanup(_stopAllTimersAndBle);
    _stopAllTimersAndBle();
    super.dispose();
  }

  Future<void> _stopAllTimersAndBle() async {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _tokenRefreshTimer?.cancel();
    _tokenRefreshTimer = null;
    await _bleService.dispose();
    try {
      await WakelockPlus.disable();
    } catch (_) {}
  }

  Future<void> _checkBleSupport() async {
    final supported = await _bleService.isAdvertisingSupported();
    if (!mounted) return;
    setState(() {
      _bleSupported = supported;
      _checkedBleSupport = true;
      if (!supported && _session == null) {
        _bleWarning =
            'Bluetooth advertising is not supported on this device. '
            'Turn off "Require Bluetooth proximity" below to run this session without BLE.';
      }
    });
  }

  Future<void> _loadEnrolledMap(String classId) async {
    final enrollments =
        await context.read<TeacherProvider>().fetchClassStudents(classId);
    if (!mounted) return;
    setState(() {
      _enrolledStudents = {
        for (final e in enrollments)
          if (e.student != null) e.studentId: e.student!,
      };
    });
  }

  Future<void> _activateLiveSession(AttendanceSession session) async {
    await _loadEnrolledMap(session.classId);

    try {
      await WakelockPlus.enable();
    } catch (_) {}

    if (_tokenData == null) {
      await _refreshQrToken(initial: true);
    } else {
      _applyTokenData(_tokenData!);
    }

    if (session.requireBle && session.bleUuid.isNotEmpty) {
      await _startBleAdvertising(session);
    }

    _startCountdownTicker();
  }

  Future<void> _startBleAdvertising(AttendanceSession session) async {
    try {
      final slot = _tokenData?.slot ??
          AppUtils.computeTimeSlot(
            DateTime.now().toUtc(),
            clockOffset: session.clockOffset,
          );
      final serviceData = AppUtils.buildBleServiceDataBytes(
        bleUuid: session.bleUuid,
        slot: slot,
      );
      await _bleService.startAdvertising(
        bleUuid: session.bleUuid,
        rotatingServiceData: serviceData,
      );
      if (mounted) {
        setState(() {
          _isAdvertisingBle = true;
          _bleWarning = null;
        });
      }
    } catch (e) {
      if (mounted) {
        final msg = AppUtils.extractErrorMessage(e);
        setState(() {
          _isAdvertisingBle = false;
          _bleWarning = msg;
        });
        AppUtils.showSnackBar(context, msg, isError: true);
      }
    }
  }

  void _startCountdownTicker() {
    _countdownTimer?.cancel();
    _updateTimersTick();
    _countdownTimer = Timer.periodic(
      const Duration(milliseconds: 200),
      (_) => _updateTimersTick(),
    );
  }

  void _updateTimersTick() {
    final session = _session;
    if (session == null || !mounted) return;

    final rem = session.remainingDuration;
    final slotEnd = _slotEndsAtLocal;
    double progress = 1.0;
    int secLeft = AppConstants.qrRotationIntervalSeconds;

    if (slotEnd != null) {
      final msLeft = slotEnd.difference(DateTime.now()).inMilliseconds;
      const totalMs = AppConstants.qrRotationIntervalSeconds * 1000;
      progress = (msLeft / totalMs).clamp(0.0, 1.0);
      secLeft = (msLeft / 1000.0).ceil().clamp(0, AppConstants.qrRotationIntervalSeconds);
    }

    setState(() {
      _remaining = rem;
      _slotProgress = progress;
      _slotSecondsLeft = secLeft;
    });

    if (rem == Duration.zero) {
      _countdownTimer?.cancel();
      _tokenRefreshTimer?.cancel();
      _bleService.stopAdvertising();
    }
  }

  void _applyTokenData(QrTokenData data) {
    final nowLocal = DateTime.now();
    _slotEndsAtLocal = nowLocal.add(Duration(milliseconds: data.msRemaining));
    setState(() {
      _tokenData = data;
      _slotSecondsLeft = data.secondsRemaining;
      _slotProgress =
          (data.msRemaining / (AppConstants.qrRotationIntervalSeconds * 1000))
              .clamp(0.0, 1.0);
    });

    // Schedule prefetch ~350ms before the server slot boundary so transitions stay crisp.
    _tokenRefreshTimer?.cancel();
    final delayMs = math.max(250, data.msRemaining - 350);
    _tokenRefreshTimer = Timer(
      Duration(milliseconds: delayMs),
      () => _refreshQrToken(),
    );
  }

  Future<void> _refreshQrToken({bool initial = false}) async {
    final session = _session;
    if (session == null || !mounted || _isFetchingToken) return;
    if (!initial && session.remainingDuration == Duration.zero) return;

    _isFetchingToken = true;
    try {
      final prevSlot = _tokenData?.slot;
      final fetched =
          await context.read<TeacherProvider>().fetchCurrentQrToken(session.id);
      if (!mounted) return;

      // If we prefetched slightly before the server boundary and the slot hasn't
      // rolled over yet, schedule a fast follow-up right after the boundary.
      if (!initial && prevSlot != null && fetched.slot == prevSlot) {
        _tokenRefreshTimer?.cancel();
        final boundaryDelay = math.max(120, fetched.msRemaining + 60);
        _tokenRefreshTimer = Timer(
          Duration(milliseconds: boundaryDelay),
          () => _refreshQrToken(),
        );
        return;
      }

      _applyTokenData(fetched);
    } catch (e) {
      if (!mounted) return;
      final msg = AppUtils.extractErrorMessage(e);
      if (msg.toLowerCase().contains('expired') ||
          msg.toLowerCase().contains('ended')) {
        _countdownTimer?.cancel();
        _tokenRefreshTimer?.cancel();
        await _bleService.stopAdvertising();
      } else {
        // Retry transiently after 2 seconds.
        _tokenRefreshTimer?.cancel();
        _tokenRefreshTimer = Timer(
          const Duration(seconds: 2),
          () => _refreshQrToken(),
        );
      }
    } finally {
      _isFetchingToken = false;
    }
  }

  Future<void> _startSession() async {
    final teacherId = context.read<AuthProvider>().profile?.id;
    if (teacherId == null || _selectedClassId == null) return;

    if (_requireBle) {
      if (!_bleSupported) {
        AppUtils.showSnackBar(
          context,
          'BLE advertising is unsupported on this device. Turn off Bluetooth proximity to continue.',
          isError: true,
        );
        return;
      }

      final btOn = await _bleService.isBluetoothOnForAdvertising();
      if (!mounted) return;
      if (!btOn) {
        AppUtils.showSnackBar(
          context,
          'Bluetooth is turned off. Please turn on Bluetooth or disable proximity mode.',
          isError: true,
        );
        return;
      }

      final permOk = await _bleService.requestAdvertisePermissions();
      if (!mounted) return;
      if (!permOk) {
        AppUtils.showSnackBar(
          context,
          'Bluetooth advertising permission denied. Grant permission or disable proximity mode.',
          isError: true,
        );
        return;
      }
    }

    final teacher = context.read<TeacherProvider>();
    final created = await teacher.startSession(
      classId: _selectedClassId!,
      teacherId: teacherId,
      durationMinutes: _selectedDurationMinutes,
      requireBle: _requireBle,
    );

    if (!mounted) return;

    if (created == null) {
      AppUtils.showSnackBar(
        context,
        teacher.errorMessage ?? 'Could not start attendance session.',
        isError: true,
      );
      return;
    }

    setState(() {
      _session = created;
      _tokenData = created.initialTokenData;
    });
    await _activateLiveSession(created);
    if (!mounted) return;
    AppUtils.showSnackBar(
      context,
      'Live rotating QR session started!',
      isSuccess: true,
    );
  }

  Future<void> _endSession() async {
    final session = _session;
    if (session == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('End Attendance Session'),
        content: const Text(
          'Ending this session will stop QR rotation, stop Bluetooth advertising, '
          'and mark remaining enrolled students as absent.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep Active'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.absentColor,
              minimumSize: const Size(110, 42),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('End Session'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    final teacher = context.read<TeacherProvider>();
    final ok = await teacher.endSession(session.id);
    if (!mounted) return;

    if (ok) {
      await _stopAllTimersAndBle();
      if (!mounted) return;
      AppUtils.showSnackBar(
        context,
        'Session ended. You can review or edit records now.',
        isSuccess: true,
      );
      context.pushReplacement('/teacher/session/${session.id}');
    } else {
      AppUtils.showSnackBar(
        context,
        teacher.errorMessage ?? 'Failed to end session.',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final teacher = context.watch<TeacherProvider>();

    return Scaffold(
      appBar: AppBar(
        title: Text(_session == null ? 'Start Attendance' : 'Live Session'),
      ),
      body: _session == null
          ? _buildSetupBody(context, teacher)
          : _buildLiveSessionBody(context, teacher, _session!),
    );
  }

  Widget _buildSetupBody(BuildContext context, TeacherProvider teacher) {
    final theme = Theme.of(context);
    if (teacher.classes.isEmpty) {
      return EmptyState(
        icon: Icons.class_outlined,
        title: 'No classes available',
        subtitle: 'Create a class in the Classes tab before starting a session.',
        actionLabel: 'Back',
        onAction: () => context.pop(),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Configure Session',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'A new dynamic QR & 6-digit code is generated every 10 seconds to block screenshot sharing.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                DropdownButtonFormField<String>(
                  initialValue: _selectedClassId,
                  decoration: const InputDecoration(
                    labelText: 'Select Class',
                    prefixIcon: Icon(Icons.class_outlined),
                  ),
                  items: teacher.classes
                      .map(
                        (c) => DropdownMenuItem<String>(
                          value: c.id,
                          child: Text('${c.name} (${c.subject})'),
                        ),
                      )
                      .toList(),
                  onChanged: teacher.isSubmitting
                      ? null
                      : (value) => setState(() => _selectedClassId = value),
                ),
                const SizedBox(height: 20),
                Text(
                  'Session Duration',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                SegmentedButton<int>(
                  segments: AppConstants.sessionDurationOptions
                      .map(
                        (mins) => ButtonSegment<int>(
                          value: mins,
                          label: Text('$mins min'),
                        ),
                      )
                      .toList(),
                  selected: {_selectedDurationMinutes},
                  onSelectionChanged: teacher.isSubmitting
                      ? null
                      : (selection) => setState(
                            () => _selectedDurationMinutes = selection.first,
                          ),
                ),
                const SizedBox(height: 18),
                Material(
                  color: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: SwitchListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                    secondary: Icon(
                      Icons.bluetooth_searching_rounded,
                      color: _requireBle
                          ? AppTheme.primaryColor
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                    title: const Text(
                      'Require Bluetooth proximity',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: const Text(
                      'Only students physically near your phone can scan.',
                    ),
                    value: _requireBle,
                    onChanged: teacher.isSubmitting
                        ? null
                        : (val) => setState(() => _requireBle = val),
                  ),
                ),
                if (_checkedBleSupport && !_bleSupported && _requireBle) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppTheme.lateColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: AppTheme.lateColor.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.bluetooth_disabled_rounded,
                              color: AppTheme.lateColor,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _bleWarning ??
                                    'BLE advertising is not supported on this device.',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            onPressed: () => setState(() => _requireBle = false),
                            child: const Text('Turn off Bluetooth proximity'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 22),
                FilledButton.icon(
                  onPressed: teacher.isSubmitting || _selectedClassId == null
                      ? null
                      : _startSession,
                  icon: teacher.isSubmitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.qr_code_2_rounded),
                  label: const Text('Generate Rotating QR & Start'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLiveSessionBody(
    BuildContext context,
    TeacherProvider teacher,
    AttendanceSession session,
  ) {
    final theme = Theme.of(context);
    final isExpired = _remaining == Duration.zero;
    final tokenData = _tokenData;
    final qrData = tokenData?.qrJsonPayload ??
        AppUtils.buildDynamicQrJson(
          sessionId: session.id,
          token: session.sessionCode,
        );
    final displayManualCode = tokenData?.manualCode ?? session.sessionCode;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_isIos && session.requireBle) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.accentColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: AppTheme.accentColor.withValues(alpha: 0.35),
              ),
            ),
            child: const Row(
              children: [
                Icon(Icons.info_outline_rounded, color: AppTheme.accentColor),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Keep this app open in the foreground while Bluetooth proximity is active on iOS. Screen stay-awake is enabled.',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            session.className ?? 'Attendance Session',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (session.subject != null)
                            Text(
                              session.subject!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: (isExpired
                                ? AppTheme.absentColor
                                : AppTheme.presentColor)
                            .withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.timer_outlined,
                            size: 16,
                            color: isExpired
                                ? AppTheme.absentColor
                                : AppTheme.presentColor,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            isExpired
                                ? 'Expired'
                                : AppUtils.formatCountdown(_remaining),
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: isExpired
                                  ? AppTheme.absentColor
                                  : AppTheme.presentColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _StatusPill(
                      icon: session.requireBle
                          ? (_isAdvertisingBle
                              ? Icons.bluetooth_connected_rounded
                              : Icons.bluetooth_disabled_rounded)
                          : Icons.bluetooth_disabled_rounded,
                      label: session.requireBle
                          ? (_isAdvertisingBle
                              ? 'Bluetooth Proximity Broadcasting'
                              : 'BLE Broadcast Issue')
                          : 'Bluetooth Proximity Off',
                      color: session.requireBle
                          ? (_isAdvertisingBle
                              ? AppTheme.primaryColor
                              : AppTheme.lateColor)
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                    if (_isAdvertisingBle)
                      const _StatusPill(
                        icon: Icons.screen_lock_portrait_outlined,
                        label: 'Screen Awake On',
                        color: AppTheme.secondaryColor,
                      ),
                  ],
                ),
                if (_bleWarning != null && session.requireBle) ...[
                  const SizedBox(height: 10),
                  Text(
                    _bleWarning!,
                    style: const TextStyle(
                      color: AppTheme.absentColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final qrSize = math.min(constraints.maxWidth - 24, 300.0);
                    return Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Center(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          child: QrImageView(
                            key: ValueKey(qrData),
                            data: qrData,
                            version: QrVersions.auto,
                            size: qrSize,
                            backgroundColor: Colors.white,
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Dynamic QR rotates every 10s',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      '${_slotSecondsLeft}s',
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w900,
                        color: _slotSecondsLeft <= 3
                            ? AppTheme.lateColor
                            : theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 8,
                    value: _slotProgress,
                    backgroundColor:
                        theme.colorScheme.primary.withValues(alpha: 0.14),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      _slotSecondsLeft <= 3
                          ? AppTheme.lateColor
                          : theme.colorScheme.primary,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Center(
                  child: Text(
                    'ROTATING 6-DIGIT FALLBACK CODE',
                    style: theme.textTheme.labelSmall?.copyWith(
                      letterSpacing: 1.1,
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: displayManualCode));
                      AppUtils.showSnackBar(
                        context,
                        'Current code $displayManualCode copied!',
                        isSuccess: true,
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            displayManualCode,
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.w900,
                              letterSpacing: 6,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                            Icons.copy_rounded,
                            size: 18,
                            color: theme.colorScheme.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.absentColor,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: teacher.isSubmitting ? null : _endSession,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: const Text('End Session & Finalize'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        StreamBuilder<List<AttendanceRecord>>(
          stream: teacher.streamSessionRecords(session.id),
          builder: (context, snapshot) {
            final records = snapshot.data ?? [];
            final presentOrLate = records
                .where((r) => r.status != AttendanceStatus.absent)
                .toList();

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Checked-In Students (${presentOrLate.length}/${_enrolledStudents.length})',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (snapshot.connectionState == ConnectionState.waiting)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (presentOrLate.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: Center(
                        child: Text(
                          'Waiting for students to scan the rotating QR or enter the code...',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  )
                else
                  ...presentOrLate.map((rec) {
                    final student = _enrolledStudents[rec.studentId];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor:
                                AppTheme.presentColor.withValues(alpha: 0.14),
                            child: Text(
                              (student?.fullName.isNotEmpty ?? false)
                                  ? student!.fullName[0].toUpperCase()
                                  : 'S',
                              style: const TextStyle(
                                color: AppTheme.presentColor,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          title: Text(
                            student?.fullName ?? 'Student',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            'Roll: ${student?.rollNumber ?? 'N/A'} • ${AppUtils.formatTime(rec.markedAt)}',
                          ),
                          trailing: StatusBadge(status: rec.status, compact: true),
                        ),
                      ),
                    );
                  }),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

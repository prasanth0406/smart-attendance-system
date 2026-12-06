import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../models/attendance_record.dart';
import '../../models/attendance_session.dart';
import '../../providers/auth_provider.dart';
import '../../providers/student_provider.dart';
import '../../services/ble_service.dart';
import '../../services/face_auth_service.dart';
import '../../services/face_embedding_service.dart';
import '../../services/session_timeout_service.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/face_camera_capture.dart';
import '../../widgets/status_badge.dart';

enum _MarkMode { scan, manual }

enum _BleStepStatus { idle, searching, connected, error }

enum _FaceGateStatus { checking, needsVerification, verified }

/// Student Mark Attendance screen enforcing optional BLE proximity verification
/// before unlocking the rotating QR scanner and rotating 6-digit code entry.
class MarkAttendanceScreen extends StatefulWidget {
  const MarkAttendanceScreen({super.key, this.initialSessionId});

  final String? initialSessionId;

  @override
  State<MarkAttendanceScreen> createState() => _MarkAttendanceScreenState();
}

class _MarkAttendanceScreenState extends State<MarkAttendanceScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _codeCtrl = TextEditingController();
  final BleService _bleService = BleService();

  late final AnimationController _pulseCtrl;
  MobileScannerController? _scannerCtrl;

  _MarkMode _mode = _MarkMode.scan;
  bool _torchOn = false;
  bool _handledScan = false;

  String? _selectedSessionId;
  _BleStepStatus _bleStatus = _BleStepStatus.idle;
  String? _bleError;
  int? _detectedRssi;
  bool _isQuickVerifying = false;

  MarkAttendanceResult? _successResult;
  String? _errorResult;

  _FaceGateStatus _faceGate = _FaceGateStatus.checking;
  bool _faceSubmitting = false;
  String? _faceError;
  SessionTimeoutService? _sessionTimeout;

  bool get _supportsScanner =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    _sessionTimeout = context.read<SessionTimeoutService>();
    _sessionTimeout?.registerCleanup(_cleanupActiveHardware);
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
    _mode = _supportsScanner ? _MarkMode.scan : _MarkMode.manual;
    _selectedSessionId = widget.initialSessionId;

    WidgetsBinding.instance.addPostFrameCallback((_) => _startFaceGateFlow());
  }

  Future<void> _startFaceGateFlow() async {
    if (!mounted) return;
    setState(() {
      _faceGate = _FaceGateStatus.checking;
      _faceSubmitting = false;
      _faceError = null;
    });

    final auth = context.read<AuthProvider>();
    bool enrolled = false;
    try {
      enrolled = await auth.checkStudentFaceEnrolled();
    } catch (e) {
      if (!mounted) return;
      final msg = AppUtils.extractErrorMessage(e);
      AppUtils.showSnackBar(context, msg, isError: true);
      setState(() {
        _faceGate = _FaceGateStatus.needsVerification;
        _faceError = msg;
      });
      return;
    }
    if (!mounted) return;

    if (!enrolled) {
      const msg =
          'Please complete your face registration before marking attendance.';
      AppUtils.showSnackBar(context, msg, isError: true);
      auth.requireFaceRegistration(message: msg);
      return;
    }

    setState(() {
      _faceGate = _FaceGateStatus.needsVerification;
      _faceError = null;
    });
  }

  Future<void> _handleVerificationSamples(
    List<FaceSamplePayload> samples,
  ) async {
    if (!mounted) return;
    setState(() {
      _faceSubmitting = true;
      _faceError = null;
    });

    final auth = context.read<AuthProvider>();
    final averaged = FaceEmbeddingService.averageAndNormalizeEmbeddings(
      samples.map((s) => s.embedding).toList(growable: false),
    );
    final ok = await auth.verifyStudentFace(averaged);
    if (!mounted) return;

    if (ok) {
      setState(() {
        _faceSubmitting = false;
        _faceGate = _FaceGateStatus.verified;
        _faceError = null;
      });
      await _initializeSessions();
    } else if (auth.needsFaceRegistration) {
      AppUtils.showSnackBar(
        context,
        auth.errorMessage ??
            'Please complete your face registration before marking attendance.',
        isError: true,
      );
    } else {
      setState(() {
        _faceSubmitting = false;
        _faceError = auth.errorMessage ??
            'Face not recognized. Improve lighting, blink once, and retry.';
      });
    }
  }

  Future<void> _cleanupActiveHardware() async {
    try {
      await _scannerCtrl?.stop();
    } catch (_) {}
    await _bleService.dispose();
  }

  @override
  void dispose() {
    _sessionTimeout?.unregisterCleanup(_cleanupActiveHardware);
    _pulseCtrl.dispose();
    _codeCtrl.dispose();
    _scannerCtrl?.dispose();
    _bleService.dispose();
    super.dispose();
  }

  Future<void> _initializeSessions() async {
    final studentId = context.read<AuthProvider>().profile?.id;
    final student = context.read<StudentProvider>();
    if (studentId != null) {
      await student.loadAll(studentId);
    }
    if (!mounted) return;

    final sessions = student.activeSessions;
    if (_selectedSessionId == null && sessions.isNotEmpty) {
      final unmarked = sessions.where((s) => !s.alreadyMarked).toList();
      _selectedSessionId =
          (unmarked.isNotEmpty ? unmarked.first : sessions.first).id;
    }

    setState(() {});
    await _evaluateBleRequirement();
  }

  AttendanceSession? _resolveSelectedSession(List<AttendanceSession> sessions) {
    if (sessions.isEmpty) return null;
    if (_selectedSessionId != null) {
      final match = sessions.where((s) => s.id == _selectedSessionId);
      if (match.isNotEmpty) return match.first;
    }
    return sessions.first;
  }

  Future<void> _evaluateBleRequirement() async {
    final sessions = context.read<StudentProvider>().activeSessions;
    final selected = _resolveSelectedSession(sessions);
    if (selected == null) return;

    if (!selected.requireBle) {
      setState(() {
        _bleStatus = _BleStepStatus.connected;
        _bleError = null;
      });
      _ensureScannerStarted();
      return;
    }

    await _startBleProximitySearch(selected);
  }

  void _ensureScannerStarted() {
    if (_mode == _MarkMode.scan && _supportsScanner) {
      _scannerCtrl ??= MobileScannerController(
        detectionSpeed: DetectionSpeed.noDuplicates,
      );
      _scannerCtrl?.start();
    }
  }

  Future<void> _startBleProximitySearch(AttendanceSession session) async {
    if (_bleStatus == _BleStepStatus.searching) return;

    setState(() {
      _bleStatus = _BleStepStatus.searching;
      _bleError = null;
      _detectedRssi = null;
    });

    try {
      final result = await _bleService.scanForTeacher(
        bleUuid: session.bleUuid,
        clockOffset: session.clockOffset,
      );
      if (!mounted) return;
      setState(() {
        _bleStatus = _BleStepStatus.connected;
        _detectedRssi = result.rssi;
        _bleError = null;
      });
      _ensureScannerStarted();
    } catch (e) {
      if (!mounted) return;
      final msg = AppUtils.extractErrorMessage(e);
      setState(() {
        _bleStatus = _BleStepStatus.error;
        _bleError = msg;
      });
      AppUtils.showSnackBar(context, msg, isError: true);
    }
  }

  Future<void> _submitAttendance({
    required String sessionId,
    required String token,
  }) async {
    final studentId = context.read<AuthProvider>().profile?.id;
    if (studentId == null) return;

    final student = context.read<StudentProvider>();
    if (student.isSubmitting || _isQuickVerifying) return;

    setState(() {
      _successResult = null;
      _errorResult = null;
    });

    final matching = student.activeSessions.where((s) => s.id == sessionId);
    final targetSession = matching.isNotEmpty
        ? matching.first
        : _resolveSelectedSession(student.activeSessions);

    String? bleProof;
    if (targetSession != null && targetSession.requireBle) {
      setState(() => _isQuickVerifying = true);
      try {
        final quick = await _bleService.quickVerifyProximity(
          bleUuid: targetSession.bleUuid,
          clockOffset: targetSession.clockOffset,
        );
        bleProof = quick.bleProof;
        if (mounted) {
          setState(() => _detectedRssi = quick.rssi);
        }
      } catch (e) {
        if (!mounted) return;
        final msg = AppUtils.extractErrorMessage(e);
        setState(() {
          _isQuickVerifying = false;
          _errorResult = msg;
          _handledScan = false;
        });
        AppUtils.showSnackBar(context, msg, isError: true);
        return;
      } finally {
        if (mounted) {
          setState(() => _isQuickVerifying = false);
        }
      }
    }

    final result = await student.markAttendance(
      studentId: studentId,
      sessionId: sessionId,
      token: token,
      bleProof: bleProof,
    );

    if (!mounted) return;
    if (result != null) {
      await _scannerCtrl?.stop();
      if (!mounted) return;
      setState(() => _successResult = result);
      AppUtils.showSnackBar(
        context,
        'Attendance marked as ${result.status.label}!',
        isSuccess: true,
      );
    } else if (student.lastErrorRequiresFace) {
      await _scannerCtrl?.stop();
      if (!mounted) return;
      final msg = student.errorMessage ??
          'Face verification expired. Please verify your face again.';
      setState(() {
        _handledScan = false;
        _successResult = null;
        _errorResult = null;
        _bleStatus = _BleStepStatus.idle;
        _faceGate = _FaceGateStatus.needsVerification;
        _faceSubmitting = false;
        _faceError = msg;
      });
      AppUtils.showSnackBar(context, msg, isError: true);
    } else {
      final msg = student.errorMessage ?? 'Could not mark attendance.';
      setState(() => _errorResult = msg);
      AppUtils.showSnackBar(context, msg, isError: true);
    }
  }

  void _onQrDetected(BarcodeCapture capture) {
    if (_handledScan) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null) continue;
      final parsed = AppUtils.parseDynamicQrPayload(raw);
      if (parsed != null) {
        _handledScan = true;
        _scannerCtrl?.stop();
        _submitAttendance(
          sessionId: parsed.sessionId,
          token: parsed.token,
        );
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final student = context.watch<StudentProvider>();
    final sessions = student.activeSessions;
    final selected = _resolveSelectedSession(sessions);
    final theme = Theme.of(context);

    final isUnlocked = selected != null &&
        (!selected.requireBle || _bleStatus == _BleStepStatus.connected);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Mark Attendance'),
        actions: [
          if (_faceGate == _FaceGateStatus.verified)
            IconButton(
              tooltip: 'Refresh sessions',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: _initializeSessions,
            ),
        ],
      ),
      body: _faceGate == _FaceGateStatus.checking
          ? const Center(child: CircularProgressIndicator())
          : _faceGate == _FaceGateStatus.needsVerification
              ? SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Verify Your Face',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Blink once naturally while looking straight at the camera before continuing to Bluetooth & QR verification.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 16),
                          FaceCameraCapture(
                            poseSteps: const [
                              FacePoseStep.front,
                              FacePoseStep.front,
                              FacePoseStep.front,
                            ],
                            requireBlinkLiveness: true,
                            silentVerificationCapture: true,
                            isSubmitting: _faceSubmitting,
                            errorText: _faceError,
                            onSamplesCaptured: _handleVerificationSamples,
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : student.isLoading && sessions.isEmpty
                  ? const Center(child: CircularProgressIndicator())
                  : sessions.isEmpty
              ? EmptyState(
                  icon: Icons.bluetooth_searching_rounded,
                  title: 'No active sessions available',
                  subtitle:
                      'Wait for your teacher to start an attendance session for one of your joined classes.',
                  actionLabel: 'Refresh',
                  onAction: _initializeSessions,
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (sessions.length > 1) ...[
                      DropdownButtonFormField<String>(
                        initialValue: selected?.id,
                        decoration: const InputDecoration(
                          labelText: 'Active Session',
                          prefixIcon: Icon(Icons.class_outlined),
                        ),
                        items: sessions
                            .map(
                              (s) => DropdownMenuItem<String>(
                                value: s.id,
                                child: Text(
                                  '${s.className ?? 'Class'} (${s.subject ?? ''})',
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          if (val == null || val == _selectedSessionId) return;
                          setState(() {
                            _selectedSessionId = val;
                            _bleStatus = _BleStepStatus.idle;
                            _bleError = null;
                            _successResult = null;
                            _errorResult = null;
                            _handledScan = false;
                          });
                          _evaluateBleRequirement();
                        },
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (selected != null && selected.requireBle) ...[
                      _buildBleStatusCard(theme, selected),
                      const SizedBox(height: 16),
                    ],
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 350),
                      transitionBuilder: (child, anim) => ScaleTransition(
                        scale: CurvedAnimation(
                          parent: anim,
                          curve: Curves.easeOutBack,
                        ),
                        child: FadeTransition(opacity: anim, child: child),
                      ),
                      child: _buildResultBanner(theme),
                    ),
                    if (isUnlocked && _successResult == null) ...[
                      SegmentedButton<_MarkMode>(
                        segments: [
                          ButtonSegment(
                            value: _MarkMode.scan,
                            enabled: _supportsScanner,
                            label: const Text('Scan QR'),
                            icon: const Icon(Icons.qr_code_scanner_rounded),
                          ),
                          const ButtonSegment(
                            value: _MarkMode.manual,
                            label: Text('Enter Code'),
                            icon: Icon(Icons.dialpad_rounded),
                          ),
                        ],
                        selected: {_mode},
                        onSelectionChanged: (sel) {
                          final next = sel.first;
                          setState(() {
                            _mode = next;
                            _handledScan = false;
                            _errorResult = null;
                          });
                          if (next == _MarkMode.scan && _supportsScanner) {
                            _ensureScannerStarted();
                          } else {
                            _scannerCtrl?.stop();
                          }
                        },
                      ),
                      const SizedBox(height: 16),
                      if (_mode == _MarkMode.scan && _supportsScanner)
                        _buildScannerCard(theme, student)
                      else
                        _buildManualCodeCard(theme, student, selected),
                    ],
                  ],
                ),
    );
  }

  Widget _buildBleStatusCard(ThemeData theme, AttendanceSession session) {
    if (_bleStatus == _BleStepStatus.searching) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            children: [
              AnimatedBuilder(
                animation: _pulseCtrl,
                builder: (context, child) {
                  final scale = 0.92 + (_pulseCtrl.value * 0.16);
                  return Transform.scale(scale: scale, child: child);
                },
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryColor.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.bluetooth_searching_rounded,
                    size: 42,
                    color: AppTheme.primaryColor,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                "Searching for your teacher's Bluetooth...",
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Stay within range of ${session.className ?? 'your teacher'}. Checking signal...',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_bleStatus == _BleStepStatus.connected) {
      return Card(
        color: AppTheme.presentColor.withValues(alpha: 0.08),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: AppTheme.presentColor.withValues(alpha: 0.4),
          ),
        ),
        child: ListTile(
          leading: const Icon(
            Icons.bluetooth_connected_rounded,
            color: AppTheme.presentColor,
            size: 28,
          ),
          title: const Text(
            "Connected to teacher's device (nearby)",
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: AppTheme.presentColor,
            ),
          ),
          subtitle: Text(
            _detectedRssi != null
                ? 'Proximity verified (Signal: $_detectedRssi dBm)'
                : 'Proximity verified',
          ),
          trailing: IconButton(
            tooltip: 'Re-check proximity',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _startBleProximitySearch(session),
          ),
        ),
      );
    }

    return Card(
      color: AppTheme.absentColor.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: AppTheme.absentColor.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.bluetooth_disabled_rounded,
                  color: AppTheme.absentColor,
                  size: 28,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Teacher Bluetooth Not Found',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: AppTheme.absentColor,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _bleError ??
                  "Could not detect your teacher's Bluetooth nearby within 15 seconds.",
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Text(
              'Tips:\n• Turn on Bluetooth and Location services\n• Grant Bluetooth & Location permissions\n• Move closer to your teacher and retry',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => _startBleProximitySearch(session),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Retry Bluetooth Check'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScannerCard(ThemeData theme, StudentProvider student) {
    final busy = student.isSubmitting || _isQuickVerifying;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          SizedBox(
            height: 310,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MobileScanner(
                  controller: _scannerCtrl,
                  onDetect: _onQrDetected,
                  errorBuilder: (context, error) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.videocam_off_outlined,
                              size: 42,
                              color: AppTheme.absentColor,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Camera unavailable. Switch to "Enter Code" to check in manually.',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                IgnorePointer(
                  child: Center(
                    child: Container(
                      width: 210,
                      height: 210,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.9),
                          width: 3,
                        ),
                      ),
                    ),
                  ),
                ),
                if (busy)
                  Container(
                    color: Colors.black.withValues(alpha: 0.55),
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(color: Colors.white),
                          const SizedBox(height: 12),
                          Text(
                            _isQuickVerifying
                                ? 'Confirming teacher proximity...'
                                : 'Verifying token...',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: IconButton.filled(
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withValues(alpha: 0.55),
                      foregroundColor: Colors.white,
                    ),
                    icon: Icon(
                      _torchOn
                          ? Icons.flash_on_rounded
                          : Icons.flash_off_rounded,
                    ),
                    onPressed: () {
                      _scannerCtrl?.toggleTorch();
                      setState(() => _torchOn = !_torchOn);
                    },
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Text(
                    'Point your camera at the rotating QR code (updates every 10s).',
                  ),
                ),
                if (_handledScan)
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _handledScan = false;
                        _errorResult = null;
                      });
                      _scannerCtrl?.start();
                    },
                    child: const Text('Scan Again'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildManualCodeCard(
    ThemeData theme,
    StudentProvider student,
    AttendanceSession session,
  ) {
    final busy = student.isSubmitting || _isQuickVerifying;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Enter Current 6-Digit Code',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Enter the 6-digit code shown below the QR on your teacher\'s screen (rotates every 10s).',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              TextFormField(
                controller: _codeCtrl,
                keyboardType: TextInputType.number,
                maxLength: 6,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w900,
                  letterSpacing: 8,
                ),
                decoration: const InputDecoration(
                  hintText: '000000',
                  counterText: '',
                ),
                validator: (value) {
                  final v = value?.trim() ?? '';
                  if (!RegExp(r'^\d{6}$').hasMatch(v)) {
                    return 'Enter the 6-digit rotating code';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: busy
                    ? null
                    : () {
                        FocusScope.of(context).unfocus();
                        if (_formKey.currentState?.validate() ?? false) {
                          _submitAttendance(
                            sessionId: session.id,
                            token: _codeCtrl.text.trim(),
                          );
                        }
                      },
                icon: busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_circle_outline_rounded),
                label: Text(
                  _isQuickVerifying
                      ? 'Confirming Proximity...'
                      : 'Submit Attendance',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResultBanner(ThemeData theme) {
    if (_successResult != null) {
      final res = _successResult!;
      return Padding(
        key: ValueKey('success_${res.recordId}'),
        padding: const EdgeInsets.only(bottom: 16),
        child: Card(
          color: AppTheme.presentColor.withValues(alpha: 0.1),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: AppTheme.presentColor.withValues(alpha: 0.45),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                const Icon(
                  Icons.verified_rounded,
                  color: AppTheme.presentColor,
                  size: 48,
                ),
                const SizedBox(height: 10),
                Text(
                  'Attendance Recorded!',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: AppTheme.presentColor,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${res.className} (${res.subject})',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                StatusBadge(status: res.status),
                const SizedBox(height: 6),
                Text(
                  AppUtils.formatDateTime(res.markedAt),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_errorResult != null) {
      final isTokenExpired =
          _errorResult!.toLowerCase().contains('token expired') ||
              _errorResult!.toLowerCase().contains('scan again');
      return Padding(
        key: ValueKey('error_$_errorResult'),
        padding: const EdgeInsets.only(bottom: 16),
        child: Card(
          color: AppTheme.absentColor.withValues(alpha: 0.1),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: AppTheme.absentColor.withValues(alpha: 0.45),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      color: AppTheme.absentColor,
                      size: 28,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _errorResult!,
                        style: const TextStyle(
                          color: AppTheme.absentColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                if (isTokenExpired && _mode == _MarkMode.scan) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonal(
                      onPressed: () {
                        setState(() {
                          _handledScan = false;
                          _errorResult = null;
                        });
                        _scannerCtrl?.start();
                      },
                      child: const Text('Scan Fresh QR'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return const SizedBox.shrink(key: ValueKey('empty_result'));
  }
}

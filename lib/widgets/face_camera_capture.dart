import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show DeviceOrientation;
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../services/face_auth_service.dart';
import '../../services/face_embedding_service.dart';
import '../../services/session_timeout_service.dart';

/// Live front-camera capture widget that enforces active liveness challenges,
/// framing/lighting quality checks, 10-second no-face recovery tips, and
/// off-UI-thread MobileFaceNet embedding extraction.
class FaceCameraCapture extends StatefulWidget {
  const FaceCameraCapture({
    super.key,
    required this.poseSteps,
    required this.onSamplesCaptured,
    this.requireBlinkLiveness = true,
    this.silentVerificationCapture = false,
    this.isSubmitting = false,
    this.errorText,
  });

  /// Sequence of frames/poses to capture.
  final List<FacePoseStep> poseSteps;

  /// Invoked with extracted samples once all [poseSteps] are collected.
  final Future<void> Function(List<FaceSamplePayload> samples) onSamplesCaptured;

  /// When true, enforces a single `open -> closed -> open` blink check first.
  final bool requireBlinkLiveness;

  /// When true, captures frames silently without enforcing per-step pose angles.
  final bool silentVerificationCapture;

  /// Disables capture restart while parent is submitting to the backend.
  final bool isSubmitting;

  /// Optional error message displayed below the preview with a retry button.
  final String? errorText;

  @override
  State<FaceCameraCapture> createState() => FaceCameraCaptureState();
}

class FaceCameraCaptureState extends State<FaceCameraCapture> {
  final FaceEmbeddingService _faceService = FaceEmbeddingService();

  CameraController? _controller;
  CameraDescription? _camera;
  final BlinkLivenessTracker _blinkTracker = BlinkLivenessTracker();

  final List<FaceSamplePayload> _captured = [];
  bool _disposed = false;
  bool _initializing = true;
  bool _isStreaming = false;
  bool _processingFrame = false;
  bool _captureDone = false;
  bool _faceOk = false;
  bool _permissionPermanentlyDenied = false;
  bool _noFaceTimedOut = false;
  bool _blinkTimedOut = false;

  String? _initError;
  String _guidance = 'Initializing camera...';
  DateTime _lastEvalAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastCaptureAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _noFaceSince;
  DateTime? _blinkWaitingSince;
  SessionTimeoutService? _sessionTimeout;

  static const Duration _noFaceTimeout = Duration(seconds: 10);
  static const Duration _blinkTimeout = Duration(seconds: 10);

  @override
  void initState() {
    super.initState();
    try {
      _sessionTimeout = context.read<SessionTimeoutService>();
      _sessionTimeout?.registerCleanup(_disposeCameraAndModels);
    } catch (_) {}
    _initCameraAndModels();
  }

  Future<void> _initCameraAndModels() async {
    if (_disposed) return;

    setState(() {
      _initializing = true;
      _initError = null;
      _permissionPermanentlyDenied = false;
      _noFaceTimedOut = false;
      _noFaceSince = null;
      _guidance = 'Checking camera permission...';
    });

    try {
      var perm = await Permission.camera.status;
      if (!perm.isGranted) {
        perm = await Permission.camera.request();
      }

      if (!perm.isGranted) {
        if (_disposed || !mounted) return;
        setState(() {
          _initializing = false;
          _permissionPermanentlyDenied = perm.isPermanentlyDenied;
          _initError = perm.isPermanentlyDenied
              ? 'Camera permission is permanently denied. Enable Camera access in App Settings to continue.'
              : 'Camera permission is required for live face verification.';
        });
        return;
      }

      await _faceService.initialize();

      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw StateError('No camera was found on this device.');
      }
      final front = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cameras.first,
      );

      final ctrl = CameraController(
        front,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: Platform.isIOS
            ? ImageFormatGroup.bgra8888
            : ImageFormatGroup.nv21,
      );
      await ctrl.initialize();

      if (_disposed || !mounted) {
        await ctrl.dispose();
        return;
      }

      _camera = front;
      _controller = ctrl;
      await _startStreamSafely(ctrl);

      if (_disposed || !mounted) return;
      setState(() {
        _initializing = false;
        _noFaceSince = DateTime.now();
        _blinkWaitingSince = null;
        _guidance = widget.requireBlinkLiveness
            ? 'Look straight and blink once naturally'
            : (widget.poseSteps.isNotEmpty
                ? widget.poseSteps.first.prompt
                : 'Look straight');
      });
    } catch (e) {
      if (_disposed || !mounted) return;
      setState(() {
        _initializing = false;
        _initError =
            'Camera/model initialization failed: ${e.toString().replaceFirst('Bad state: ', '')}';
      });
    }
  }

  Future<void> _startStreamSafely(CameraController ctrl) async {
    if (_disposed ||
        _isStreaming ||
        !ctrl.value.isInitialized ||
        ctrl.value.isStreamingImages) {
      return;
    }
    _isStreaming = true;
    await ctrl.startImageStream(_onCameraFrame);
  }

  Future<void> _stopStreamSafely(CameraController? ctrl) async {
    if (ctrl == null) return;
    _isStreaming = false;
    try {
      if (ctrl.value.isInitialized && ctrl.value.isStreamingImages) {
        await ctrl.stopImageStream();
      }
    } catch (_) {}
  }

  bool get _livenessPassed =>
      !widget.requireBlinkLiveness || _blinkTracker.isCompleted;

  /// Resets blink tracker, timeout state, and captured embeddings to try again.
  Future<void> restartCapture() async {
    if (_disposed || !mounted) return;
    _blinkTracker.reset();
    setState(() {
      _captured.clear();
      _captureDone = false;
      _faceOk = false;
      _noFaceTimedOut = false;
      _blinkTimedOut = false;
      _noFaceSince = DateTime.now();
      _blinkWaitingSince = null;
      _guidance = widget.requireBlinkLiveness
          ? 'Look straight and blink once naturally'
          : (widget.poseSteps.isNotEmpty
              ? widget.poseSteps.first.prompt
              : 'Look straight');
    });

    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized) {
      await _initCameraAndModels();
      return;
    }
    await _startStreamSafely(ctrl);
  }

  Future<void> _onCameraFrame(CameraImage image) async {
    if (_disposed ||
        !mounted ||
        _captureDone ||
        _processingFrame ||
        widget.isSubmitting ||
        _camera == null ||
        _controller == null ||
        !_controller!.value.isInitialized) {
      return;
    }

    final now = DateTime.now();
    if (now.difference(_lastEvalAt).inMilliseconds < 150) return;

    _processingFrame = true;
    _lastEvalAt = now;

    try {
      final assessment = await _faceService.assessCameraFrame(
        image,
        _camera!,
        deviceOrientation:
            _controller?.value.deviceOrientation ?? DeviceOrientation.portraitUp,
      );
      if (_disposed || !mounted || _captureDone) return;

      if (assessment.noFaceDetected) {
        _noFaceSince ??= DateTime.now();
        _blinkWaitingSince = null;
        final timedOut =
            DateTime.now().difference(_noFaceSince!) >= _noFaceTimeout;
        setState(() {
          _faceOk = false;
          _noFaceTimedOut = timedOut;
          _guidance = assessment.guidance;
        });
        return;
      }

      _noFaceSince = null;
      if (_noFaceTimedOut) {
        setState(() => _noFaceTimedOut = false);
      }

      if (!assessment.isAcceptable || assessment.face == null) {
        _blinkWaitingSince = null;
        setState(() {
          _faceOk = false;
          _guidance = assessment.guidance;
        });
        return;
      }

      final face = assessment.face!;

      // Phase 1 (Verification only): single blink liveness (`open -> closed -> open`).
      if (!_livenessPassed) {
        final prompt = _blinkTracker.evaluate(face);
        _blinkWaitingSince ??= DateTime.now();
        final blinkTimedOut = !_blinkTracker.isCompleted &&
            DateTime.now().difference(_blinkWaitingSince!) >= _blinkTimeout;
        if (_disposed || !mounted) return;
        setState(() {
          _faceOk = true;
          _blinkTimedOut = blinkTimedOut;
          _guidance = blinkTimedOut
              ? 'Blink not detected — blink naturally once'
              : prompt;
        });
        return;
      }

      _blinkWaitingSince = null;
      if (_blinkTimedOut) {
        setState(() => _blinkTimedOut = false);
      }

      // Phase 2: Capture required frames/poses.
      final stepIndex = _captured.length;
      if (stepIndex >= widget.poseSteps.length) return;

      final step = widget.poseSteps[stepIndex];
      if (!widget.silentVerificationCapture) {
        final yaw = face.headEulerAngleY ?? 0.0;
        if (!step.matchesYaw(yaw)) {
          setState(() {
            _faceOk = false;
            _guidance = step.guidanceForYaw(yaw);
          });
          return;
        }
      }

      final minGapMs = widget.silentVerificationCapture ? 140 : 400;
      if (now.difference(_lastCaptureAt).inMilliseconds < minGapMs) {
        setState(() {
          _faceOk = true;
          _guidance = widget.silentVerificationCapture
              ? 'Verifying identity...'
              : step.prompt;
        });
        return;
      }

      setState(() {
        _faceOk = true;
        _guidance = widget.silentVerificationCapture
            ? 'Verifying identity...'
            : 'Capturing step ${stepIndex + 1} of ${widget.poseSteps.length}...';
      });

      final embedding = await _faceService.extractEmbeddingFromCameraImage(
        image,
        _camera!,
        face,
        rotationDegrees: assessment.rotationDegrees,
      );
      if (_disposed || !mounted || _captureDone) return;

      _lastCaptureAt = DateTime.now();
      _captured.add(FaceSamplePayload(pose: step, embedding: embedding));

      if (_captured.length >= widget.poseSteps.length) {
        _captureDone = true;
        setState(() {
          _guidance = widget.silentVerificationCapture
              ? 'Verifying identity...'
              : 'Saving face setup...';
        });
        await _stopStreamSafely(_controller);
        await widget.onSamplesCaptured(List.unmodifiable(_captured));
      } else {
        setState(() {
          _guidance = widget.silentVerificationCapture
              ? 'Verifying identity...'
              : widget.poseSteps[_captured.length].prompt;
        });
      }
    } catch (e) {
      if (_disposed || !mounted) return;
      setState(() {
        _faceOk = false;
        _guidance = 'Detection error: ${e.toString()}';
      });
    } finally {
      _processingFrame = false;
    }
  }

  Future<void> _disposeCameraAndModels() async {
    _disposed = true;
    final ctrl = _controller;
    _controller = null;
    await _stopStreamSafely(ctrl);
    await ctrl?.dispose();
    await _faceService.dispose();
  }

  @override
  void dispose() {
    _sessionTimeout?.unregisterCleanup(_disposeCameraAndModels);
    unawaited(_disposeCameraAndModels());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = widget.poseSteps.length;
    final currentStep =
        total == 0 ? 0 : (_captured.length + 1).clamp(1, total);
    final progress =
        total == 0 ? 0.0 : (_captured.length / total).clamp(0.0, 1.0);

    if (_initError != null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_outlined,
                size: 48,
                color: AppTheme.absentColor,
              ),
              const SizedBox(height: 12),
              Text(
                'Camera Initialization Error',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _initError!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  if (_permissionPermanentlyDenied)
                    OutlinedButton.icon(
                      onPressed: openAppSettings,
                      icon: const Icon(Icons.settings_outlined),
                      label: const Text('Open Settings'),
                    ),
                  FilledButton.icon(
                    onPressed: _initCameraAndModels,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 3 / 4,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_initializing ||
                    _controller == null ||
                    !_controller!.value.isInitialized)
                  Container(
                    color: Colors.black87,
                    child: const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  )
                else
                  FittedBox(
                    fit: BoxFit.cover,
                    child: SizedBox(
                      width: math.min(
                        _controller!.value.previewSize?.width ?? 480,
                        _controller!.value.previewSize?.height ?? 640,
                      ),
                      height: math.max(
                        _controller!.value.previewSize?.width ?? 480,
                        _controller!.value.previewSize?.height ?? 640,
                      ),
                      child: CameraPreview(_controller!),
                    ),
                  ),
                CustomPaint(
                  painter: _FaceOvalPainter(
                    borderColor: _captureDone
                        ? AppTheme.presentColor
                        : (_faceOk ? Colors.greenAccent : Colors.amberAccent),
                  ),
                ),
                Positioned(
                  top: 14,
                  left: 14,
                  right: 14,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              _livenessPassed
                                  ? Icons.verified_user_rounded
                                  : Icons.remove_red_eye_outlined,
                              size: 16,
                              color: _livenessPassed
                                  ? Colors.greenAccent
                                  : Colors.amberAccent,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              !widget.requireBlinkLiveness
                                  ? 'Step $currentStep of $total'
                                  : (_livenessPassed
                                      ? 'Verifying Face'
                                      : 'Liveness Check (Blink)'),
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _guidance,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (widget.isSubmitting)
                  Container(
                    color: Colors.black.withValues(alpha: 0.45),
                    child: const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (!widget.requireBlinkLiveness && total > 0) ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _captureDone
                    ? 'Step $total of $total'
                    : 'Step $currentStep of $total',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                '${_captured.length}/$total captured',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            minHeight: 8,
            value: _livenessPassed ? progress : 0.12,
          ),
        ),
        if ((_noFaceTimedOut || _blinkTimedOut) && widget.errorText == null) ...[
          const SizedBox(height: 14),
          Card(
            color: theme.colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _blinkTimedOut
                        ? 'Blink not detected'
                        : 'Having trouble detecting your face?',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _blinkTimedOut
                        ? '• Look straight into the front camera\n'
                            '• Keep both eyes clearly visible in good light\n'
                            '• Close both eyes briefly then open them'
                        : '• Face the front camera directly in good lighting\n'
                            '• Hold the phone 30–40 cm from your face\n'
                            '• Remove glasses or masks if your eyes are covered',
                    style: const TextStyle(fontSize: 12.5, height: 1.4),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: widget.isSubmitting ? null : restartCapture,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (widget.errorText != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.absentColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppTheme.absentColor.withValues(alpha: 0.35),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.errorText!,
                  style: const TextStyle(
                    color: AppTheme.absentColor,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: widget.isSubmitting ? null : restartCapture,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Try Again'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _FaceOvalPainter extends CustomPainter {
  const _FaceOvalPainter({required this.borderColor});

  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    final overlayPaint = Paint()..color = Colors.black.withValues(alpha: 0.36);
    final ovalRect = Rect.fromCenter(
      center: Offset(size.width / 2, size.height * 0.52),
      width: size.width * 0.68,
      height: size.height * 0.54,
    );

    final backgroundPath = Path()
      ..addRect(Offset.zero & size)
      ..addOval(ovalRect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(backgroundPath, overlayPaint);

    final borderPaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2;
    canvas.drawOval(ovalRect, borderPaint);
  }

  @override
  bool shouldRepaint(covariant _FaceOvalPainter oldDelegate) =>
      oldDelegate.borderColor != borderColor;
}

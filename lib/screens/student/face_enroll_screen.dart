import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../providers/auth_provider.dart';
import '../../services/face_auth_service.dart';
import '../../services/face_embedding_service.dart';
import '../../widgets/face_camera_capture.dart';

/// Student-only 3-step face enrollment screen shown right before verification
/// when a student taps Mark Attendance without enrolled face data yet.
class FaceEnrollScreen extends StatefulWidget {
  const FaceEnrollScreen({super.key});

  @override
  State<FaceEnrollScreen> createState() => _FaceEnrollScreenState();
}

class _FaceEnrollScreenState extends State<FaceEnrollScreen> {
  bool _consented = false;
  bool _submitting = false;
  String? _errorText;

  Future<void> _handleSamplesCaptured(List<FaceSamplePayload> samples) async {
    setState(() {
      _submitting = true;
      _errorText = null;
    });

    final auth = context.read<AuthProvider>();
    final ok = await auth.enrollStudentFaceSamples(samples);
    if (!mounted) return;

    setState(() => _submitting = false);

    if (ok) {
      AppUtils.showSnackBar(
        context,
        'Face enrolled! Continuing to verification...',
        isSuccess: true,
      );
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _errorText = auth.errorMessage ??
            'Captured face frames could not be enrolled. Please retry.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Face Verification Setup'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: _consented
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '3-Step Face Capture',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Hold steady inside the oval while we capture 3 angles: straight ahead, slightly left, and slightly right.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 16),
                        FaceCameraCapture(
                          poseSteps: FacePoseStep.values,
                          requireBlinkLiveness: false,
                          silentVerificationCapture: false,
                          isSubmitting: _submitting,
                          errorText: _errorText,
                          onSamplesCaptured: _handleSamplesCaptured,
                        ),
                      ],
                    )
                  : Card(
                      child: Padding(
                        padding: const EdgeInsets.all(22),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              width: 60,
                              height: 60,
                              decoration: BoxDecoration(
                                color: AppTheme.primaryColor
                                    .withValues(alpha: 0.12),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.face_retouching_natural_rounded,
                                color: AppTheme.primaryColor,
                                size: 32,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              'Face Verification Consent',
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Before marking attendance for the first time, we need to register your face:',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              '• Face data is converted on-device and stored strictly as numeric embeddings — never as photos.\n'
                              '• Your embeddings are used only to verify your attendance.\n'
                              '• You can permanently delete your face data anytime from your Profile.',
                              style: TextStyle(fontSize: 13.5, height: 1.5),
                            ),
                            const SizedBox(height: 20),
                            FilledButton(
                              onPressed: () =>
                                  setState(() => _consented = true),
                              child: const Text('I Agree & Continue'),
                            ),
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: () => Navigator.of(context).pop(false),
                              child: const Text('Cancel'),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

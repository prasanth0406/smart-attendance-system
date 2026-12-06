import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../providers/auth_provider.dart';
import '../../services/face_auth_service.dart';
import '../../services/face_embedding_service.dart';
import '../../services/session_timeout_service.dart';
import '../../widgets/face_camera_capture.dart';

/// Student-only 3-step face registration screen shown right after student
/// account creation or on login when face registration is not yet completed.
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
    final timeout = context.read<SessionTimeoutService>();
    final enrollFuture = auth.enrollStudentFaceSamples(samples);
    timeout.setDeferredOperation(enrollFuture);
    final ok = await enrollFuture;
    timeout.setDeferredOperation(null);
    if (!mounted) return;

    setState(() => _submitting = false);

    if (ok) {
      AppUtils.showSnackBar(
        context,
        'Face registration complete!',
        isSuccess: true,
      );
    } else {
      setState(() {
        _errorText = auth.errorMessage ??
            'Captured face frames could not be registered. Please retry.';
      });
    }
  }

  Future<void> _confirmCancelAndSignOut() async {
    if (_submitting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel Face Registration?'),
        content: const Text(
          'Your account has been created, but face registration is required before you can enter Student Home or mark attendance. You will be signed out and asked to complete your registration on your next login.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Stay'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.absentColor,
              minimumSize: const Size(96, 42),
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Sign Out'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await context.read<AuthProvider>().signOut();
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final theme = Theme.of(context);
    final fromSignUp = auth.faceRegistrationFromSignUp;
    final pageTitle =
        fromSignUp ? 'Face Registration' : 'Complete your registration';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _confirmCancelAndSignOut();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(pageTitle),
          automaticallyImplyLeading: false,
          actions: [
            TextButton(
              onPressed: _submitting ? null : _confirmCancelAndSignOut,
              child: const Text('Sign Out'),
            ),
          ],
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
                            '3-Step Face Registration',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Follow each step inside the oval: (1) look straight, (2) turn head slightly left, (3) turn head slightly right.',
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
                                fromSignUp
                                    ? 'Face Registration Consent'
                                    : 'Complete your registration',
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                fromSignUp
                                    ? 'Before entering Student Home, register your face in 3 quick steps:'
                                    : 'Face registration is required before accessing Student Home or marking attendance:',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 12),
                              const Text(
                                "Your face is stored as numeric embeddings, not photos, and is used only to verify your attendance. To request deletion of this data, contact your institution's administrator.",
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
                                onPressed: _confirmCancelAndSignOut,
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
      ),
    );
  }
}

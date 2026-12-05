import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/app_utils.dart';
import '../../providers/auth_provider.dart';

/// Masks an email address for display, e.g. `pr***06@gmail.com`.
String maskEmailAddress(String email) {
  final trimmed = email.trim();
  final atIdx = trimmed.indexOf('@');
  if (atIdx <= 0) return trimmed;
  final local = trimmed.substring(0, atIdx);
  final domain = trimmed.substring(atIdx);
  if (local.length <= 2) {
    return '${local[0]}***$domain';
  }
  return '${local.substring(0, 2)}***${local.substring(local.length - 1)}$domain';
}

/// Teacher-only 6-digit email OTP verification screen.
class OtpVerifyScreen extends StatefulWidget {
  const OtpVerifyScreen({super.key});

  @override
  State<OtpVerifyScreen> createState() => _OtpVerifyScreenState();
}

class _OtpVerifyScreenState extends State<OtpVerifyScreen> {
  static const int _otpLength = 6;

  late final List<TextEditingController> _ctrls;
  late final List<FocusNode> _focusNodes;

  Timer? _timer;
  int _expiresRemaining = 300;
  int _resendCooldown = 60;
  bool _programmaticUpdate = false;

  @override
  void initState() {
    super.initState();
    _ctrls = List.generate(_otpLength, (_) => TextEditingController());
    _focusNodes = List.generate(_otpLength, (i) {
      return FocusNode(
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.backspace &&
              _ctrls[i].text.isEmpty &&
              i > 0) {
            _ctrls[i - 1].clear();
            _focusNodes[i - 1].requestFocus();
            setState(() {});
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
      );
    });

    final challenge = context.read<AuthProvider>().pendingOtpChallenge;
    _expiresRemaining = challenge?.expiresInSeconds ?? 300;
    _resendCooldown = challenge?.resendAfterSeconds ?? 60;
    _startTimer();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNodes.first.requestFocus();
    });
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        if (_expiresRemaining > 0) _expiresRemaining--;
        if (_resendCooldown > 0) _resendCooldown--;
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final c in _ctrls) {
      c.dispose();
    }
    for (final f in _focusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  String get _currentCode => _ctrls.map((c) => c.text.trim()).join();

  void _onBoxChanged(int index, String value) {
    if (_programmaticUpdate) return;

    final digits = value.replaceAll(RegExp(r'\D'), '');
    if (digits.length > 1) {
      // Paste-friendly distribution across the 6 boxes.
      _programmaticUpdate = true;
      for (var i = 0; i < _otpLength; i++) {
        _ctrls[i].text = i < digits.length ? digits[i] : '';
      }
      _programmaticUpdate = false;
      final nextFocus = digits.length.clamp(0, _otpLength - 1);
      _focusNodes[nextFocus].requestFocus();
      setState(() {});
      if (digits.length >= _otpLength) {
        _submit();
      }
      return;
    }

    if (digits.length == 1) {
      _programmaticUpdate = true;
      _ctrls[index].text = digits;
      _ctrls[index].selection = const TextSelection.collapsed(offset: 1);
      _programmaticUpdate = false;
      if (index + 1 < _otpLength) {
        _focusNodes[index + 1].requestFocus();
      } else {
        FocusScope.of(context).unfocus();
        if (_currentCode.length == _otpLength) {
          _submit();
        }
      }
    } else if (index > 0) {
      _focusNodes[index - 1].requestFocus();
    }
    setState(() {});
  }

  Future<void> _submit() async {
    final code = _currentCode;
    if (code.length != _otpLength) {
      AppUtils.showSnackBar(
        context,
        'Enter the full 6-digit login code.',
        isError: true,
      );
      return;
    }
    if (_expiresRemaining <= 0) {
      AppUtils.showSnackBar(
        context,
        'This login code has expired. Tap Resend Code.',
        isError: true,
      );
      return;
    }

    FocusScope.of(context).unfocus();
    final auth = context.read<AuthProvider>();
    final ok = await auth.verifyTeacherOtp(code);
    if (!ok && mounted && auth.errorMessage != null) {
      AppUtils.showSnackBar(context, auth.errorMessage!, isError: true);
    }
  }

  Future<void> _resend() async {
    if (_resendCooldown > 0) return;
    final auth = context.read<AuthProvider>();
    final updated = await auth.resendTeacherOtp();
    if (!mounted) return;

    if (updated != null) {
      _programmaticUpdate = true;
      for (final c in _ctrls) {
        c.clear();
      }
      _programmaticUpdate = false;
      setState(() {
        _expiresRemaining = updated.expiresInSeconds;
        _resendCooldown = updated.resendAfterSeconds;
      });
      _focusNodes.first.requestFocus();
      AppUtils.showSnackBar(
        context,
        'A new 6-digit code was emailed to ${maskEmailAddress(updated.email)}.',
        isSuccess: true,
      );
    } else if (auth.errorMessage != null) {
      AppUtils.showSnackBar(context, auth.errorMessage!, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final challenge = auth.pendingOtpChallenge;
    final theme = Theme.of(context);
    final maskedEmail =
        challenge != null ? maskEmailAddress(challenge.email) : 'your email';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Verify Login Code'),
        leading: IconButton(
          tooltip: 'Back to Sign In',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: auth.isLoading ? null : auth.cancelOtpChallenge,
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        width: 60,
                        height: 60,
                        decoration: BoxDecoration(
                          color: AppTheme.primaryColor.withValues(alpha: 0.12),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.mark_email_read_outlined,
                          size: 30,
                          color: AppTheme.primaryColor,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Enter 6-Digit Code',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'We sent a 6-digit login code to $maskedEmail',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _expiresRemaining > 0
                            ? 'Expires in ${AppUtils.formatCountdown(Duration(seconds: _expiresRemaining))}'
                            : 'Code expired — tap Resend Code below',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: _expiresRemaining > 0
                              ? AppTheme.primaryColor
                              : AppTheme.absentColor,
                        ),
                      ),
                      if (auth.errorMessage != null) ...[
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppTheme.absentColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color:
                                  AppTheme.absentColor.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Text(
                            auth.errorMessage!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: AppTheme.absentColor,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: List.generate(_otpLength, (i) {
                          return SizedBox(
                            width: 46,
                            child: TextFormField(
                              controller: _ctrls[i],
                              focusNode: _focusNodes[i],
                              enabled: !auth.isLoading,
                              textAlign: TextAlign.center,
                              keyboardType: TextInputType.number,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                              decoration: const InputDecoration(
                                counterText: '',
                                contentPadding:
                                    EdgeInsets.symmetric(vertical: 14),
                              ),
                              onChanged: (val) => _onBoxChanged(i, val),
                            ),
                          );
                        }),
                      ),
                      const SizedBox(height: 22),
                      FilledButton(
                        onPressed: (auth.isLoading ||
                                _currentCode.length != _otpLength ||
                                _expiresRemaining <= 0)
                            ? null
                            : _submit,
                        child: auth.isLoading
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.white,
                                ),
                              )
                            : const Text('Verify & Sign In'),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: (auth.isLoading || _resendCooldown > 0)
                            ? null
                            : _resend,
                        icon: const Icon(Icons.refresh_rounded),
                        label: Text(
                          _resendCooldown > 0
                              ? 'Resend code in ${_resendCooldown}s'
                              : 'Resend Code',
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed:
                            auth.isLoading ? null : auth.cancelOtpChallenge,
                        child: const Text('Back to Sign In'),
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

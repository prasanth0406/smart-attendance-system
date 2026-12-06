import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/constants/app_config.dart';

/// Persistence abstraction for storing the session expiration deadline (epoch ms).
abstract class SessionDeadlineStore {
  Future<int?> readDeadlineMs();
  Future<void> writeDeadlineMs(int epochMs);
  Future<void> clear();
}

/// Default [SessionDeadlineStore] backed by [SharedPreferences].
class SharedPrefsSessionDeadlineStore implements SessionDeadlineStore {
  static const String _deadlineKey = 'session_timeout_deadline_ms';

  @override
  Future<int?> readDeadlineMs() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_deadlineKey);
  }

  @override
  Future<void> writeDeadlineMs(int epochMs) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_deadlineKey, epochMs);
  }

  @override
  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_deadlineKey);
  }
}

/// In-memory [SessionDeadlineStore] useful for deterministic unit tests.
class InMemorySessionDeadlineStore implements SessionDeadlineStore {
  int? _deadlineMs;

  @override
  Future<int?> readDeadlineMs() async => _deadlineMs;

  @override
  Future<void> writeDeadlineMs(int epochMs) async {
    _deadlineMs = epochMs;
  }

  @override
  Future<void> clear() async {
    _deadlineMs = null;
  }
}

/// Result of attempting to restore an existing session's timeout deadline.
enum SessionRestoreStatus {
  resumed,
  expired,
  missingDeadline,
}

/// Manages an absolute session timeout from sign-in using persistent deadline
/// storage, a 1-second periodic ticker, and [WidgetsBindingObserver] resume checks.
class SessionTimeoutService extends ChangeNotifier with WidgetsBindingObserver {
  SessionTimeoutService({
    DateTime Function()? clock,
    Duration? timeout,
    Duration? warningThreshold,
    SessionDeadlineStore? store,
    Future<void> Function()? onTimeout,
    this.observeLifecycle = true,
  })  : _clock = clock ?? DateTime.now,
        _timeout = timeout ?? AppConfig.sessionTimeout,
        _warningThreshold =
            warningThreshold ?? AppConfig.sessionWarningThreshold,
        _store = store ?? SharedPrefsSessionDeadlineStore() {
    _onTimeout = onTimeout;
    if (observeLifecycle) {
      WidgetsBinding.instance.addObserver(this);
    }
  }

  final DateTime Function() _clock;
  final Duration _timeout;
  final Duration _warningThreshold;
  final SessionDeadlineStore _store;
  final bool observeLifecycle;

  Future<void> Function()? _onTimeout;
  final Set<Future<void> Function()> _cleanupHooks = {};
  Future<void> Function()? _deferredOperation;

  Timer? _ticker;
  DateTime? _signInTime;
  DateTime? _deadline;
  Duration _remaining = Duration.zero;
  bool _isRunning = false;
  bool _handlingExpiration = false;

  DateTime? get signInTime => _signInTime;
  DateTime? get deadline => _deadline;
  Duration get remaining => _remaining;
  bool get isRunning => _isRunning;
  bool get isWarning =>
      _isRunning &&
      _remaining > Duration.zero &&
      _remaining <= _warningThreshold;

  /// Sets or replaces the callback invoked when the active session expires.
  void setOnTimeout(Future<void> Function()? callback) {
    _onTimeout = callback;
  }

  /// Registers a cleanup callback (e.g., stop BLE advertising/scan, camera, QR)
  /// to be awaited before signing out on timeout.
  void registerCleanup(Future<void> Function() cleanup) {
    _cleanupHooks.add(cleanup);
  }

  void unregisterCleanup(Future<void> Function() cleanup) {
    _cleanupHooks.remove(cleanup);
  }

  /// Registers an active critical submission future (such as in-flight face
  /// enrollment) so expiration waits for it instead of cutting off mid-request.
  void setDeferredOperation(Future<void>? operation) {
    if (operation == null) {
      _deferredOperation = null;
      return;
    }
    _deferredOperation = () async {
      try {
        await operation;
      } catch (_) {}
    };
  }

  /// Runs and clears all registered active-screen cleanup hooks safely.
  Future<void> runCleanupHooks() async {
    final hooks = List<Future<void> Function()>.from(_cleanupHooks);
    for (final hook in hooks) {
      try {
        await hook();
      } catch (_) {
        // Cleanup errors must never block forced sign-out.
      }
    }
  }

  /// Starts a fresh fixed timeout from the current moment of sign-in.
  Future<void> startSession() async {
    _ticker?.cancel();
    _ticker = null;
    _handlingExpiration = false;

    final now = _clock();
    final deadline = now.add(_timeout);
    _signInTime = now;
    _deadline = deadline;
    _remaining = _timeout;
    _isRunning = true;

    await _store.writeDeadlineMs(deadline.millisecondsSinceEpoch);
    _startTicker();
    notifyListeners();
  }

  /// Restores a previously saved deadline on app startup when a Supabase
  /// session exists. Returns [SessionRestoreStatus.resumed] only if the
  /// stored deadline is still in the future.
  Future<SessionRestoreStatus> restoreSession() async {
    _ticker?.cancel();
    _ticker = null;
    _handlingExpiration = false;

    final deadlineMs = await _store.readDeadlineMs();
    if (deadlineMs == null) {
      await _clearLocalState();
      return SessionRestoreStatus.missingDeadline;
    }

    final deadline = DateTime.fromMillisecondsSinceEpoch(deadlineMs);
    final rem = deadline.difference(_clock());
    if (rem <= Duration.zero) {
      await _clearLocalState();
      return SessionRestoreStatus.expired;
    }

    _deadline = deadline;
    _signInTime = deadline.subtract(_timeout);
    _remaining = rem;
    _isRunning = true;
    _startTicker();
    notifyListeners();
    return SessionRestoreStatus.resumed;
  }

  /// Evaluates current clock vs stored deadline immediately (called by the
  /// 1-second timer and on app resume).
  Future<bool> checkNow() async {
    if (!_isRunning || _deadline == null || _handlingExpiration) {
      return false;
    }

    final rem = _deadline!.difference(_clock());
    if (rem <= Duration.zero) {
      _remaining = Duration.zero;
      _ticker?.cancel();
      _ticker = null;
      notifyListeners();
      await _triggerExpiration();
      return true;
    }

    if (rem.inSeconds != _remaining.inSeconds || rem != _remaining) {
      _remaining = rem;
      notifyListeners();
    }
    return false;
  }

  /// Cancels any active timer and clears persisted deadline state.
  Future<void> cancel() async {
    _handlingExpiration = false;
    await _clearLocalState();
    notifyListeners();
  }

  Future<void> _clearLocalState() async {
    _ticker?.cancel();
    _ticker = null;
    _signInTime = null;
    _deadline = null;
    _remaining = Duration.zero;
    _isRunning = false;
    _deferredOperation = null;
    await _store.clear();
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(checkNow());
    });
  }

  Future<void> _triggerExpiration() async {
    if (_handlingExpiration) return;
    _handlingExpiration = true;

    try {
      final deferred = _deferredOperation;
      if (deferred != null) {
        await deferred();
      }
      await _clearLocalState();
      notifyListeners();
      await _onTimeout?.call();
    } finally {
      _handlingExpiration = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(checkNow());
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _ticker = null;
    if (observeLifecycle) {
      WidgetsBinding.instance.removeObserver(this);
    }
    _cleanupHooks.clear();
    super.dispose();
  }
}

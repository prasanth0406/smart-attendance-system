/// Global session configuration constants.
class AppConfig {
  AppConfig._();

  /// Fixed absolute session lifetime starting from sign-in (5 minutes / 300 seconds).
  static const Duration sessionTimeout = Duration(minutes: 5);

  /// Remaining duration threshold at which the countdown chip turns warning red.
  static const Duration sessionWarningThreshold = Duration(seconds: 15);
}

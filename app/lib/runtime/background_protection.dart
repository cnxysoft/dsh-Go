/// User-selectable Android WakeLock policy for local DSH background execution.
enum BackgroundWakeMode {
  /// Release WakeLock when idle so Doze works, waking via AlarmManager for scheduled tasks.
  smart('smart'),

  /// Keep a bounded WakeLock renewed continuously while DshService is running.
  alwaysOn('alwaysOn');

  const BackgroundWakeMode(this.wire);

  final String wire;

  static BackgroundWakeMode parse(Object? wire) => wire == alwaysOn.wire ? alwaysOn : smart;
}

/// User-selectable foreground window keep-screen-on policy for MainActivity.
enum ForegroundKeepScreenMode {
  off('off'),
  charging('charging'),
  always('always');

  const ForegroundKeepScreenMode(this.wire);

  final String wire;

  static ForegroundKeepScreenMode parse(Object? wire) => switch (wire) {
    'charging' => charging,
    'always' => always,
    _ => off,
  };
}

/// Native preferences and actual grants are deliberately separate.
class BackgroundProtection {
  const BackgroundProtection({
    required this.supported,
    this.audioEnabled = false,
    this.locationEnabled = false,
    this.audioActive = false,
    this.locationActive = false,
    this.locationAuthorization,
    this.taskEnabled = false,
    this.taskActive = false,
    this.permissionStatus,
    this.error,
    this.actionRequired,
    this.cleanupPending = false,
    this.wakeMode = BackgroundWakeMode.smart,
    this.keepScreenMode = ForegroundKeepScreenMode.off,
    this.keepScreenOnlyWhenRunning = true,
    this.keepScreenDimWhenIdle = false,
    this.wakeLockHeld = false,
    this.exactAlarmGranted = true,
    this.nextWakeAtMs,
  });

  static BackgroundProtection? fromMap(Map<Object?, Object?>? map) => map == null
      ? null
      : BackgroundProtection(
          supported: map['supported'] == true,
          audioEnabled: map['audioEnabled'] == true,
          locationEnabled: map['locationEnabled'] == true,
          audioActive: map['audioActive'] == true,
          locationActive: map['locationActive'] == true,
          locationAuthorization: map['locationAuthorization'] as String?,
          taskEnabled: map['taskEnabled'] == true,
          taskActive: map['taskActive'] == true,
          permissionStatus: map['permissionStatus'] as String?,
          error: map['error'] as String?,
          actionRequired: map['actionRequired'] as String?,
          cleanupPending: map['cleanupPending'] == true,
          wakeMode: BackgroundWakeMode.parse(map['wakeMode']),
          keepScreenMode: ForegroundKeepScreenMode.parse(map['keepScreenMode']),
          keepScreenOnlyWhenRunning: map['keepScreenOnlyWhenRunning'] != false,
          keepScreenDimWhenIdle: map['keepScreenDimWhenIdle'] == true,
          wakeLockHeld: map['wakeLockHeld'] == true,
          exactAlarmGranted: map['exactAlarmGranted'] != false,
          nextWakeAtMs: (map['nextWakeAtMs'] as num?)?.toInt(),
        );

  final bool supported;
  final bool audioEnabled;
  final bool locationEnabled;
  final bool audioActive;
  final bool locationActive;
  final String? locationAuthorization;
  final bool taskEnabled;
  final bool taskActive;
  final String? permissionStatus;
  final String? error;
  final String? actionRequired;
  final bool cleanupPending;
  final BackgroundWakeMode wakeMode;
  final ForegroundKeepScreenMode keepScreenMode;
  final bool keepScreenOnlyWhenRunning;
  final bool keepScreenDimWhenIdle;
  final bool wakeLockHeld;
  final bool exactAlarmGranted;
  final int? nextWakeAtMs;

  bool get hasError => error != null && error!.isNotEmpty;
}

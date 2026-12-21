import 'package:flutter/services.dart';

Map<Object?, Object?> _map(Object? value) => value is Map ? value.cast<Object?, Object?>() : const {};

String? _code(Object? value) =>
    value is String && RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,63}$').hasMatch(value) ? value : null;

int? _nonNegativeInt(Object? value) => value is int && value >= 0 ? value : null;

enum AndroidShellBackend {
  shizuku,
  adb,
  root;

  static AndroidShellBackend? parse(Object? value) => switch (value) {
    'shizuku' => shizuku,
    'adb' => adb,
    'root' => root,
    _ => null,
  };
}

enum AndroidShellApprovalMode {
  every,
  turn,
  temporary,
  always;

  static AndroidShellApprovalMode parse(Object? value) => switch (value) {
    'turn' => turn,
    'temporary' => temporary,
    'always' => always,
    _ => every,
  };
}

class AndroidShellShizukuStatus {
  const AndroidShellShizukuStatus({this.installed = false, this.running = false, this.granted = false});

  factory AndroidShellShizukuStatus.fromMap(Map<Object?, Object?> value) => AndroidShellShizukuStatus(
    installed: value['installed'] == true,
    running: value['running'] == true,
    granted: value['granted'] == true,
  );

  final bool installed;
  final bool running;
  final bool granted;
}

class AndroidShellAdbStatus {
  const AndroidShellAdbStatus({this.paired = false, this.connected = false});

  factory AndroidShellAdbStatus.fromMap(Map<Object?, Object?> value) =>
      AndroidShellAdbStatus(paired: value['paired'] == true, connected: value['connected'] == true);

  final bool paired;
  final bool connected;
}

/// Older native builds send no `root`: unavailable.
class AndroidShellRootStatus {
  const AndroidShellRootStatus({this.available = false, this.connected = false, this.starting = false});

  factory AndroidShellRootStatus.fromMap(Map<Object?, Object?> value) => AndroidShellRootStatus(
    available: value['available'] == true,
    connected: value['connected'] == true,
    starting: value['starting'] == true,
  );

  final bool available;
  final bool connected;
  final bool starting;
}

/// Independent of the screen-control/background-display status and permissions.
class AndroidShellStatus {
  const AndroidShellStatus({
    this.supported = false,
    this.restoreOnOpen = false,
    this.enabled = false,
    this.backend = AndroidShellBackend.shizuku,
    this.ready = false,
    this.uid,
    this.reasonCode,
    this.allowWhenLocked = false,
    this.approvalMode = AndroidShellApprovalMode.every,
    this.approvalExpiresInMs,
    this.approvalUntilRestart = false,
    this.shizuku = const AndroidShellShizukuStatus(),
    this.adb = const AndroidShellAdbStatus(),
    this.root = const AndroidShellRootStatus(),
    this.limits = const {},
  });

  const AndroidShellStatus.unavailable(String code) : this(reasonCode: code);

  factory AndroidShellStatus.fromMap(Map<Object?, Object?> value) {
    if (value['v'] != 1 || value['v'] is! int) {
      return const AndroidShellStatus.unavailable('protocolMismatch');
    }
    final backend = AndroidShellBackend.parse(value['backend']);
    if (backend == null || value['enabled'] is! bool || value['ready'] is! bool) {
      return const AndroidShellStatus.unavailable('invalidResponse');
    }
    final uid = _nonNegativeInt(value['uid']);
    if (backend == AndroidShellBackend.root && value['ready'] == true && uid != 0) {
      return const AndroidShellStatus.unavailable('invalidResponse');
    }
    final limits = _map(value['limits']);
    final approvalMode = AndroidShellApprovalMode.parse(value['approvalMode']);
    final approvalUntilRestart = approvalMode == AndroidShellApprovalMode.temporary && value['approvalUntilRestart'] == true;
    final approvalExpiresInMs = approvalMode == AndroidShellApprovalMode.temporary && !approvalUntilRestart
        ? _nonNegativeInt(value['approvalExpiresInMs'])
        : null;
    return AndroidShellStatus(
      supported: true,
      restoreOnOpen: value['restoreOnOpen'] == true,
      enabled: value['enabled'] == true,
      backend: backend,
      ready: value['ready'] == true,
      uid: uid,
      reasonCode: _code(value['reasonCode']),
      allowWhenLocked: value['allowWhenLocked'] == true,
      approvalMode: approvalMode,
      approvalExpiresInMs: approvalExpiresInMs,
      approvalUntilRestart: approvalUntilRestart,
      shizuku: AndroidShellShizukuStatus.fromMap(_map(value['shizuku'])),
      adb: AndroidShellAdbStatus.fromMap(_map(value['adb'])),
      root: AndroidShellRootStatus.fromMap(_map(value['root'])),
      limits: Map.unmodifiable({
        for (final key in const ['defaultTimeoutMs', 'maxTimeoutMs', 'maxOutputBytes', 'maxCommandBytes'])
          key: ?_nonNegativeInt(limits[key]),
      }),
    );
  }

  final bool supported;
  final bool restoreOnOpen;
  final bool enabled;
  final AndroidShellBackend backend;
  final bool ready;
  final int? uid;
  final String? reasonCode;
  final bool allowWhenLocked;
  final AndroidShellApprovalMode approvalMode;
  final int? approvalExpiresInMs;
  final bool approvalUntilRestart;
  final AndroidShellShizukuStatus shizuku;
  final AndroidShellAdbStatus adb;
  final AndroidShellRootStatus root;
  final Map<String, int> limits;
}

class AndroidShellResult {
  const AndroidShellResult(this.ok, {this.errorCode});

  factory AndroidShellResult.fromMap(Map<Object?, Object?> value) {
    if (value['ok'] == true) return const AndroidShellResult(true);
    return AndroidShellResult(false, errorCode: _code(value['errorCode']) ?? 'invalidResponse');
  }

  final bool ok;
  final String? errorCode;
}

/// Setup only: opening/refreshing never authorizes, connects or runs a command.
/// Native reason/exception messages are deliberately not surfaced: they may
/// contain pairing input. The UI localizes stable error codes instead.
class AndroidShellChannel {
  const AndroidShellChannel();

  static const _channel = MethodChannel('dsh/phone');
  static const commandByteOptions = [2048, 8192, 32768, 65536];
  static const maxTimeoutMsOptions = [60000, 120000, 300000, 600000];
  static const maxOutputByteOptions = [65536, 131072, 262144, 524288];

  Future<bool> recordLocalComposerPrompt(String sessionId, String requestId) async {
    try {
      return await _channel.invokeMethod<bool>('recordLocalComposerPrompt', {
            'sessionId': sessionId,
            'requestId': requestId,
          }) ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<AndroidShellStatus> status() async {
    try {
      final value = await _channel.invokeMethod<Object?>('androidShellStatus');
      if (value is! Map) return const AndroidShellStatus.unavailable('invalidResponse');
      return AndroidShellStatus.fromMap(value.cast<Object?, Object?>());
    } on MissingPluginException {
      return const AndroidShellStatus.unavailable('nativeUnavailable');
    } on PlatformException catch (error) {
      return AndroidShellStatus.unavailable(_code(error.code) ?? 'invalidResponse');
    }
  }

  Future<AndroidShellResult> configure({required bool enabled, required AndroidShellBackend backend}) =>
      _result('configureAndroidShell', {'enabled': enabled, 'backend': backend.name});

  Future<AndroidShellResult> setRestoreOnOpen(bool enabled) =>
      _result('androidShellRestoreOnOpen', {'enabled': enabled});

  Future<AndroidShellResult> setApproval(AndroidShellApprovalMode mode, {int? durationMs}) {
    if (mode != AndroidShellApprovalMode.temporary && durationMs != null) {
      return Future.value(const AndroidShellResult(false, errorCode: 'invalidArguments'));
    }
    if (durationMs != null && (durationMs < 60000 || durationMs > 86400000)) {
      return Future.value(const AndroidShellResult(false, errorCode: 'invalidArguments'));
    }
    return _result('androidShellSetApproval', {'mode': mode.name, 'durationMs': ?durationMs});
  }

  Future<AndroidShellResult> setLimits({
    int? maxCommandBytes,
    int? maxTimeoutMs,
    int? maxOutputBytes,
    bool? allowWhenLocked,
  }) {
    if (maxCommandBytes == null && maxTimeoutMs == null && maxOutputBytes == null && allowWhenLocked == null) {
      return Future.value(const AndroidShellResult(false, errorCode: 'invalidArguments'));
    }
    if (maxCommandBytes != null && !commandByteOptions.contains(maxCommandBytes)) {
      return Future.value(const AndroidShellResult(false, errorCode: 'invalidArguments'));
    }
    if (maxTimeoutMs != null && !maxTimeoutMsOptions.contains(maxTimeoutMs)) {
      return Future.value(const AndroidShellResult(false, errorCode: 'invalidArguments'));
    }
    if (maxOutputBytes != null && !maxOutputByteOptions.contains(maxOutputBytes)) {
      return Future.value(const AndroidShellResult(false, errorCode: 'invalidArguments'));
    }
    return _result('androidShellSetLimits', {
      'maxCommandBytes': ?maxCommandBytes,
      'maxTimeoutMs': ?maxTimeoutMs,
      'maxOutputBytes': ?maxOutputBytes,
      'allowWhenLocked': ?allowWhenLocked,
    });
  }

  Future<bool> requestPermission() => _bool('androidShellRequestPermission');

  Future<AndroidShellResult> startPairing() => _result('androidShellStartPairing');

  Future<AndroidShellResult> pair(String code, {int? port}) {
    if (code.length != 6 || !RegExp(r'^[0-9]{6}$').hasMatch(code) || !_validPort(port)) {
      return Future.value(const AndroidShellResult(false, errorCode: 'invalidArguments'));
    }
    return _result('androidShellPair', {'code': code, 'port': ?port});
  }

  Future<AndroidShellResult> connect({int? port}) {
    if (!_validPort(port)) return Future.value(const AndroidShellResult(false, errorCode: 'invalidArguments'));
    return _result('androidShellConnect', {'port': ?port});
  }

  Future<bool> stop() => _bool('androidShellStop');

  bool _validPort(int? port) => port == null || (port >= 1 && port <= 65535);

  Future<AndroidShellResult> _result(String method, [Map<String, Object?>? arguments]) async {
    try {
      final value = await _channel.invokeMethod<Object?>(method, arguments);
      return AndroidShellResult.fromMap(_map(value));
    } on MissingPluginException {
      return const AndroidShellResult(false, errorCode: 'nativeUnavailable');
    } on PlatformException catch (error) {
      return AndroidShellResult(false, errorCode: _code(error.code) ?? 'invalidResponse');
    }
  }

  Future<bool> _bool(String method) async {
    try {
      return await _channel.invokeMethod<Object?>(method) == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

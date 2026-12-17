import 'dart:io';

/// Availability of Desktop ADB and scrcpy CLI tools for Android control.
class AdbToolchainStatus {
  const AdbToolchainStatus({
    required this.adbAvailable,
    required this.scrcpyAvailable,
  });

  final bool adbAvailable;
  final bool scrcpyAvailable;

  static const AdbToolchainStatus unknown = AdbToolchainStatus(
    adbAvailable: false,
    scrcpyAvailable: false,
  );
}

/// Device entry parsed from `adb devices -l`.
class AdbDeviceInfo {
  const AdbDeviceInfo({
    required this.serial,
    required this.state,
    this.model,
  });

  final String serial;
  final String state;
  final String? model;
}

typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Desktop bridge to `adb` and `scrcpy` for low-latency Android mirroring & input.
class AdbBridge {
  AdbBridge({ProcessRunner? processRunner})
      : _runProcess = processRunner ?? Process.run;

  final ProcessRunner _runProcess;

  Future<AdbToolchainStatus> checkToolchain() async {
    final adbOk = await _commandExists('adb', ['version']);
    final scrcpyOk = await _commandExists('scrcpy', ['--version']);
    return AdbToolchainStatus(
      adbAvailable: adbOk,
      scrcpyAvailable: scrcpyOk,
    );
  }

  Future<List<AdbDeviceInfo>> listDevices() async {
    try {
      final result = await _runProcess('adb', ['devices', '-l']);
      if (result.exitCode != 0) return const [];
      return parseDevicesOutput(result.stdout.toString());
    } on ProcessException {
      return const [];
    }
  }

  Future<(bool ok, String message)> connectWireless(
    String host, {
    int port = 5555,
  }) async {
    try {
      final result = await _runProcess('adb', ['connect', '$host:$port']);
      final output = result.stdout.toString().trim();
      final err = result.stderr.toString().trim();
      final combined = output.isNotEmpty ? output : err;
      final ok = result.exitCode == 0 &&
          (combined.contains('connected') ||
              combined.contains('already connected'));
      return (ok, combined.isEmpty ? 'adb exited ${result.exitCode}' : combined);
    } on ProcessException catch (e) {
      return (false, 'adb not available: ${e.message}');
    }
  }

  Future<(bool ok, String message)> launchScrcpy({
    String? serial,
    int maxFps = 60,
    int bitRateMbps = 8,
  }) async {
    final args = <String>[
      if (serial != null && serial.isNotEmpty) ...['-s', serial],
      '--max-fps=$maxFps',
      '--video-bit-rate=${bitRateMbps}M',
    ];
    try {
      await Process.start('scrcpy', args, mode: ProcessStartMode.detached);
      return (true, 'scrcpy launched');
    } on ProcessException catch (e) {
      return (false, 'scrcpy not available: ${e.message}');
    }
  }

  static List<AdbDeviceInfo> parseDevicesOutput(String stdout) {
    final devices = <AdbDeviceInfo>[];
    for (final rawLine in stdout.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('List of devices')) continue;
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2) continue;

      String? model;
      for (final token in parts.skip(2)) {
        if (token.startsWith('model:')) {
          model = token.substring('model:'.length);
        }
      }
      devices.add(
        AdbDeviceInfo(serial: parts[0], state: parts[1], model: model),
      );
    }
    return devices;
  }

  Future<bool> _commandExists(String exe, List<String> args) async {
    try {
      final res = await _runProcess(exe, args);
      return res.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }
}

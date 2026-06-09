import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../protocol.dart';

class DesktopAgentController extends ChangeNotifier {
  Process? _process;
  final List<String> _logs = [];
  List<String> _ipAddresses = const [];
  String _status = 'Stopped';

  bool get isRunning => _process != null;

  List<String> get logs => List.unmodifiable(_logs);

  List<String> get ipAddresses => _ipAddresses;

  String get status => _status;

  Future<void> refreshIpAddresses() async {
    final addresses = <String>[];

    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          if (_isUsablePrivateIpv4(address.address)) {
            addresses.add(address.address);
          }
        }
      }
    } on SocketException {
      // Keep the UI usable even if network enumeration fails.
    }

    if (Platform.isWindows) {
      addresses.addAll(await _windowsIpconfigAddresses());
    }

    _ipAddresses = _dedupe(addresses);
    notifyListeners();
  }

  Future<void> start({String name = 'WiFi KVM Desktop'}) async {
    if (_process != null) {
      return;
    }

    await refreshIpAddresses();
    if (!await _isAgentPortAvailable()) {
      _setStatus('Port $defaultWebSocketPort in use');
      _appendLog(
        'Port $defaultWebSocketPort is already in use. Stop the existing '
        'WiFi KVM desktop agent, then press Start again.',
      );
      return;
    }

    final script = _findAgentScript();
    if (script == null) {
      _setStatus('Agent script not found');
      _appendLog('Could not find desktop/server.py near this app.');
      return;
    }

    _setStatus('Starting');
    _appendLog('Starting ${script.path}');

    final attempts = <_ProcessAttempt>[
      _ProcessAttempt('python', ['-u', script.path, '--name', name]),
      _ProcessAttempt('py', ['-3', '-u', script.path, '--name', name]),
    ];

    for (final attempt in attempts) {
      try {
        _process = await Process.start(
          attempt.command,
          attempt.arguments,
          workingDirectory: script.parent.parent.path,
          environment: const {'PYTHONUNBUFFERED': '1'},
          includeParentEnvironment: true,
          runInShell: true,
        );
        _setStatus('Running');
        _appendLog('Agent started with ${attempt.command}');
        _attachProcess(_process!);
        notifyListeners();
        return;
      } on Object catch (error) {
        _appendLog('${attempt.command} failed: $error');
      }
    }

    _process = null;
    _setStatus('Failed to start');
  }

  Future<void> stop() async {
    final process = _process;
    if (process == null) {
      return;
    }

    _appendLog('Stopping agent');
    process.kill();
    _process = null;
    _setStatus('Stopped');
  }

  @override
  void dispose() {
    unawaited(stop());
    super.dispose();
  }

  void _attachProcess(Process process) {
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLogLine);
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) => _handleLogLine(line, error: true));
    unawaited(
      process.exitCode.then((code) {
        if (_process == process) {
          _process = null;
        }
        _setStatus('Stopped');
        _appendLog('Agent exited with code $code');
      }),
    );
  }

  void _handleLogLine(String line, {bool error = false}) {
    if (line.trim().isEmpty) {
      return;
    }

    if (line.contains('Paired with')) {
      _setStatus('Paired');
    } else if (line.contains('ENTER_PHONE')) {
      _setStatus('Controlling phone');
    } else if (line.contains('LEAVE_PHONE')) {
      _setStatus('Paired');
    } else if (line.contains('Could not start WiFi KVM server')) {
      _setStatus('Port $defaultWebSocketPort in use');
    } else if (line.contains('Android connected')) {
      _setStatus('Phone connected');
    } else if (line.contains('Android disconnected')) {
      _setStatus(isRunning ? 'Running' : 'Stopped');
    }

    _appendLog(error ? 'ERROR: $line' : line);
  }

  void _setStatus(String value) {
    _status = value;
    notifyListeners();
  }

  void _appendLog(String line) {
    final timestamp = DateTime.now().toIso8601String().substring(11, 19);
    _logs.add('[$timestamp] $line');
    if (_logs.length > 240) {
      _logs.removeRange(0, _logs.length - 240);
    }
    notifyListeners();
  }

  File? _findAgentScript() {
    final exeDir = File(Platform.resolvedExecutable).parent;
    final directCandidates = <File>[
      File(_join(Directory.current.path, 'desktop', 'server.py')),
      File(
        _join(exeDir.path, 'data', 'flutter_assets', 'desktop', 'server.py'),
      ),
      File(_join(exeDir.path, 'flutter_assets', 'desktop', 'server.py')),
    ];

    for (final candidate in directCandidates) {
      if (candidate.existsSync()) {
        return candidate;
      }
    }

    final starts = <Directory>[Directory.current, exeDir];

    for (final start in starts) {
      Directory current = start;
      for (var depth = 0; depth < 8; depth++) {
        final candidate = File(_join(current.path, 'desktop', 'server.py'));
        if (candidate.existsSync()) {
          return candidate;
        }
        final parent = current.parent;
        if (parent.path == current.path) {
          break;
        }
        current = parent;
      }
    }

    return null;
  }

  Future<bool> _isAgentPortAvailable() async {
    ServerSocket? socket;
    try {
      socket = await ServerSocket.bind(
        InternetAddress.anyIPv4,
        defaultWebSocketPort,
        shared: false,
      );
      return true;
    } on SocketException {
      return false;
    } finally {
      await socket?.close();
    }
  }

  String _join(
    String first,
    String second, [
    String? third,
    String? fourth,
    String? fifth,
  ]) {
    final parts = [first, second, ?third, ?fourth, ?fifth];
    return parts.join(Platform.pathSeparator);
  }

  Future<List<String>> _windowsIpconfigAddresses() async {
    try {
      final result = await Process.run('ipconfig', const []);
      final output = '${result.stdout}\n${result.stderr}';
      final matches = RegExp(
        r'IPv4 Address[.\s]*:\s*([0-9.]+)',
      ).allMatches(output);
      return [for (final match in matches) match.group(1)!];
    } on Object {
      return const [];
    }
  }

  List<String> _dedupe(List<String> addresses) {
    final seen = <String>{};
    final unique = <String>[];
    for (final address in addresses) {
      if (seen.add(address) && _isUsablePrivateIpv4(address)) {
        unique.add(address);
      }
    }
    return unique;
  }

  bool _isUsablePrivateIpv4(String address) {
    if (address.startsWith('127.') ||
        address.startsWith('169.254.') ||
        address.startsWith('0.')) {
      return false;
    }

    final parts = address.split('.');
    if (parts.length != 4) {
      return false;
    }

    final first = int.tryParse(parts[0]);
    final second = int.tryParse(parts[1]);
    if (first == null || second == null) {
      return false;
    }

    return first == 10 ||
        (first == 172 && second >= 16 && second <= 31) ||
        (first == 192 && second == 168);
  }
}

class _ProcessAttempt {
  const _ProcessAttempt(this.command, this.arguments);

  final String command;
  final List<String> arguments;
}

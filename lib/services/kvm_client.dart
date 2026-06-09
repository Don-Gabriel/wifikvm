import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models.dart';
import '../protocol.dart';
import 'accessibility_bridge.dart';

typedef PairRequestHandler = Future<bool> Function(PairRequest request);
typedef CursorChanged = void Function(CursorPosition position, bool visible);
typedef PhaseChanged = void Function(KvmConnectionPhase phase, String detail);

class KvmClient {
  KvmClient({
    required this.accessibilityBridge,
    required this.onPairRequest,
    required this.onCursorChanged,
    required this.onPhaseChanged,
  });

  final AccessibilityBridge accessibilityBridge;
  final PairRequestHandler onPairRequest;
  final CursorChanged onCursorChanged;
  final PhaseChanged onPhaseChanged;

  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _subscription;
  CursorPosition _cursor = const CursorPosition(x: 0, y: 0);
  bool _cursorVisible = false;
  String? _lastHost;
  int? _lastPort;
  AndroidDeviceInfo? _lastDeviceInfo;
  AndroidScreenMetrics? _lastScreenMetrics;
  Timer? _reconnectTimer;
  bool _manualDisconnect = false;
  int _reconnectAttempt = 0;

  bool get isConnected => _channel != null;

  Future<void> connect({
    required String host,
    required int port,
    required AndroidDeviceInfo deviceInfo,
    required AndroidScreenMetrics screenMetrics,
    bool automatic = false,
  }) async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _lastHost = host;
    _lastPort = port;
    _lastDeviceInfo = deviceInfo;
    _lastScreenMetrics = screenMetrics;
    _manualDisconnect = false;

    await disconnect();
    _manualDisconnect = false;
    onPhaseChanged(
      KvmConnectionPhase.connecting,
      automatic ? 'Reconnecting to $host:$port' : 'Connecting to $host:$port',
    );

    final uri = Uri.parse('ws://$host:$port');
    final channel = WebSocketChannel.connect(uri);
    _channel = channel;

    _subscription = channel.stream.listen(
      _handleRawMessage,
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('WiFi KVM websocket error: $error');
        onPhaseChanged(KvmConnectionPhase.error, 'Connection error');
        _scheduleReconnect();
      },
      onDone: () {
        _channel = null;
        onPhaseChanged(KvmConnectionPhase.disconnected, 'Disconnected');
        unawaited(_setCursorVisibility(false));
        _scheduleReconnect();
      },
      cancelOnError: true,
    );

    _send(helloMessage(deviceInfo: deviceInfo, screenMetrics: screenMetrics));
    _reconnectAttempt = 0;
  }

  Future<void> disconnect() async {
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _subscription?.cancel();
    _subscription = null;
    await _channel?.sink.close();
    _channel = null;
    await _setCursorVisibility(false);
    onPhaseChanged(KvmConnectionPhase.disconnected, 'Disconnected');
  }

  void dispose() {
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    unawaited(disconnect());
  }

  void sendPairResponse({required bool accepted, bool rememberDevice = true}) {
    _send(
      pairResponseMessage(accepted: accepted, rememberDevice: rememberDevice),
    );
  }

  Future<void> _handleRawMessage(Object? raw) async {
    final message = decodeProtocolMessage(raw);
    if (message == null) {
      return;
    }

    switch (readString(message, 'type')) {
      case 'pair_request':
        await _handlePairRequest(message);
      case 'pair_trusted':
      case 'pair_accepted':
      case 'ready':
        onPhaseChanged(KvmConnectionPhase.paired, 'Paired');
      case 'enter':
        await _setCursorVisibility(true);
      case 'leave':
        await _setCursorVisibility(false);
      case 'move':
        await _handleMove(message);
      case 'click':
        await accessibilityBridge.tap(_cursor);
      case 'double_click':
        await accessibilityBridge.doubleTap(_cursor);
      case 'long_press':
        await accessibilityBridge.longPress(
          _cursor,
          readInt(message, 'duration', 650),
        );
      case 'drag':
        final points = _readPoints(message['points']);
        if (points.length >= 2) {
          _cursor = points.last;
          onCursorChanged(_cursor, _cursorVisible);
          await accessibilityBridge.drag(
            points: points,
            durationMs: readInt(message, 'duration', 320),
            holdMs: readInt(message, 'hold', 60),
          );
        }
      case 'scroll':
        await accessibilityBridge.scroll(
          position: _cursor,
          delta: readDouble(message, 'delta'),
        );
      case 'text':
        final value = readString(message, 'value');
        if (value.isNotEmpty) {
          await accessibilityBridge.inputText(value);
        }
      case 'key':
        final value = readString(message, 'value');
        if (value.isNotEmpty) {
          await accessibilityBridge.performKey(value);
        }
      case 'ping':
        _send({'type': 'pong'});
    }
  }

  Future<void> _handlePairRequest(Map<String, Object?> message) async {
    onPhaseChanged(KvmConnectionPhase.awaitingPairing, 'Awaiting pairing');
    final accepted = await onPairRequest(
      PairRequest(
        desktopName: readString(message, 'desktopName', 'Desktop'),
        desktopId: readString(message, 'desktopId', 'desktop'),
      ),
    );
    sendPairResponse(accepted: accepted);
    onPhaseChanged(
      accepted ? KvmConnectionPhase.paired : KvmConnectionPhase.disconnected,
      accepted ? 'Paired' : 'Pairing rejected',
    );
  }

  Future<void> _handleMove(Map<String, Object?> message) async {
    _cursor = CursorPosition(
      x: readDouble(message, 'x', _cursor.x),
      y: readDouble(message, 'y', _cursor.y),
    );
    onCursorChanged(_cursor, _cursorVisible);
    await accessibilityBridge.moveCursor(_cursor);
  }

  Future<void> _setCursorVisibility(bool visible) async {
    _cursorVisible = visible;
    onCursorChanged(_cursor, visible);
    if (visible) {
      await accessibilityBridge.showCursor();
    } else {
      await accessibilityBridge.hideCursor();
    }
  }

  List<CursorPosition> _readPoints(Object? raw) {
    if (raw is! List<Object?>) {
      return const [];
    }

    return [
      for (final item in raw)
        if (item is Map<Object?, Object?>)
          CursorPosition(
            x: _readPointDouble(item['x']),
            y: _readPointDouble(item['y']),
          )
        else if (item is List<Object?> && item.length >= 2)
          CursorPosition(
            x: _readPointDouble(item[0]),
            y: _readPointDouble(item[1]),
          ),
    ];
  }

  double _readPointDouble(Object? value) {
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value) ?? 0;
    }
    return 0;
  }

  void _send(Map<String, Object?> message) {
    final channel = _channel;
    if (channel == null) {
      return;
    }

    channel.sink.add(encodeProtocolMessage(message));
  }

  void _scheduleReconnect() {
    if (_manualDisconnect || _reconnectTimer != null) {
      return;
    }

    final host = _lastHost;
    final port = _lastPort;
    final deviceInfo = _lastDeviceInfo;
    final screenMetrics = _lastScreenMetrics;
    if (host == null ||
        port == null ||
        deviceInfo == null ||
        screenMetrics == null) {
      return;
    }

    _reconnectAttempt = _reconnectAttempt >= 5 ? 5 : _reconnectAttempt + 1;
    final delaySeconds = _reconnectAttempt > 3 ? 3 : _reconnectAttempt;
    final delay = Duration(seconds: delaySeconds);
    onPhaseChanged(
      KvmConnectionPhase.connecting,
      'Connection lost, retrying in ${delay.inSeconds}s',
    );
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(
        connect(
          host: host,
          port: port,
          deviceInfo: deviceInfo,
          screenMetrics: screenMetrics,
          automatic: true,
        ),
      );
    });
  }
}

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models.dart';

class AccessibilityBridge {
  static const MethodChannel _channel = MethodChannel('wifikvm/accessibility');

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<AndroidDeviceInfo> getDeviceInfo() async {
    if (!_isAndroid) {
      return const AndroidDeviceInfo(
        deviceId: 'debug-device',
        deviceName: 'Android device',
      );
    }

    final response = await _invokeMap('getDeviceInfo');
    return AndroidDeviceInfo(
      deviceId: response['deviceId']?.toString() ?? 'android-device',
      deviceName: response['deviceName']?.toString() ?? 'Android device',
    );
  }

  Future<AndroidScreenMetrics> getScreenMetrics() async {
    if (!_isAndroid) {
      return const AndroidScreenMetrics(width: 360, height: 760, pixelRatio: 1);
    }

    final response = await _invokeMap('getScreenMetrics');
    return AndroidScreenMetrics(
      width: _readDouble(response['width'], 360),
      height: _readDouble(response['height'], 760),
      pixelRatio: _readDouble(response['pixelRatio'], 1),
    );
  }

  Future<bool> isAccessibilityEnabled() async {
    if (!_isAndroid) {
      return false;
    }

    return _invokeBool('isAccessibilityEnabled');
  }

  Future<void> openAccessibilitySettings() async {
    if (!_isAndroid) {
      return;
    }

    await _invoke('openAccessibilitySettings');
  }

  Future<void> goHome() => _invoke('goHome');

  Future<void> showCursor() => _invoke('showCursor');

  Future<void> hideCursor() => _invoke('hideCursor');

  Future<void> moveCursor(CursorPosition position) {
    return _invoke('moveCursor', {'x': position.x, 'y': position.y});
  }

  Future<void> tap(CursorPosition position) {
    return _invoke('tap', {'x': position.x, 'y': position.y});
  }

  Future<void> doubleTap(CursorPosition position) {
    return _invoke('doubleTap', {'x': position.x, 'y': position.y});
  }

  Future<void> longPress(CursorPosition position, int durationMs) {
    return _invoke('longPress', {
      'x': position.x,
      'y': position.y,
      'durationMs': durationMs,
    });
  }

  Future<void> drag({
    required List<CursorPosition> points,
    required int durationMs,
    required int holdMs,
  }) {
    return _invoke('drag', {
      'points': [
        for (final point in points) {'x': point.x, 'y': point.y},
      ],
      'durationMs': durationMs,
      'holdMs': holdMs,
    });
  }

  Future<void> scroll({
    required CursorPosition position,
    required double delta,
  }) {
    return _invoke('scroll', {
      'x': position.x,
      'y': position.y,
      'delta': delta,
    });
  }

  Future<void> inputText(String value) {
    return _invoke('inputText', {'value': value});
  }

  Future<void> performKey(String value) {
    return _invoke('performKey', {'value': value});
  }

  Future<void> _invoke(String method, [Map<String, Object?>? arguments]) async {
    if (!_isAndroid) {
      return;
    }

    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  Future<bool> _invokeBool(String method) async {
    try {
      return await _channel.invokeMethod<bool>(method) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<Map<Object?, Object?>> _invokeMap(String method) async {
    try {
      final response = await _channel.invokeMethod<Object?>(method);
      if (response is Map<Object?, Object?>) {
        return response;
      }
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
    return const {};
  }

  double _readDouble(Object? value, double fallback) {
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value) ?? fallback;
    }
    return fallback;
  }
}

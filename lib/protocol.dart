import 'dart:convert';

import 'models.dart';

const discoveryPort = 8766;
const defaultWebSocketPort = 8765;

Map<String, Object?>? decodeProtocolMessage(Object? raw) {
  final text = raw?.toString().trim();
  if (text == null || text.isEmpty) {
    return null;
  }

  final legacy = _decodeLegacyMessage(text);
  if (legacy != null) {
    return legacy;
  }

  try {
    final decoded = jsonDecode(text);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
  } on FormatException {
    return null;
  }

  return null;
}

String encodeProtocolMessage(Map<String, Object?> message) {
  return jsonEncode(message);
}

double readDouble(
  Map<String, Object?> message,
  String key, [
  double fallback = 0,
]) {
  final value = message[key];
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value) ?? fallback;
  }
  return fallback;
}

int readInt(Map<String, Object?> message, String key, [int fallback = 0]) {
  final value = message[key];
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? fallback;
  }
  return fallback;
}

String readString(
  Map<String, Object?> message,
  String key, [
  String fallback = '',
]) {
  final value = message[key];
  if (value is String) {
    return value;
  }
  return fallback;
}

Map<String, Object?> helloMessage({
  required AndroidDeviceInfo deviceInfo,
  required AndroidScreenMetrics screenMetrics,
}) {
  return {
    'type': 'hello',
    'deviceId': deviceInfo.deviceId,
    'deviceName': deviceInfo.deviceName,
    'screenWidth': screenMetrics.width,
    'screenHeight': screenMetrics.height,
    'pixelRatio': screenMetrics.pixelRatio,
  };
}

Map<String, Object?> pairResponseMessage({
  required bool accepted,
  required bool rememberDevice,
}) {
  return {
    'type': 'pair_response',
    'accepted': accepted,
    'rememberDevice': rememberDevice,
  };
}

Map<String, Object?>? _decodeLegacyMessage(String text) {
  switch (text) {
    case 'ENTER_PHONE':
      return {'type': 'enter'};
    case 'LEAVE_PHONE':
      return {'type': 'leave'};
    case 'CLICK_DOWN':
      return {'type': 'pointer', 'phase': 'down'};
    case 'CLICK_UP':
      return {'type': 'pointer', 'phase': 'up'};
  }

  if (text.startsWith('MOVE:')) {
    final values = text.replaceFirst('MOVE:', '').split(',');
    if (values.length != 2) {
      return null;
    }
    return {
      'type': 'move',
      'x': double.tryParse(values[0]) ?? 0,
      'y': double.tryParse(values[1]) ?? 0,
    };
  }

  return null;
}

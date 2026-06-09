enum KvmConnectionPhase {
  disconnected,
  discovering,
  connecting,
  awaitingPairing,
  paired,
  error,
}

class AndroidDeviceInfo {
  const AndroidDeviceInfo({required this.deviceId, required this.deviceName});

  final String deviceId;
  final String deviceName;
}

class AndroidScreenMetrics {
  const AndroidScreenMetrics({
    required this.width,
    required this.height,
    required this.pixelRatio,
  });

  final double width;
  final double height;
  final double pixelRatio;
}

class DesktopHost {
  const DesktopHost({
    required this.host,
    required this.port,
    required this.desktopName,
    required this.lastSeen,
  });

  final String host;
  final int port;
  final String desktopName;
  final DateTime lastSeen;

  String get key => '$host:$port';

  DesktopHost seenNow() {
    return DesktopHost(
      host: host,
      port: port,
      desktopName: desktopName,
      lastSeen: DateTime.now(),
    );
  }
}

class CursorPosition {
  const CursorPosition({required this.x, required this.y});

  final double x;
  final double y;
}

class PairRequest {
  const PairRequest({required this.desktopName, required this.desktopId});

  final String desktopName;
  final String desktopId;
}

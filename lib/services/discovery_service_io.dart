import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models.dart';
import '../protocol.dart';

class DiscoveryService {
  DiscoveryService({required this.deviceInfo, required this.screenMetrics});

  final AndroidDeviceInfo deviceInfo;
  final AndroidScreenMetrics screenMetrics;
  final StreamController<DesktopHost> _hosts =
      StreamController<DesktopHost>.broadcast();

  RawDatagramSocket? _socket;
  Timer? _announcementTimer;
  final Map<String, DesktopHost> _knownHosts = {};

  Stream<DesktopHost> get hosts => _hosts.stream;

  Future<void> start() async {
    if (_socket != null) {
      return;
    }

    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
      );
    } on SocketException {
      return;
    }

    _socket?.broadcastEnabled = true;
    _socket?.listen((event) {
      if (event != RawSocketEvent.read) {
        return;
      }

      Datagram? datagram;
      while ((datagram = _socket?.receive()) != null) {
        _handleDatagram(datagram!);
      }
    });
    _announcementTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _broadcastAvailability(),
    );
    _broadcastAvailability();
  }

  void dispose() {
    _announcementTimer?.cancel();
    _announcementTimer = null;
    _socket?.close();
    _socket = null;
    _hosts.close();
  }

  void _handleDatagram(Datagram datagram) {
    final text = utf8.decode(datagram.data, allowMalformed: true).trim();
    final message = _decodeDiscoveryMessage(text);
    if (message == null) {
      return;
    }

    final type = message['type'];
    if (type != 'who_is_available' && type != 'desktop_hello') {
      return;
    }

    final port = readInt(message, 'wsPort', defaultWebSocketPort);
    final host = readString(message, 'wsHost', datagram.address.address);
    final name = readString(message, 'desktopName', datagram.address.address);
    final desktop = DesktopHost(
      host: host,
      port: port,
      desktopName: name,
      lastSeen: DateTime.now(),
    );

    _knownHosts[desktop.key] = desktop;
    _hosts.add(desktop);
    _sendAvailabilityResponse(datagram);
  }

  Map<String, Object?>? _decodeDiscoveryMessage(String text) {
    if (text == 'WHO_IS_AVAILABLE') {
      return {'type': 'who_is_available', 'wsPort': defaultWebSocketPort};
    }

    return decodeProtocolMessage(text);
  }

  void _sendAvailabilityResponse(Datagram datagram) {
    final response = encodeProtocolMessage({
      'type': 'device_available',
      'deviceId': deviceInfo.deviceId,
      'deviceName': deviceInfo.deviceName,
      'screenWidth': screenMetrics.width,
      'screenHeight': screenMetrics.height,
      'pixelRatio': screenMetrics.pixelRatio,
      'connectionStatus': 'available',
    });

    _socket?.send(utf8.encode(response), datagram.address, datagram.port);
  }

  void _broadcastAvailability() {
    final response = encodeProtocolMessage({
      'type': 'device_available',
      'deviceId': deviceInfo.deviceId,
      'deviceName': deviceInfo.deviceName,
      'screenWidth': screenMetrics.width,
      'screenHeight': screenMetrics.height,
      'pixelRatio': screenMetrics.pixelRatio,
      'connectionStatus': 'available',
    });

    _socket?.send(
      utf8.encode(response),
      InternetAddress('255.255.255.255'),
      discoveryPort,
    );
  }
}

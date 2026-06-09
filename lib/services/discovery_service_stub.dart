import 'dart:async';

import '../models.dart';

class DiscoveryService {
  DiscoveryService({
    required AndroidDeviceInfo deviceInfo,
    required AndroidScreenMetrics screenMetrics,
  });

  Stream<DesktopHost> get hosts => const Stream<DesktopHost>.empty();

  Future<void> start() async {}

  void dispose() {}
}

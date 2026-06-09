import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'desktop_home_page.dart';
import 'models.dart';
import 'protocol.dart';
import 'services/accessibility_bridge.dart';
import 'services/discovery_service.dart';
import 'services/kvm_client.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({
    super.key,
    this.enableDiscovery = true,
    this.forceMobileHome = false,
  });

  final bool enableDiscovery;
  final bool forceMobileHome;

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0C6B5A),
      brightness: Brightness.light,
    );
    final useDesktopHome =
        !forceMobileHome &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.windows;

    return MaterialApp(
      title: 'WiFi KVM',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFFF7F9F8),
        useMaterial3: true,
        cardTheme: const CardThemeData(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(8)),
          ),
        ),
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(8)),
          ),
        ),
      ),
      home: useDesktopHome
          ? const DesktopHomePage()
          : HomePage(enableDiscovery: enableDiscovery),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.enableDiscovery = true});

  final bool enableDiscovery;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final AccessibilityBridge _bridge = AccessibilityBridge();
  final TextEditingController _hostController = TextEditingController();
  final TextEditingController _portController = TextEditingController(
    text: '$defaultWebSocketPort',
  );

  late final KvmClient _client;
  DiscoveryService? _discovery;
  StreamSubscription<DesktopHost>? _discoverySubscription;

  AndroidDeviceInfo _deviceInfo = const AndroidDeviceInfo(
    deviceId: 'android-device',
    deviceName: 'Android device',
  );
  AndroidScreenMetrics _screenMetrics = const AndroidScreenMetrics(
    width: 360,
    height: 760,
    pixelRatio: 1,
  );

  final Map<String, DesktopHost> _hosts = {};
  KvmConnectionPhase _phase = KvmConnectionPhase.disconnected;
  bool _cursorVisible = false;
  bool _accessibilityEnabled = false;
  String _statusDetail = 'Disconnected';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _client = KvmClient(
      accessibilityBridge: _bridge,
      onPairRequest: _showPairDialog,
      onCursorChanged: _handleCursorChanged,
      onPhaseChanged: _handlePhaseChanged,
    );
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _discoverySubscription?.cancel();
    _discovery?.dispose();
    _client.dispose();
    _hostController.dispose();
    _portController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshAccessibilityState());
    }
  }

  Future<void> _bootstrap() async {
    final deviceInfo = await _bridge.getDeviceInfo();
    final screenMetrics = await _bridge.getScreenMetrics();
    final accessibilityEnabled = await _bridge.isAccessibilityEnabled();

    if (!mounted) {
      return;
    }

    setState(() {
      _deviceInfo = deviceInfo;
      _screenMetrics = screenMetrics;
      _accessibilityEnabled = accessibilityEnabled;
      _phase = KvmConnectionPhase.discovering;
      _statusDetail = 'Discovery active';
    });

    if (!widget.enableDiscovery) {
      return;
    }

    final discovery = DiscoveryService(
      deviceInfo: deviceInfo,
      screenMetrics: screenMetrics,
    );
    _discovery = discovery;
    _discoverySubscription = discovery.hosts.listen(_handleDiscoveredHost);
    await discovery.start();
  }

  Future<void> _refreshAccessibilityState() async {
    final enabled = await _bridge.isAccessibilityEnabled();
    if (!mounted) {
      return;
    }
    setState(() => _accessibilityEnabled = enabled);
  }

  void _handleDiscoveredHost(DesktopHost host) {
    if (!mounted) {
      return;
    }

    setState(() {
      _hosts[host.key] = host;
      if (_hostController.text.trim().isEmpty) {
        _hostController.text = host.host;
        _portController.text = '${host.port}';
      }
    });
  }

  void _handleCursorChanged(CursorPosition _, bool visible) {
    if (!mounted) {
      return;
    }

    setState(() => _cursorVisible = visible);
  }

  void _handlePhaseChanged(KvmConnectionPhase phase, String detail) {
    if (!mounted) {
      return;
    }

    setState(() {
      _phase = phase;
      _statusDetail = detail;
    });
  }

  Future<bool> _showPairDialog(PairRequest request) async {
    if (!mounted) {
      return false;
    }

    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        return AlertDialog(
          title: const Text('Pair Desktop'),
          content: Text(request.desktopName),
          actions: [
            TextButton.icon(
              onPressed: () => Navigator.of(context).pop(false),
              icon: const Icon(Icons.close),
              label: const Text('Reject'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(true),
              icon: const Icon(Icons.check),
              label: const Text('Accept'),
            ),
          ],
        );
      },
    );

    return accepted ?? false;
  }

  Future<void> _connect() async {
    final host = _hostController.text.trim();
    final port =
        int.tryParse(_portController.text.trim()) ?? defaultWebSocketPort;

    if (host.isEmpty) {
      _handlePhaseChanged(KvmConnectionPhase.error, 'Missing desktop address');
      return;
    }

    final screenMetrics = await _bridge.getScreenMetrics();
    if (!mounted) {
      return;
    }
    setState(() => _screenMetrics = screenMetrics);

    await _client.connect(
      host: host,
      port: port,
      deviceInfo: _deviceInfo,
      screenMetrics: screenMetrics,
    );
  }

  Future<void> _disconnect() async {
    await _client.disconnect();
  }

  Future<void> _startControl() async {
    await _refreshAccessibilityState();
    if (!_accessibilityEnabled) {
      _handlePhaseChanged(
        KvmConnectionPhase.error,
        'Enable WiFi KVM input bridge first',
      );
      await _bridge.openAccessibilitySettings();
      return;
    }

    await _bridge.goHome();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('WiFi KVM'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _refreshAccessibilityState,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Accessibility',
            onPressed: _bridge.openAccessibilitySettings,
            icon: Icon(
              _accessibilityEnabled
                  ? Icons.verified_user
                  : Icons.admin_panel_settings_outlined,
            ),
          ),
        ],
      ),
      body: Stack(
        children: [
          SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                _StatusBand(
                  phase: _phase,
                  detail: _statusDetail,
                  accessibilityEnabled: _accessibilityEnabled,
                  cursorVisible: _cursorVisible,
                  deviceInfo: _deviceInfo,
                  screenMetrics: _screenMetrics,
                ),
                const SizedBox(height: 16),
                _ConnectionControls(
                  hostController: _hostController,
                  portController: _portController,
                  connected: _client.isConnected,
                  onConnect: _connect,
                  onDisconnect: _disconnect,
                ),
                const SizedBox(height: 16),
                _PermissionPanel(
                  enabled: _accessibilityEnabled,
                  onOpenSettings: _bridge.openAccessibilitySettings,
                  onRefresh: _refreshAccessibilityState,
                  onStartControl: _startControl,
                ),
                const SizedBox(height: 16),
                _DiscoveredHosts(
                  hosts: _hosts.values.toList()
                    ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen)),
                  onSelected: (host) {
                    setState(() {
                      _hostController.text = host.host;
                      _portController.text = '${host.port}';
                    });
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusBand extends StatelessWidget {
  const _StatusBand({
    required this.phase,
    required this.detail,
    required this.accessibilityEnabled,
    required this.cursorVisible,
    required this.deviceInfo,
    required this.screenMetrics,
  });

  final KvmConnectionPhase phase;
  final String detail;
  final bool accessibilityEnabled;
  final bool cursorVisible;
  final AndroidDeviceInfo deviceInfo;
  final AndroidScreenMetrics screenMetrics;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, label) = switch (phase) {
      KvmConnectionPhase.disconnected => (Icons.link_off, 'Disconnected'),
      KvmConnectionPhase.discovering => (Icons.radar, 'Discovering'),
      KvmConnectionPhase.connecting => (Icons.sync, 'Connecting'),
      KvmConnectionPhase.awaitingPairing => (Icons.phonelink_lock, 'Pairing'),
      KvmConnectionPhase.paired => (Icons.phonelink, 'Paired'),
      KvmConnectionPhase.error => (Icons.error_outline, 'Attention'),
    };

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: colors.onPrimaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: colors.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              _StatePill(
                icon: accessibilityEnabled
                    ? Icons.check_circle
                    : Icons.warning_amber,
                label: accessibilityEnabled ? 'Access' : 'Access Off',
              ),
              if (cursorVisible) ...[
                const SizedBox(width: 8),
                const _StatePill(icon: Icons.near_me, label: 'Cursor'),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Text(
            detail,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: colors.onPrimaryContainer),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _StatePill(
                icon: Icons.phone_android,
                label: deviceInfo.deviceName,
              ),
              _StatePill(
                icon: Icons.crop_portrait,
                label:
                    '${screenMetrics.width.round()} x ${screenMetrics.height.round()}',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatePill extends StatelessWidget {
  const _StatePill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionControls extends StatelessWidget {
  const _ConnectionControls({
    required this.hostController,
    required this.portController,
    required this.connected,
    required this.onConnect,
    required this.onDisconnect,
  });

  final TextEditingController hostController;
  final TextEditingController portController;
  final bool connected;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 520;
        final hostField = TextField(
          controller: hostController,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Desktop IP',
            prefixIcon: Icon(Icons.computer),
          ),
        );
        final portField = SizedBox(
          width: compact ? double.infinity : 116,
          child: TextField(
            controller: portController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Port',
              prefixIcon: Icon(Icons.settings_ethernet),
            ),
          ),
        );
        final action = FilledButton.icon(
          onPressed: connected ? onDisconnect : onConnect,
          icon: Icon(connected ? Icons.link_off : Icons.link),
          label: Text(connected ? 'Disconnect' : 'Connect'),
        );

        if (compact) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              hostField,
              const SizedBox(height: 10),
              portField,
              const SizedBox(height: 10),
              action,
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: hostField),
            const SizedBox(width: 10),
            portField,
            const SizedBox(width: 10),
            SizedBox(height: 56, child: action),
          ],
        );
      },
    );
  }
}

class _PermissionPanel extends StatelessWidget {
  const _PermissionPanel({
    required this.enabled,
    required this.onOpenSettings,
    required this.onRefresh,
    required this.onStartControl,
  });

  final bool enabled;
  final VoidCallback onOpenSettings;
  final VoidCallback onRefresh;
  final VoidCallback onStartControl;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = Row(
      children: [
        Icon(
          enabled ? Icons.check_circle : Icons.admin_panel_settings_outlined,
          color: enabled ? const Color(0xFF196B52) : const Color(0xFF8A6200),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                enabled
                    ? 'App-independent control ready'
                    : 'Enable WiFi KVM input bridge',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: colors.onSurface,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (!enabled) ...[
                const SizedBox(height: 4),
                Text(
                  'Accessibility > WiFi KVM input bridge',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
      ],
    );
    final actions = Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IconButton(
          tooltip: 'Refresh',
          onPressed: onRefresh,
          icon: const Icon(Icons.refresh),
        ),
        FilledButton.tonalIcon(
          onPressed: onOpenSettings,
          icon: const Icon(Icons.open_in_new),
          label: const Text('Settings'),
        ),
        if (enabled)
          FilledButton.icon(
            onPressed: onStartControl,
            icon: const Icon(Icons.home),
            label: const Text('Start'),
          ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: enabled ? const Color(0xFFEAF6F2) : const Color(0xFFFFF5DE),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: enabled ? const Color(0xFF99CDBB) : const Color(0xFFE6BB63),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 520) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [status, const SizedBox(height: 10), actions],
            );
          }

          return Row(
            children: [
              Expanded(child: status),
              const SizedBox(width: 12),
              actions,
            ],
          );
        },
      ),
    );
  }
}

class _DiscoveredHosts extends StatelessWidget {
  const _DiscoveredHosts({required this.hosts, required this.onSelected});

  final List<DesktopHost> hosts;
  final ValueChanged<DesktopHost> onSelected;

  @override
  Widget build(BuildContext context) {
    if (hosts.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            const Icon(Icons.radar),
            const SizedBox(width: 12),
            Text(
              'No desktops discovered',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Desktops',
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 8),
        for (final host in hosts)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: const Icon(Icons.desktop_windows),
              title: Text(host.desktopName),
              subtitle: Text('${host.host}:${host.port}'),
              trailing: IconButton(
                tooltip: 'Select',
                onPressed: () => onSelected(host),
                icon: const Icon(Icons.arrow_forward),
              ),
              onTap: () => onSelected(host),
            ),
          ),
      ],
    );
  }
}

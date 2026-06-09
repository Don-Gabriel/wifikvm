import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'protocol.dart';
import 'services/desktop_agent_controller.dart';

class DesktopHomePage extends StatefulWidget {
  const DesktopHomePage({super.key});

  @override
  State<DesktopHomePage> createState() => _DesktopHomePageState();
}

class _DesktopHomePageState extends State<DesktopHomePage> {
  late final DesktopAgentController _controller;

  @override
  void initState() {
    super.initState();
    _controller = DesktopAgentController();
    _controller.addListener(_handleControllerChanged);
    _controller.refreshIpAddresses();
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerChanged);
    _controller.dispose();
    super.dispose();
  }

  void _handleControllerChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('WiFi KVM Desktop'),
        actions: [
          IconButton(
            tooltip: 'Refresh IPs',
            onPressed: _controller.refreshIpAddresses,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            _DesktopStatusBand(
              status: _controller.status,
              running: _controller.isRunning,
              onStart: () => _controller.start(name: 'WiFi KVM Desktop'),
              onStop: _controller.stop,
            ),
            const SizedBox(height: 16),
            _IpPanel(addresses: _controller.ipAddresses),
            const SizedBox(height: 16),
            const _ConnectionPanel(),
            const SizedBox(height: 16),
            _LogPanel(logs: _controller.logs),
          ],
        ),
      ),
    );
  }
}

class _DesktopStatusBand extends StatelessWidget {
  const _DesktopStatusBand({
    required this.status,
    required this.running,
    required this.onStart,
    required this.onStop,
  });

  final String status;
  final bool running;
  final VoidCallback onStart;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            running ? Icons.sensors : Icons.sensors_off,
            color: colors.onPrimaryContainer,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  status,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: colors.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'WebSocket $defaultWebSocketPort / Discovery $discoveryPort',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onPrimaryContainer,
                  ),
                ),
              ],
            ),
          ),
          FilledButton.icon(
            onPressed: running ? onStop : onStart,
            icon: Icon(running ? Icons.stop : Icons.play_arrow),
            label: Text(running ? 'Stop' : 'Start'),
          ),
        ],
      ),
    );
  }
}

class _IpPanel extends StatelessWidget {
  const _IpPanel({required this.addresses});

  final List<String> addresses;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      title: 'Desktop IPs',
      icon: Icons.lan,
      child: addresses.isEmpty
          ? const Text('No private IPv4 address found')
          : Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final address in addresses)
                  _CopyChip(
                    value: address,
                    label: '$address:$defaultWebSocketPort',
                  ),
              ],
            ),
    );
  }
}

class _ConnectionPanel extends StatelessWidget {
  const _ConnectionPanel();

  @override
  Widget build(BuildContext context) {
    return _Panel(
      title: 'Phone Setup',
      icon: Icons.phone_android,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Turn on the phone hotspot, connect this laptop to it, start the agent, then connect from Android. If discovery still misses, enter one of the IPs above.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _InfoPill(icon: Icons.wifi_tethering, label: 'Hotspot preferred'),
              _InfoPill(
                icon: Icons.security,
                label: 'Private network firewall',
              ),
              _InfoPill(
                icon: Icons.keyboard_return,
                label: 'F12 returns control',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LogPanel extends StatelessWidget {
  const _LogPanel({required this.logs});

  final List<String> logs;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      title: 'Agent Log',
      icon: Icons.terminal,
      child: Container(
        height: 260,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFF101418),
          borderRadius: BorderRadius.circular(8),
        ),
        child: logs.isEmpty
            ? const Text(
                'Start the agent to see logs.',
                style: TextStyle(color: Color(0xFFB8C7C2)),
              )
            : ListView.builder(
                itemCount: logs.length,
                itemBuilder: (context, index) {
                  return Text(
                    logs[index],
                    style: const TextStyle(
                      color: Color(0xFFD9EEE7),
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.title, required this.icon, required this.child});

  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 8),
              Text(
                title,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

class _CopyChip extends StatelessWidget {
  const _CopyChip({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: const Icon(Icons.copy, size: 16),
      label: Text(label),
      onPressed: () {
        Clipboard.setData(ClipboardData(text: value));
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Copied $value')));
      },
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16),
          const SizedBox(width: 6),
          Text(label, style: Theme.of(context).textTheme.labelMedium),
        ],
      ),
    );
  }
}

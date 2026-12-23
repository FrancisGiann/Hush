import 'package:flutter/material.dart';

typedef DnsAction = Future<Map<String, dynamic>> Function(
  String method,
  Map<String, dynamic> args,
);

const dnsProviderNames = {
  'nextdns': 'NextDNS',
  'adguard': 'AdGuard',
  'cloudflare': 'Cloudflare',
  'google': 'Google',
  'quad9': 'Quad9',
  'mullvad': 'Mullvad',
  'custom': 'Custom',
};

const dnsPresets = {
  'nextdns': {'standard': 'Public DNS', 'personal': 'Personal configuration'},
  'adguard': {
    'standard': 'Ad blocking',
    'unfiltered': 'Unfiltered',
    'family': 'Family protection',
    'personal': 'Personal configuration',
  },
  'cloudflare': {
    'standard': 'Standard',
    'security': 'Malware protection',
    'family': 'Malware and adult content',
    'personal': 'Gateway configuration',
  },
  'google': {'standard': 'Standard'},
  'quad9': {'standard': 'Standard'},
  'mullvad': {'standard': 'Standard'},
  'custom': {'custom': 'TLS hostname'},
};

/// Matches the native validator. IP addresses, URLs, ports and empty labels are rejected.
String? dnsHost(String provider, String preset, String raw) {
  final value = raw.trim().toLowerCase();
  if (provider == 'nextdns') {
    if (RegExp(r'^[a-f0-9]{6}$').hasMatch(value))
      return '$value.dns.nextdns.io';
    final match = RegExp(
      r'^(?:[a-f0-9]{6}|[a-z0-9][a-z0-9-]*-[a-f0-9]{6})\.dns\.nextdns\.io$',
    ).hasMatch(value);
    if (!match) return null;
  } else if (provider == 'adguard' && preset == 'personal') {
    final candidate = value.contains('.') ? value : '$value.d.adguard-dns.com';
    if (!RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.d\.adguard-dns\.com$')
        .hasMatch(candidate))
      return null;
    return _validHostname(candidate) ? candidate : null;
  } else if (provider == 'cloudflare' && preset == 'personal') {
    final candidate = value.contains('.')
        ? value
        : '$value.cloudflare-gateway.com';
    if (!RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.cloudflare-gateway\.com$')
        .hasMatch(candidate))
      return null;
    return _validHostname(candidate) ? candidate : null;
  } else if (provider != 'custom') {
    return null;
  }
  return _validHostname(value) ? value : null;
}

bool _validHostname(String value) =>
    value.length >= 3 &&
    value.length <= 253 &&
    value.contains('.') &&
    value
        .split('.')
        .every(
          (part) =>
              part.length <= 63 &&
              RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$').hasMatch(part),
        ) &&
    RegExp(r'^[a-z]{2,63}$').hasMatch(value.split('.').last);

class DnsSettingsPage extends StatefulWidget {
  const DnsSettingsPage({
    super.key,
    required this.engine,
    required this.action,
  });
  final Map<String, dynamic> engine;
  final DnsAction action;

  @override
  State<DnsSettingsPage> createState() => _DnsSettingsPageState();
}

class _DnsSettingsPageState extends State<DnsSettingsPage> {
  late Map<String, dynamic> engine = widget.engine;
  bool busy = false;
  String? message;

  @override
  void didUpdateWidget(covariant DnsSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engine != widget.engine) engine = widget.engine;
  }

  Future<void> run(String method, Map<String, dynamic> args) async {
    if (busy) return;
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final result = await widget.action(method, args);
      if (mounted)
        setState(() {
          engine = Map<String, dynamic>.from(
            result['engine'] as Map? ?? engine,
          );
          message = result['message'] as String?;
        });
    } catch (e) {
      if (mounted)
        setState(() => message = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> edit(String provider, Map<String, dynamic> config) async {
    final choice = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => DnsProviderEditor(
          provider: provider,
          config: config,
          permission: engine['dnsPermission'] == true,
        ),
      ),
    );
    if (choice != null && mounted) await run('dnsProfileSave', choice);
  }

  @override
  Widget build(BuildContext context) {
    final data = Map<String, dynamic>.from(
      engine['dnsProviders'] as Map? ?? {},
    );
    final profiles = Map<String, dynamic>.from(data['profiles'] as Map? ?? {});
    final selected = data['selected'] as String? ?? 'adguard';
    final permission = engine['dnsPermission'] == true;
    final mode = engine['dnsMode'] as String? ?? 'unknown';
    final host = engine['dnsHost'] as String? ?? '';
    final preferred = engine['dnsPreferred'] as String? ?? '';
    final active =
        mode == 'hostname' &&
        host.isNotEmpty &&
        preferred.isNotEmpty &&
        host.toLowerCase() == preferred.toLowerCase();
    return Scaffold(
      appBar: AppBar(title: const Text('Private DNS')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          Text(
            'Android setting',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(engine['dns'] as String? ?? 'Unavailable'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: busy || !permission
                    ? null
                    : () => run('dnsSet', {'mode': 'automatic'}),
                child: const Text('Automatic'),
              ),
              OutlinedButton(
                onPressed: busy || !permission
                    ? null
                    : () => run('dnsSet', {'mode': 'off'}),
                child: const Text('Off'),
              ),
              FilledButton(
                onPressed: busy || !permission
                    ? null
                    : () => run('dnsToggle', {}),
                child: Text(active ? 'Turn off' : 'Enable selected'),
              ),
            ],
          ),
          if (!permission) ...[
            const Text(
              'DNS control permission is required to change Android settings. You can still save providers.',
            ),
            if (engine['shizuku'] == true)
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        final consent = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Allow DNS control'),
                            content: const Text(
                              'Grant Hush secure settings permission through Shizuku.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(ctx, true),
                                child: const Text('Grant'),
                              ),
                            ],
                          ),
                        );
                        if (consent == true && mounted)
                          await run('dnsGrant', {});
                      },
                child: const Text('Grant DNS permission'),
              ),
          ],
          if (message != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(message!),
            ),
          const Divider(height: 32),
          Text('Providers', style: Theme.of(context).textTheme.titleLarge),
          const Text(
            'Choose a provider to view its settings and save it for the DNS tile.',
          ),
          const SizedBox(height: 8),
          for (final entry in dnsProviderNames.entries)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                entry.key == selected ? Icons.check_circle : Icons.dns_outlined,
              ),
              title: Text(entry.value),
              subtitle: Text(
                entry.key == selected
                    ? 'Selected · ${profiles[entry.key]?['host'] ?? preferred}'
                    : 'Configure provider',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: busy
                  ? null
                  : () => edit(
                      entry.key,
                      Map<String, dynamic>.from(
                        profiles[entry.key] as Map? ?? {},
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

class DnsProviderEditor extends StatefulWidget {
  const DnsProviderEditor({
    super.key,
    required this.provider,
    required this.config,
    required this.permission,
  });
  final String provider;
  final Map<String, dynamic> config;
  final bool permission;
  @override
  State<DnsProviderEditor> createState() => _DnsProviderEditorState();
}

class _DnsProviderEditorState extends State<DnsProviderEditor> {
  late final Map<String, String> options = dnsPresets[widget.provider]!;
  late String preset = options.containsKey(widget.config['preset'])
      ? widget.config['preset'] as String
      : options.keys.first;
  late final TextEditingController value = TextEditingController(
    text:
        (widget.provider == 'nextdns' ||
                widget.provider == 'adguard' ||
                widget.provider == 'cloudflare'
            ? widget.config['personalValue'] as String?
            : widget.config['value'] as String?) ??
        '',
  );
  String? error;

  bool get personal => preset == 'personal' || preset == 'custom';
  @override
  void dispose() {
    value.dispose();
    super.dispose();
  }

  void save(bool enable) {
    if (personal && dnsHost(widget.provider, preset, value.text) == null) {
      setState(
        () => error = widget.provider == 'nextdns'
            ? 'Enter a six-character configuration ID or a NextDNS TLS hostname.'
            : 'Enter a valid TLS hostname or device ID where required.',
      );
      return;
    }
    Navigator.of(context).pop({
      'provider': widget.provider,
      'preset': preset,
      'value': personal ? value.text.trim() : '',
      'enable': enable,
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(dnsProviderNames[widget.provider]!)),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        Text(
          'Provider settings',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        RadioGroup<String>(
          groupValue: preset,
          onChanged: (v) => setState(() {
            preset = v!;
            error = null;
          }),
          child: Column(
            children: [
              for (final option in options.entries)
                RadioListTile<String>(
                  contentPadding: EdgeInsets.zero,
                  title: Text(option.value),
                  value: option.key,
                ),
            ],
          ),
        ),
        if (personal) ...[
          const SizedBox(height: 12),
          TextField(
            controller: value,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: widget.provider == 'nextdns'
                  ? 'Configuration ID or TLS hostname'
                  : widget.provider == 'adguard'
                  ? 'Device ID or TLS hostname'
                  : widget.provider == 'cloudflare'
                  ? 'Gateway location or TLS hostname'
                  : 'TLS hostname',
              errorText: error,
            ),
            onChanged: (_) {
              if (error != null) setState(() => error = null);
            },
          ),
        ],
        if (widget.provider == 'nextdns' && personal)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text(
              'Manage filtering in your NextDNS dashboard. Named device hostnames are supported.',
            ),
          ),
        if (widget.provider == 'adguard' && personal)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text(
              'Use the device hostname from your AdGuard DNS dashboard.',
            ),
          ),
        if (widget.provider == 'cloudflare' && personal)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text('Use the DNS location hostname from Cloudflare One.'),
          ),
        const SizedBox(height: 20),
        const Text(
          'Save keeps Android DNS unchanged. Save and enable applies this provider now.',
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: () => save(false),
          child: const Text('Save provider'),
        ),
        OutlinedButton(
          onPressed: widget.permission ? () => save(true) : null,
          child: const Text('Save and enable'),
        ),
      ],
    ),
  );
}

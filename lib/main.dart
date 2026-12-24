import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';

import 'dns_settings.dart';

const _channel = MethodChannel('app.hush/preflight');
typedef Json = Map<String, dynamic>;
typedef Invoke = Future<dynamic> Function(String, [Map<String, dynamic>?]);
typedef CooldownView = ({Json engine, bool active, String? feedback});

void main() => runApp(const HushApp());

class HushApp extends StatelessWidget {
  const HushApp({super.key});

  @override
  Widget build(BuildContext context) => const MaterialApp(
    title: 'Hush',
    debugShowCheckedModeBanner: false,
    home: HushHome(),
  );
}

class HushHome extends StatefulWidget {
  const HushHome({super.key});
  @override
  State<HushHome> createState() => _HushHomeState();
}

class _HushHomeState extends State<HushHome> with WidgetsBindingObserver {
  Json? status;
  bool? setupOpen;
  bool visible = true;
  bool busy = false;
  String? feedback;
  Timer? alarmUpdate;
  int generation = 0;
  int? shownCooldownRun;
  bool cooldownMinimized = false;
  bool cooldownResultOpen = false;
  Route<void>? cooldownRoute;
  final handledNavigation = <String>{};
  final settingsEngine = ValueNotifier<Json>({});
  final cooldownView = ValueNotifier<CooldownView>((
    engine: {},
    active: false,
    feedback: null,
  ));

  void closeCooldown() {
    final route = cooldownRoute;
    cooldownRoute = null;
    if (route != null && route.isActive) {
      if (route.isCurrent) {
        route.navigator?.pop();
      } else {
        route.navigator?.removeRoute(route);
      }
    }
    setState(() {
      if ((engine['cooldownDue'] as int? ?? 0) >
          DateTime.now().millisecondsSinceEpoch) {
        cooldownMinimized = true;
      }
      cooldownResultOpen = false;
    });
  }

  void syncCooldownRoute(
    BuildContext context,
    NavigatorState navigator,
    bool show,
    bool active,
  ) {
    final themes = InheritedTheme.capture(from: context, to: navigator.context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !navigator.mounted) return;
      if (!show) {
        final route = cooldownRoute;
        cooldownRoute = null;
        if (route != null && route.isActive) navigator.removeRoute(route);
        return;
      }
      cooldownView.value = (engine: engine, active: active, feedback: feedback);
      if (cooldownRoute != null) return;
      final reduced = MediaQuery.disableAnimationsOf(context);
      final route = PageRouteBuilder<void>(
        opaque: true,
        transitionDuration: reduced
            ? Duration.zero
            : const Duration(milliseconds: 240),
        reverseTransitionDuration: reduced
            ? Duration.zero
            : const Duration(milliseconds: 180),
        pageBuilder: (_, _, _) => themes.wrap(
          ValueListenableBuilder<CooldownView>(
            valueListenable: cooldownView,
            builder: (_, view, _) => CooldownExperience(
              key: ValueKey(
                view.engine['cooldownStarted'] ?? view.engine['cooldownDue'],
              ),
              engine: view.engine,
              active: view.active,
              feedback: view.feedback,
              onClose: closeCooldown,
              onStop: () => action('cooldownStop'),
            ),
          ),
        ),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
          child: child,
        ),
      );
      cooldownRoute = route;
      navigator.push(route).then((_) {
        if (mounted && identical(cooldownRoute, route)) {
          cooldownRoute = null;
          closeCooldown();
        }
      });
    });
  }

  Json get engine => Map<String, dynamic>.from(status?['engine'] as Map? ?? {});
  String get themeName => engine['theme'] as String? ?? 'cobalt';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed' && visible) await refresh();
    });
    refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    visible = state == AppLifecycleState.resumed;
    if (visible) {
      refresh();
    } else {
      alarmUpdate?.cancel();
    }
    if (mounted) setState(() {});
  }

  Future<void> refresh() async {
    final current = ++generation;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('status');
      if (!mounted || current != generation || result == null) return;
      alarmUpdate?.cancel();
      final engine = Map<String, dynamic>.from(result['engine'] as Map? ?? {});
      final candidates =
          [
              result['testDue'] as int? ?? 0,
              engine['cooldownDue'] as int? ?? 0,
              engine['scheduleNext'] as int? ?? 0,
            ].where((n) => n > DateTime.now().millisecondsSinceEpoch).toList()
            ..sort();
      final due = candidates.isEmpty ? 0 : candidates.first;
      final delay = due - DateTime.now().millisecondsSinceEpoch;
      if (visible && delay > 0) {
        alarmUpdate = Timer(Duration(milliseconds: delay + 100), refresh);
      }
      setState(() {
        final due = engine['cooldownDue'] as int? ?? 0;
        final started = engine['cooldownStarted'] as int? ?? 0;
        final ended = engine['cooldownEnded'] as int? ?? 0;
        final run = started > 0 ? started : due;
        final nav = result['navigation'] as Map?;
        final settingsRequested =
            visible &&
            nav != null &&
            nav['destination'] != 'cooldownRun' &&
            !handledNavigation.contains(nav['id']);
        if (settingsRequested) {
          cooldownMinimized = true;
          cooldownResultOpen = false;
        }
        if ((result['showCooldownRequested'] == true ||
                nav?['destination'] == 'cooldownRun') &&
            visible &&
            (nav == null || !handledNavigation.contains(nav['id']))) {
          cooldownMinimized = false;
          cooldownResultOpen =
              due <= DateTime.now().millisecondsSinceEpoch && ended > 0;
        }
        if (due > DateTime.now().millisecondsSinceEpoch && visible) {
          if (shownCooldownRun != run) {
            shownCooldownRun = run;
            cooldownMinimized = settingsRequested;
            cooldownResultOpen = false;
          }
        } else if (shownCooldownRun != null &&
            ended > 0 &&
            started == shownCooldownRun) {
          cooldownResultOpen = visible && !cooldownMinimized;
          shownCooldownRun = null;
        }
        status = result;
        setupOpen ??= result['setupDone'] != true;
      });
      settingsEngine.value = engine;
    } catch (_) {
      if (mounted) setState(() => feedback = 'Device status unavailable');
    }
  }

  Future<Json> dnsAction(String method, Json args) async {
    try {
      final message = await _channel.invokeMethod<dynamic>(method, args);
      await refresh();
      return {'engine': engine, 'message': message};
    } on PlatformException catch (e) {
      await refresh();
      throw Exception(e.message ?? 'DNS operation unavailable');
    }
  }

  void openSettings(
    NavigatorState navigator,
    CapturedThemes themes,
    String destination,
  ) {
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => themes.wrap(switch (destination) {
          'dns' => ValueListenableBuilder<Json>(
            valueListenable: settingsEngine,
            builder: (_, data, _) =>
                DnsSettingsPage(engine: data, action: dnsAction),
          ),
          'cooldown' => CooldownSettingsPage(
            engine: settingsEngine,
            act: action,
            viewResult: () {
              navigator.pop();
              setState(() {
                cooldownMinimized = false;
                cooldownResultOpen =
                    (engine['cooldownDue'] as int? ?? 0) <=
                    DateTime.now().millisecondsSinceEpoch;
              });
            },
          ),
          _ => SettingsLanding(
            onOpen: (page) => openSettings(navigator, themes, page),
          ),
        }),
      ),
    );
  }

  void syncNavigation(BuildContext context, NavigatorState navigator) {
    final nav = status?['navigation'] as Map?;
    final id = nav?['id'] as String?;
    final destination = nav?['destination'] as String?;
    if (!visible || id == null || destination == null) return;
    final themes = InheritedTheme.capture(from: context, to: navigator.context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !navigator.mounted ||
          !visible ||
          status?['navigation']?['id'] != id)
        return;
      if (handledNavigation.add(id) && destination != 'cooldownRun') {
        openSettings(navigator, themes, destination);
      }
      _channel
          .invokeMethod<void>('ackNavigation', {'id': id})
          .catchError((Object _) {});
    });
  }

  Future<dynamic> invoke(String method, [Map<String, dynamic>? args]) async {
    try {
      final value = await _channel.invokeMethod<dynamic>(method, args);
      await refresh();
      if (mounted && value is String && value.isNotEmpty) {
        setState(() => feedback = value);
      }
      return value;
    } on PlatformException catch (e) {
      if (mounted) setState(() => feedback = e.message ?? 'Action unavailable');
      return null;
    } on MissingPluginException {
      if (mounted) setState(() => feedback = 'Android bridge unavailable');
      return null;
    }
  }

  Future<void> action(String method, [Map<String, dynamic>? args]) async {
    if (busy) return;
    final previousStart = engine['cooldownStarted'];
    setState(() {
      busy = true;
      feedback = null;
    });
    await invoke(method, args);
    if (mounted) {
      setState(() {
        busy = false;
        if (method == 'cooldownStart' &&
            visible &&
            engine['cooldownStarted'] != previousStart &&
            (engine['cooldownEnded'] as int? ?? 0) > 0) {
          cooldownResultOpen = true;
        }
      });
    }
  }

  Future<void> finishSetup() async {
    await invoke('setupComplete');
    if (mounted) setState(() => setupOpen = false);
  }

  @override
  void dispose() {
    alarmUpdate?.cancel();
    cooldownView.dispose();
    settingsEngine.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = switch (themeName) {
      'plum' => const Color(0xff744979),
      'clay' => const Color(0xff92563f),
      _ => const Color(0xff3855a2),
    };
    final brightness = MediaQuery.platformBrightnessOf(context);
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: brightness,
        ).copyWith(
          primary: dark ? null : accent,
          surface: dark ? const Color(0xff222323) : const Color(0xfffdfbf6),
          surfaceContainerLow: dark
              ? const Color(0xff292a29)
              : const Color(0xfff7f4ed),
          surfaceContainerHighest: dark
              ? const Color(0xff373837)
              : const Color(0xffe9e5dc),
          outlineVariant: dark
              ? const Color(0xff444641)
              : const Color(0xffdedad1),
        );
    return Theme(
      data: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: dark
            ? const Color(0xff191a19)
            : const Color(0xfff3f0e8),
        fontFamily: 'Roboto',
        textTheme: const TextTheme(
          headlineLarge: TextStyle(
            fontSize: 34,
            fontWeight: FontWeight.w700,
            letterSpacing: -1.5,
          ),
          headlineSmall: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            letterSpacing: -1,
          ),
          titleLarge: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -.6,
          ),
          titleMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
      ),
      child: Builder(
        builder: (context) {
          final due = engine['cooldownDue'] as int? ?? 0;
          final active = due > DateTime.now().millisecondsSinceEpoch;
          final showCooldown =
              status != null &&
              ((active && !cooldownMinimized) || cooldownResultOpen);
          syncCooldownRoute(
            context,
            Navigator.of(context),
            showCooldown,
            active,
          );
          syncNavigation(context, Navigator.of(context));
          return Scaffold(
            body: SafeArea(
              child: status == null
                  ? Center(
                      child: feedback == null
                          ? const CircularProgressIndicator()
                          : HushButton(label: 'Retry', onTap: refresh),
                    )
                  : AnimatedSwitcher(
                      duration: motion(context, 190),
                      child: setupOpen == true
                          ? SetupScreen(
                              key: const ValueKey('setup'),
                              status: status!,
                              engine: engine,
                              act: action,
                              finish: finishSetup,
                            )
                          : Dashboard(
                              key: const ValueKey('dashboard'),
                              status: status!,
                              engine: engine,
                              visible: visible && !showCooldown,
                              act: action,
                              invoke: invoke,
                              openDns: () => openSettings(
                                Navigator.of(context),
                                InheritedTheme.capture(
                                  from: context,
                                  to: Navigator.of(context).context,
                                ),
                                'dns',
                              ),
                              showCooldown: () => setState(() {
                                cooldownMinimized = false;
                                cooldownResultOpen = !active;
                              }),
                              openSetup: () => setState(() => setupOpen = true),
                            ),
                    ),
            ),
            bottomNavigationBar: feedback == null
                ? null
                : SafeArea(
                    top: false,
                    child: Material(
                      color: scheme.inverseSurface,
                      child: ListTile(
                        dense: true,
                        title: Text(
                          feedback!,
                          style: TextStyle(color: scheme.onInverseSurface),
                        ),
                        trailing: IconButton(
                          icon: Icon(
                            Icons.close,
                            color: scheme.onInverseSurface,
                          ),
                          onPressed: () => setState(() => feedback = null),
                        ),
                      ),
                    ),
                  ),
          );
        },
      ),
    );
  }
}

Duration motion(BuildContext context, int ms) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: ms);

AnimationStyle sheetMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? AnimationStyle.noAnimation
    : const AnimationStyle(
        duration: Duration(milliseconds: 310),
        reverseDuration: Duration(milliseconds: 230),
        curve: Cubic(.18, .85, .25, 1),
        reverseCurve: Curves.easeInCubic,
      );

class SheetContentMotion extends StatelessWidget {
  const SheetContentMotion({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || MediaQuery.disableAnimationsOf(context)) {
      return child;
    }
    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final progress = animation.value;
        final settle = Curves.easeOutCubic.transform(progress);
        final opacity = const Interval(
          .10,
          .72,
          curve: Curves.easeOut,
        ).transform(progress);
        return Transform.translate(
          offset: Offset(0, 10 * (1 - settle)),
          child: Opacity(opacity: opacity, child: child),
        );
      },
    );
  }
}

class HushButton extends StatefulWidget {
  const HushButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.filled = false,
  });
  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool filled;
  @override
  State<HushButton> createState() => _HushButtonState();
}

class _HushButtonState extends State<HushButton> {
  bool pressed = false;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = widget.filled ? scheme.primary : scheme.primaryContainer;
    final ink = widget.filled ? scheme.onPrimary : scheme.onPrimaryContainer;
    return AnimatedScale(
      scale: pressed ? .95 : 1,
      duration: motion(context, 120),
      curve: Curves.easeOutBack,
      child: Material(
        color: widget.onTap == null ? scheme.surfaceContainerHighest : color,
        borderRadius: BorderRadius.circular(28),
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: widget.onTap,
          onTapDown: widget.onTap == null
              ? null
              : (_) => setState(() => pressed = true),
          onTapUp: widget.onTap == null
              ? null
              : (_) => setState(() => pressed = false),
          onTapCancel: () => setState(() => pressed = false),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.icon != null) ...[
                    Icon(widget.icon, size: 18, color: ink),
                    const SizedBox(width: 7),
                  ],
                  Flexible(
                    child: Text(
                      widget.label,
                      style: TextStyle(color: ink, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.color});
  final Widget child;
  final Color? color;
  @override
  Widget build(BuildContext context) => Material(
    color: color ?? Theme.of(context).colorScheme.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(22),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );
}

class Dashboard extends StatelessWidget {
  const Dashboard({
    super.key,
    required this.status,
    required this.engine,
    required this.visible,
    required this.act,
    required this.invoke,
    required this.openDns,
    required this.openSetup,
    required this.showCooldown,
  });
  final Json status;
  final Json engine;
  final bool visible;
  final Future<void> Function(String, [Map<String, dynamic>?]) act;
  final Invoke invoke;
  final VoidCallback openDns;
  final VoidCallback openSetup;
  final VoidCallback showCooldown;

  Future<void> themeSheet(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SheetBody(
        title: 'Visual style',
        children: [
          for (final name in ['cobalt', 'plum', 'clay'])
            ListTile(
              title: Text(cap(name)),
              trailing: engine['theme'] == name
                  ? const Icon(Icons.check_circle)
                  : null,
              onTap: () {
                Navigator.pop(ctx);
                act('configure', {'theme': name});
              },
            ),
        ],
      ),
    );
  }

  Future<void> edit(BuildContext context, [Json? profile]) async {
    final saved = await showModalBottomSheet<Json>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      sheetAnimationStyle: sheetMotion(context),
      builder: (_) => SheetContentMotion(
        child: ProfileEditor(profile: profile, invoke: invoke),
      ),
    );
    if (saved != null) await act('saveProfile', saved);
  }

  Future<void> chooseDns(BuildContext context) async {
    openDns();
  }

  void dnsSheet(BuildContext context, String current) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SheetBody(
        title: 'Private DNS',
        children: [
          Text('Current setting · $current'),
          const SizedBox(height: 12),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('Choose provider'),
            onTap: () {
              Navigator.pop(ctx);
              chooseDns(context);
            },
          ),
          ListTile(
            leading: const Icon(Icons.add_rounded),
            title: const Text('Set up tile'),
            onTap: () {
              Navigator.pop(ctx);
              act('tileSetup', {'tile': 'dns'});
            },
          ),
        ],
      ),
    );
  }

  void cooldownSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      sheetAnimationStyle: sheetMotion(context),
      builder: (ctx) => SheetContentMotion(
        child: SheetBody(
          title: 'Cooldown details',
          children: [
            Text(
              engine['cooldownResult'] as String? ?? 'Ready',
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            const Text(
              'For 60 seconds, Hush attempts to dim the screen, set 60 Hz, prefer LTE, and enable Battery Saver and Data Saver. Cached apps are cleared once when available.',
            ),
            const SizedBox(height: 12),
            ...cooldownDetails(engine),
            if ((engine['cooldownEnded'] as int? ?? 0) > 0) ...[
              const SizedBox(height: 12),
              Text(
                'Battery before · ${batteryTemperatureText(engine['cooldownTempBefore'] as int?)}',
              ),
              Text(
                'Battery after · ${batteryTemperatureText(engine['cooldownTempAfter'] as int?)}',
              ),
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  showCooldown();
                },
                child: const Text('View last result'),
              ),
            ],
            const SizedBox(height: 16),
            HushButton(
              label: 'Set up tile',
              icon: Icons.add,
              onTap: () {
                Navigator.pop(ctx);
                act('tileSetup', {'tile': 'cooldown'});
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final due = engine['cooldownDue'] as int? ?? 0;
    final active = due > DateTime.now().millisecondsSinceEpoch;
    final profiles = (engine['profiles'] as List? ?? [])
        .whereType<Map>()
        .map((p) => Map<String, dynamic>.from(p))
        .toList();
    final scheme = Theme.of(context).colorScheme;
    final dnsMode = engine['dnsMode'] as String?;
    final dnsHost = engine['dnsHost'] as String? ?? '';
    final preferred = engine['dnsPreferred'] as String? ?? '';
    final dnsSelected =
        dnsMode == 'hostname' &&
        dnsHost.isNotEmpty &&
        dnsHost.toLowerCase() == preferred.toLowerCase();
    final dnsLabel = switch (dnsMode) {
      'hostname' => dnsHost.isEmpty ? 'Hostname unavailable' : dnsHost,
      'automatic' => 'Automatic',
      'off' => 'Off',
      _ => (engine['dns'] as String? ?? 'Unavailable').replaceFirst(
        'Hostname · ',
        '',
      ),
    };
    final shizuku = engine['shizuku'] == true
        ? 'Connected'
        : engine['binder'] == true
        ? 'Access needed'
        : 'Disconnected';
    return TickerMode(
      enabled: visible,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(
                  Icons.graphic_eq_rounded,
                  color: scheme.onPrimaryContainer,
                  size: 24,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Hush', style: Theme.of(context).textTheme.titleLarge),
                    Semantics(
                      label: 'Shizuku status: $shizuku',
                      excludeSemantics: true,
                      child: Text(
                        'Shizuku · $shizuku',
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Theme',
                onPressed: () => themeSheet(context),
                icon: const Icon(Icons.palette_outlined),
              ),
              IconButton(
                tooltip: 'Setup',
                onPressed: openSetup,
                icon: const Icon(Icons.tune_rounded),
              ),
            ],
          ),
          const SizedBox(height: 22),
          Text('Tools', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 9),
          DashboardSurface(
            child: Column(
              children: [
                ToolRow(
                  icon: Icons.ac_unit_rounded,
                  title: 'Cooldown',
                  subtitle: active
                      ? 'Running'
                      : (engine['cooldownResult'] == null ||
                                engine['cooldownResult'] == 'Ready'
                            ? '60 seconds'
                            : engine['cooldownResult'] as String),
                  onTap: active ? showCooldown : () => cooldownSheet(context),
                  trailing: HushButton(
                    label: active ? 'Stop' : 'Start',
                    icon: active
                        ? Icons.stop_rounded
                        : Icons.play_arrow_rounded,
                    filled: true,
                    onTap: () => act(active ? 'cooldownStop' : 'cooldownStart'),
                  ),
                ),
                if (active && visible)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                    child: CooldownProgress(due: due),
                  ),
                Divider(height: 1, color: scheme.outlineVariant),
                ToolRow(
                  icon: Icons.shield_outlined,
                  title: 'Private DNS',
                  subtitle: dnsLabel,
                  onTap: () => dnsSheet(context, dnsLabel),
                  trailing: Semantics(
                    label: 'Use selected Private DNS provider',
                    child: Switch(
                      value: dnsSelected,
                      onChanged: (_) => engine['dnsPermission'] == true
                          ? act('dnsToggle')
                          : openSetup(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Automations',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: 'New automation',
                onPressed: () => edit(context),
                icon: const Icon(Icons.add_rounded),
              ),
            ],
          ),
          const SizedBox(height: 5),
          if (profiles.isEmpty)
            DashboardSurface(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: const Text('No automations yet. Use + to create one.'),
              ),
            ),
          for (int i = 0; i < profiles.length; i++) ...[
            ProfileCard(
              profile: profiles[i],
              index: i,
              count: profiles.length,
              edit: () => edit(context, profiles[i]),
              act: act,
            ),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 14),
          BatteryControl(threshold: engine['threshold'] as int? ?? 0, act: act),
          const SizedBox(height: 12),
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                icon: const Icon(Icons.info_outline),
                label: const Text('Schedule details'),
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  builder: (_) => SheetBody(
                    title: 'Schedule details',
                    children: [
                      Text(
                        'Schedule · ${engine['scheduleResult'] ?? 'Unavailable'}',
                      ),
                      if ((engine['scheduleNext'] as int? ?? 0) > 0)
                        Text(
                          'Next boundary · ${dateTimeText(engine['scheduleNext'] as int)}',
                        ),
                      Text(
                        engine['lastBoundary'] as String? ??
                            'No callback recorded',
                      ),
                      if ((engine['engineStatus'] as String? ?? '').isNotEmpty)
                        Text(engine['engineStatus'] as String),
                    ],
                  ),
                ),
              ),
              TextButton.icon(
                icon: const Icon(Icons.alarm),
                label: const Text('Alarm test'),
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  showDragHandle: true,
                  builder: (_) => AlarmSheet(status: status, act: act),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class DashboardSurface extends StatelessWidget {
  const DashboardSurface({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class ToolRow extends StatelessWidget {
  const ToolRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    required this.trailing,
  });
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 340 ||
            MediaQuery.textScalerOf(context).scale(16) > 21;
        final content = InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Icon(icon, color: scheme.onSurfaceVariant, size: 23),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                            color: scheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                      Text(
                        subtitle,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: stacked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    content,
                    Padding(
                      padding: const EdgeInsets.only(left: 35, bottom: 10),
                      child: trailing,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: content),
                    const SizedBox(width: 8),
                    trailing,
                  ],
                ),
        );
      },
    );
  }
}

class BatteryControl extends StatefulWidget {
  const BatteryControl({super.key, required this.threshold, required this.act});
  final int threshold;
  final Future<void> Function(String, [Map<String, dynamic>?]) act;
  @override
  State<BatteryControl> createState() => _BatteryControlState();
}

class _BatteryControlState extends State<BatteryControl> {
  late double value = widget.threshold == 0 ? 20 : widget.threshold.toDouble();
  @override
  void didUpdateWidget(covariant BatteryControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.threshold != oldWidget.threshold && widget.threshold != 0) {
      value = widget.threshold.toDouble();
    }
  }

  @override
  Widget build(BuildContext context) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            'Low battery',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          subtitle: Text(
            widget.threshold == 0
                ? 'LTE threshold off'
                : 'LTE at ' + value.round().toString() + '%',
          ),
          value: widget.threshold != 0,
          onChanged: (on) =>
              widget.act('configure', {'threshold': on ? value.round() : 0}),
        ),
        if (widget.threshold != 0)
          Slider(
            value: value,
            min: 15,
            max: 30,
            divisions: 15,
            label: value.round().toString() + '%',
            onChanged: (v) => setState(() => value = v),
            onChangeEnd: (v) =>
                widget.act('configure', {'threshold': v.round()}),
          ),
        const Text('Switching may be delayed while Hush is closed.'),
      ],
    ),
  );
}

String dateTimeText(int millis) {
  final d = DateTime.fromMillisecondsSinceEpoch(millis);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

List<Widget> cooldownDetails(Json engine) {
  try {
    final rows =
        jsonDecode(engine['cooldownDetails'] as String? ?? '[]') as List;
    return [
      for (final row in rows)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '${row['setting']} · ${row['result']}',
            style: const TextStyle(fontSize: 13),
          ),
        ),
    ];
  } catch (_) {
    return [];
  }
}

class SettingsLanding extends StatelessWidget {
  const SettingsLanding({super.key, required this.onOpen});
  final void Function(String) onOpen;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Hush settings')),
    body: ListView(
      children: [
        ListTile(
          leading: const Icon(Icons.dns_outlined),
          title: const Text('Private DNS'),
          onTap: () => onOpen('dns'),
        ),
        ListTile(
          leading: const Icon(Icons.ac_unit_rounded),
          title: const Text('Cooldown details'),
          onTap: () => onOpen('cooldown'),
        ),
      ],
    ),
  );
}

class CooldownSettingsPage extends StatelessWidget {
  const CooldownSettingsPage({
    super.key,
    required this.engine,
    required this.act,
    required this.viewResult,
  });
  final ValueListenable<Json> engine;
  final Future<void> Function(String, [Json?]) act;
  final VoidCallback viewResult;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Cooldown details')),
    body: ValueListenableBuilder<Json>(
      valueListenable: engine,
      builder: (context, data, _) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            data['cooldownResult'] as String? ?? 'Ready',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          const Text(
            'For 60 seconds, Hush attempts to dim the screen, set 60 Hz, prefer LTE, and enable Battery Saver and Data Saver. Cached apps are cleared once when available.',
          ),
          const SizedBox(height: 12),
          ...cooldownDetails(data),
          if ((data['cooldownEnded'] as int? ?? 0) > 0) ...[
            const SizedBox(height: 12),
            Text(
              'Battery before · ${batteryTemperatureText(data['cooldownTempBefore'] as int?)}',
            ),
            Text(
              'Battery after · ${batteryTemperatureText(data['cooldownTempAfter'] as int?)}',
            ),
            TextButton(
              onPressed: viewResult,
              child: const Text('View last result'),
            ),
          ],
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: () => act('tileSetup', {'tile': 'cooldown'}),
            child: const Text('Set up tile'),
          ),
        ],
      ),
    ),
  );
}

String batteryTemperatureText(int? tenths) =>
    tenths == null ? 'Unavailable' : '${(tenths / 10).toStringAsFixed(1)} °C';

class CooldownExperience extends StatefulWidget {
  const CooldownExperience({
    super.key,
    required this.engine,
    required this.active,
    required this.onClose,
    required this.onStop,
    this.feedback,
  });
  final Json engine;
  final bool active;
  final VoidCallback onClose;
  final VoidCallback onStop;
  final String? feedback;

  @override
  State<CooldownExperience> createState() => _CooldownExperienceState();
}

class _CooldownExperienceState extends State<CooldownExperience>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );
  Timer? clock;
  bool started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    updateClock();
  }

  void updateClock() {
    clock?.cancel();
    if (widget.active) {
      clock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!started) {
      started = true;
      if (MediaQuery.disableAnimationsOf(context)) {
        entrance.value = 1;
      } else {
        entrance.forward();
      }
    } else if (MediaQuery.disableAnimationsOf(context)) {
      entrance.value = 1;
    }
  }

  @override
  void didUpdateWidget(CooldownExperience oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) updateClock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      updateClock();
      if (mounted) setState(() {});
    } else {
      clock?.cancel();
      entrance.stop();
      entrance.value = 1;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    clock?.cancel();
    entrance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final due = widget.engine['cooldownDue'] as int? ?? 0;
    final seconds =
        ((due - DateTime.now().millisecondsSinceEpoch).clamp(0, 60000) / 1000)
            .ceil();
    final before = batteryTemperatureText(
      widget.engine['cooldownTempBefore'] as int?,
    );
    final after = batteryTemperatureText(
      widget.engine['cooldownTempAfter'] as int?,
    );
    final finishing = widget.engine['cooldownFinishing'] == true;
    final reason = switch (widget.engine['cooldownEndReason']) {
      'stopped' => 'Stopped',
      'completed' => 'Finished',
      'unavailable' => 'Could not apply temporary changes',
      _ => 'Last result',
    };
    return Material(
      color: colors.surface,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: widget.active
                        ? 'Minimize cooldown'
                        : 'Close result',
                    onPressed: widget.onClose,
                    icon: Icon(
                      widget.active
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.close_rounded,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Cooldown',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: (constraints.maxHeight - 24).clamp(
                        0,
                        double.infinity,
                      ),
                    ),
                    child: Center(
                      child: AnimatedBuilder(
                        animation: entrance,
                        builder: (context, child) {
                          final t = Curves.easeOutCubic.transform(
                            entrance.value,
                          );
                          return Opacity(
                            opacity: t,
                            child: Transform.translate(
                              offset: Offset(0, 14 * (1 - t)),
                              child: child,
                            ),
                          );
                        },
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 168,
                              height: 168,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  SizedBox.expand(
                                    child: TweenAnimationBuilder<double>(
                                      tween: Tween(
                                        end: widget.active ? seconds / 60 : 1,
                                      ),
                                      duration: motion(context, 240),
                                      curve: Curves.easeOut,
                                      builder: (_, value, _) =>
                                          CircularProgressIndicator(
                                            value: value,
                                            strokeWidth: 5,
                                            backgroundColor:
                                                colors.surfaceContainerHighest,
                                            color: colors.primary,
                                          ),
                                    ),
                                  ),
                                  Container(
                                    width: 132,
                                    height: 132,
                                    decoration: BoxDecoration(
                                      color: colors.primaryContainer,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      Icons.ac_unit_rounded,
                                      size: 70,
                                      color: colors.onPrimaryContainer,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 24),
                            AnimatedSwitcher(
                              duration: motion(context, 220),
                              child: Column(
                                key: ValueKey(widget.active),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Semantics(
                                    header: true,
                                    child: Text(
                                      widget.active
                                          ? '$seconds seconds remaining'
                                          : reason,
                                      textAlign: TextAlign.center,
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineSmall,
                                    ),
                                  ),
                                  if (!widget.active) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      finishing
                                          ? 'Restoration pending'
                                          : (widget.engine['cooldownResult']
                                                    as String? ??
                                                'Result unavailable'),
                                      textAlign: TextAlign.center,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(height: 20),
                            Text(
                              'Battery temperature',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 6),
                            Text('Before · $before'),
                            Text(
                              'After · ${widget.active ? 'Pending' : after}',
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.feedback != null)
                    Semantics(liveRegion: true, child: Text(widget.feedback!)),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: widget.active ? widget.onStop : widget.onClose,
                      icon: Icon(
                        widget.active
                            ? Icons.stop_rounded
                            : Icons.check_rounded,
                      ),
                      label: Text(widget.active ? 'Stop' : 'Done'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CooldownProgress extends StatefulWidget {
  const CooldownProgress({super.key, required this.due});
  final int due;
  @override
  State<CooldownProgress> createState() => _CooldownProgressState();
}

class _CooldownProgressState extends State<CooldownProgress> {
  Timer? timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final remaining = (widget.due - DateTime.now().millisecondsSinceEpoch)
        .clamp(0, 60000);
    final seconds = (remaining / 1000).ceil();
    final fraction = remaining / 60000;
    return Semantics(
      label: 'Cooldown remaining',
      value: '$seconds seconds',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$seconds seconds remaining',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            TweenAnimationBuilder<double>(
              tween: Tween(end: fraction),
              duration: motion(context, 800),
              builder: (_, value, _) => LinearProgressIndicator(value: value),
            ),
          ],
        ),
      ),
    );
  }
}

const dayNames = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
const fullDays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
String cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
String daySummary(int mask) => mask == 127
    ? 'Every day'
    : mask == 31
    ? 'Weekdays'
    : mask == 96
    ? 'Weekends'
    : [
        for (int i = 0; i < 7; i++)
          if (mask & (1 << i) != 0) fullDays[i].substring(0, 3),
      ].join(', ');
String timeText(int n) =>
    '${(n ~/ 60).toString().padLeft(2, '0')}:${(n % 60).toString().padLeft(2, '0')}';
String ruleSummary(Json p) => [
  if (p['silent'] != 'keep')
    'Ringer ${switch (p['silent']) {
      'on' => 'Silent',
      'off' => 'Ring',
      'vibrate' => 'Vibrate',
      _ => 'Unavailable',
    }}',
  if (p['network'] != 'keep') (p['network'] as String).toUpperCase(),
  if (p['limiter'] != 'keep') 'App limits ${p['limiter']}',
].join(' · ');

class ProfileCard extends StatelessWidget {
  const ProfileCard({
    super.key,
    required this.profile,
    required this.index,
    required this.count,
    required this.edit,
    required this.act,
  });
  final Json profile;
  final int index, count;
  final VoidCallback edit;
  final Future<void> Function(String, [Map<String, dynamic>?]) act;

  void editAction(String action, [int? delta]) => act('editProfile', {
    'id': profile['id'] as String,
    'action': action,
    if (delta != null) 'delta': delta,
  });

  void details(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SheetBody(
        title: profile['name'] as String,
        children: [
          Text(profile['outcome'] as String? ?? 'No action recorded'),
          if ((profile['nextBoundary'] as int? ?? 0) > 0)
            Text(
              'Next boundary · ${dateTimeText(profile['nextBoundary'] as int)}',
            ),
          if (profile['silent'] != 'keep' && profile['silent'] != null) ...[
            Text(
              'Notification Policy access · ${profile['policyAccess'] == true ? 'Granted' : 'Required'}',
            ),
            if (profile['policyAccess'] != true)
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  act('policySettings');
                },
                child: const Text('Grant Notification Policy access'),
              ),
          ],
        ],
      ),
    );
  }

  void confirmDelete(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SheetBody(
        title: 'Delete automation?',
        children: [
          Text('Delete ${profile['name']}?'),
          const SizedBox(height: 12),
          HushButton(
            label: 'Delete',
            onTap: () {
              Navigator.pop(ctx);
              editAction('delete');
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final manual = profile['manual'] == true;
    final scheduled = profile['scheduled'] == true;
    final rules = ruleSummary(profile);
    final scheme = Theme.of(context).colorScheme;
    return DashboardSurface(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    profile['name'] as String,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                Semantics(
                  label: 'Enable ${profile['name']}',
                  child: Switch(
                    value: profile['enabled'] == true,
                    onChanged: (_) => editAction('toggle'),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Profile options',
                  onSelected: (v) {
                    if (v == 'edit') {
                      edit();
                    } else if (v == 'details') {
                      details(context);
                    } else if (v == 'up') {
                      editAction('move', -1);
                    } else if (v == 'down') {
                      editAction('move', 1);
                    } else if (v == 'delete') {
                      confirmDelete(context);
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('Edit')),
                    const PopupMenuItem(
                      value: 'details',
                      child: Text('Details'),
                    ),
                    if (index > 0)
                      const PopupMenuItem(value: 'up', child: Text('Move up')),
                    if (index + 1 < count)
                      const PopupMenuItem(
                        value: 'down',
                        child: Text('Move down'),
                      ),
                    const PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                ),
              ],
            ),
            Text(
              '${daySummary(profile['days'] as int)} · ${timeText(profile['start'] as int)} – ${timeText(profile['end'] as int)}',
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            Text(
              rules.isEmpty ? 'Leave unchanged' : rules,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (profile['hasRules'] == false)
              Text(
                'No rules selected. Edit this profile to use it.',
                style: TextStyle(color: scheme.error),
              ),
            if (profile['silent'] != 'keep' &&
                profile['silent'] != null &&
                profile['policyAccess'] != true)
              TextButton(
                onPressed: () => act('policySettings'),
                child: const Text('Grant Notification Policy access'),
              ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: () => editAction(manual ? 'stop' : 'run'),
                  icon: Icon(
                    manual ? Icons.stop_rounded : Icons.play_arrow_rounded,
                  ),
                  label: Text(manual ? 'Stop' : 'Run now'),
                ),
                if (manual || scheduled)
                  Text(
                    [
                      if (manual) 'Manual',
                      if (scheduled) 'Scheduled',
                    ].join(' + '),
                    style: TextStyle(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class SheetBody extends StatelessWidget {
  const SheetBody({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 14),
            ...children,
          ],
        ),
      ),
    ),
  );
}

class SetupScreen extends StatefulWidget {
  const SetupScreen({
    super.key,
    required this.status,
    required this.engine,
    required this.act,
    required this.finish,
  });
  final Json status, engine;
  final Future<void> Function(String, [Map<String, dynamic>?]) act;
  final Future<void> Function() finish;
  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  int step = 0;
  Future<void> grantDns() async {
    final consent = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SheetBody(
        title: 'Allow DNS control',
        children: [
          const Text(
            'Grant Hush WRITE_SECURE_SETTINGS through Shizuku. This allows the DNS tile to work when Shizuku is stopped.',
          ),
          const SizedBox(height: 14),
          HushButton(
            label: 'Grant permission',
            filled: true,
            onTap: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (consent == true && mounted) await widget.act('dnsGrant');
  }

  Widget item(String title, String state, String action, VoidCallback tap) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(state),
              const SizedBox(height: 8),
              HushButton(label: action, onTap: tap),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final e = widget.engine;
    final titles = ['Alarms & alerts', 'Shizuku', 'Rule access'];
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            children: [
              Text(
                'Hush setup',
                style: Theme.of(context).textTheme.headlineLarge,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  for (int i = 0; i < 3; i++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: Container(
                          height: 5,
                          decoration: BoxDecoration(
                            color: i <= step
                                ? Theme.of(context).colorScheme.primary
                                : const Color(0xffdcdad4),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Text(
                'Step ' + (step + 1).toString() + ' of 3',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              AnimatedSwitcher(
                duration: motion(context, 170),
                child: Text(
                  titles[step],
                  key: ValueKey(step),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: 14),
              if (step == 0) ...[
                const Text(
                  'Exact alarms run scheduled rules. Alerts report a test or completed Cooldown.',
                ),
                const SizedBox(height: 12),
                item(
                  'Exact alarm access',
                  e['alarmAccess'] == true ? 'Granted' : 'Required',
                  'Open alarm settings',
                  () => widget.act('alarmSettings'),
                ),
                item(
                  'Alarm alerts',
                  e['alertState'] as String? ?? 'Unavailable',
                  'Set up alarm alerts',
                  () => widget.act('alarmAlerts'),
                ),
              ],
              if (step == 1) ...[
                const Text(
                  'Start Shizuku using its normal setup, then grant Hush access.',
                ),
                const SizedBox(height: 12),
                item(
                  'Shizuku connection',
                  e['shizuku'] == true
                      ? 'Connected and granted'
                      : e['binder'] == true
                      ? 'Connected · permission required'
                      : 'Disconnected',
                  'Start or open Shizuku',
                  () => widget.act('openShizuku'),
                ),
                HushButton(
                  label: 'Grant Shizuku access',
                  onTap: e['binder'] == true
                      ? () => widget.act('shizukuPermission')
                      : null,
                ),
              ],
              if (step == 2) ...[
                const Text(
                  'Each permission is optional. You can return to Setup later.',
                ),
                const SizedBox(height: 12),
                item(
                  'Notification Policy Access',
                  e['policyAccess'] == true
                      ? 'Granted'
                      : 'Required for ringer rules',
                  'Open policy settings',
                  () => widget.act('policySettings'),
                ),
                item(
                  'Phone state',
                  e['simAccess'] == true
                      ? 'Granted'
                      : 'Required for cellular rules',
                  'Request phone access',
                  () => widget.act('simPermission'),
                ),
                item(
                  'Private DNS',
                  e['dnsPermission'] == true
                      ? 'Permission granted'
                      : 'Optional one-time Shizuku grant',
                  'Grant DNS permission',
                  e['shizuku'] == true && e['dnsPermission'] != true
                      ? grantDns
                      : () {},
                ),
              ],
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Row(
              children: [
                if (step > 0)
                  IconButton(
                    tooltip: 'Previous step',
                    onPressed: () => setState(() => step--),
                    icon: const Icon(Icons.arrow_back),
                  ),
                TextButton(
                  onPressed: widget.finish,
                  child: const Text('Skip setup'),
                ),
                const Spacer(),
                HushButton(
                  label: step == 2 ? 'Finish' : 'Next',
                  filled: true,
                  onTap: () =>
                      step == 2 ? widget.finish() : setState(() => step++),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class WizardPageMotion extends StatefulWidget {
  const WizardPageMotion({
    super.key,
    required this.pageKey,
    required this.direction,
    required this.duration,
    required this.child,
  });

  final String pageKey;
  final int direction;
  final Duration duration;
  final Widget child;

  @override
  State<WizardPageMotion> createState() => _WizardPageMotionState();
}

class _WizardPageMotionState extends State<WizardPageMotion>
    with SingleTickerProviderStateMixin {
  static const _distance = .12;
  static const _curve = Cubic(.18, .85, .25, 1);
  late final _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: 1,
  );
  Widget? _outgoing;
  String? _outgoingKey;
  double _entryOffset = 0;
  double _exitStartOffset = 0;
  double _exitStartOpacity = 1;
  double _exitOffset = 0;

  @override
  void didUpdateWidget(WizardPageMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = widget.duration;
    if (oldWidget.pageKey == widget.pageKey) {
      if (widget.duration == Duration.zero) {
        _controller.value = 1;
        _outgoing = null;
      }
      return;
    }
    final progress = _curve.transform(_controller.value);
    _exitStartOffset = _entryOffset * (1 - progress);
    _exitStartOpacity = const Interval(
      0,
      .8,
      curve: Curves.easeOut,
    ).transform(_controller.value);
    _outgoing = oldWidget.child;
    _outgoingKey = oldWidget.pageKey;
    _entryOffset = widget.direction * _distance;
    _exitOffset = -widget.direction * _distance;
    if (widget.duration == Duration.zero) {
      _controller.value = 1;
      _outgoing = null;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget layer(
    String key,
    Widget child,
    double offset,
    double opacity, {
    required bool active,
  }) => Positioned.fill(
    key: ValueKey(key),
    child: IgnorePointer(
      ignoring: !active,
      child: ExcludeFocus(
        excluding: !active,
        child: ExcludeSemantics(
          excluding: !active,
          child: FractionalTranslation(
            translation: Offset(offset, 0),
            child: Opacity(opacity: opacity.clamp(0.0, 1.0), child: child),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, _) {
      final progress = _curve.transform(_controller.value);
      final incomingOpacity = const Interval(
        0,
        .8,
        curve: Curves.easeOut,
      ).transform(_controller.value);
      final outgoingFade = const Interval(
        0,
        .65,
        curve: Curves.easeOut,
      ).transform(_controller.value);
      return Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          if (_outgoing != null && _controller.value < 1)
            layer(
              _outgoingKey!,
              _outgoing!,
              _exitStartOffset + (_exitOffset - _exitStartOffset) * progress,
              _exitStartOpacity * (1 - outgoingFade),
              active: false,
            ),
          layer(
            widget.pageKey,
            widget.child,
            _entryOffset * (1 - progress),
            incomingOpacity,
            active: true,
          ),
        ],
      );
    },
  );
}

class ProfileEditor extends StatefulWidget {
  const ProfileEditor({super.key, this.profile, required this.invoke});
  final Json? profile;
  final Invoke invoke;
  @override
  State<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<ProfileEditor> {
  static const rules = {
    'silent': (
      'Silent Mode',
      'Set the ringer to silent, vibrate, or ring.',
      Icons.volume_off_outlined,
    ),
    'network': (
      'Smart 5G / LTE',
      'Prefer 5G or use LTE on the data SIM.',
      Icons.network_cell,
    ),
    'limiter': (
      'App Limiter',
      'Limit background activity for selected apps.',
      Icons.apps_outlined,
    ),
  };
  static const options = {
    'silent': {'on': 'Silent', 'vibrate': 'Vibrate', 'off': 'Ring'},
    'network': {'5g': 'Prefer 5G', 'lte': 'Use LTE'},
    'limiter': {'on': 'Limit apps', 'off': 'Lift limits'},
  };
  late final TextEditingController name;
  late int days, start, end;
  late Set<String> selected, apps;
  late Map<String, String> values;
  int step = 0;
  int direction = 1;
  String? error;

  List<String> get steps => [
    'rules',
    ...rules.keys.where(selected.contains),
    'schedule',
    'review',
  ];
  String get current => steps[step];

  @override
  void initState() {
    super.initState();
    final p = widget.profile ?? {};
    name = TextEditingController(text: p['name'] as String? ?? '');
    days = p['days'] as int? ?? 127;
    start = p['start'] as int? ?? 22 * 60 + 30;
    end = p['end'] as int? ?? 7 * 60;
    values = {
      'silent': p['silent'] as String? ?? 'on',
      'network': p['network'] as String? ?? 'lte',
      'limiter': p['limiter'] as String? ?? 'on',
    };
    selected = {
      for (final key in rules.keys)
        if (p[key] != null && p[key] != 'keep') key,
    };
    for (final key in rules.keys) {
      if (!options[key]!.containsKey(values[key])) {
        values[key] = options[key]!.keys.first;
      }
    }
    apps = (p['apps'] as List? ?? []).cast<String>().toSet();
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> pickTime(bool isStart) async {
    final n = isStart ? start : end;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: n ~/ 60, minute: n % 60),
    );
    if (picked != null && mounted) {
      setState(() {
        if (isStart) {
          start = picked.hour * 60 + picked.minute;
        } else {
          end = picked.hour * 60 + picked.minute;
        }
        error = null;
      });
    }
  }

  Future<void> pickApps() async {
    final picked = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => AppPicker(invoke: widget.invoke, selected: apps),
    );
    if (picked != null && mounted)
      setState(() {
        apps = picked;
        error = null;
      });
  }

  Json get payload => {
    if (widget.profile != null) 'id': widget.profile!['id'],
    'name': name.text.trim(),
    'days': days,
    'start': start,
    'end': end,
    'enabled': widget.profile?['enabled'] ?? true,
    for (final key in rules.keys)
      key: selected.contains(key) ? values[key] : 'keep',
    'apps': apps.toList(),
  };

  void move(int delta) {
    if (delta > 0) {
      String? problem;
      if (current == 'rules' && selected.isEmpty) {
        problem = 'Choose at least one rule to continue.';
      } else if (current == 'limiter' &&
          values['limiter'] == 'on' &&
          apps.isEmpty) {
        problem = 'Select at least one app to limit.';
      } else if (current == 'schedule' && (days == 0 || start == end)) {
        problem = 'Choose at least one day and different start and end times.';
      } else if (current == 'review' && name.text.trim().isEmpty) {
        problem = 'Enter a name for this automation.';
      }
      if (problem != null) {
        setState(() => error = problem);
        return;
      }
      if (current == 'review') {
        Navigator.pop(context, payload);
        return;
      }
    }
    FocusScope.of(context).unfocus();
    setState(() {
      direction = delta.sign;
      step += delta;
      error = null;
    });
  }

  Widget ruleCard(String key) {
    final rule = rules[key]!;
    final checked = selected.contains(key);
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: checked ? colors.primaryContainer : colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: checked ? colors.primary : colors.outlineVariant,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => setState(() {
            if (checked) {
              selected.remove(key);
            } else {
              selected.add(key);
            }
            error = null;
          }),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Icon(rule.$3, color: colors.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        rule.$1,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 3),
                      Text(rule.$2),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  checked ? Icons.check_circle : Icons.circle_outlined,
                  color: colors.primary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> page() {
    final key = current;
    if (key == 'rules')
      return [
        Text('Choose rules', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 6),
        const Text('Select the controls this automation should change.'),
        const SizedBox(height: 16),
        for (final id in rules.keys) ruleCard(id),
      ];
    if (rules.containsKey(key))
      return [
        Text(rules[key]!.$1, style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 6),
        Text(rules[key]!.$2),
        const SizedBox(height: 16),
        for (final option in options[key]!.entries)
          RadioOption(
            label: option.value,
            selected: values[key] == option.key,
            onTap: () => setState(() {
              values[key] = option.key;
              error = null;
            }),
          ),
        if (key == 'limiter' && values[key] == 'on') ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: pickApps,
            icon: const Icon(Icons.apps),
            label: Text('Select apps (${apps.length})'),
          ),
        ],
      ];
    if (key == 'schedule')
      return [
        Text('Schedule', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 6),
        const Text('Choose when the selected rules should run.'),
        const SizedBox(height: 16),
        Text('Days', style: Theme.of(context).textTheme.titleMedium),
        Wrap(
          spacing: 6,
          children: [
            for (final preset in [
              ('Every day', 127),
              ('Weekdays', 31),
              ('Weekends', 96),
            ])
              ChoiceChip(
                label: Text(preset.$1),
                selected: days == preset.$2,
                onSelected: (_) => setState(() => days = preset.$2),
              ),
          ],
        ),
        Wrap(
          spacing: 4,
          children: [
            for (int i = 0; i < 7; i++)
              Semantics(
                label: fullDays[i],
                child: ChoiceChip(
                  label: Text(dayNames[i]),
                  selected: days & (1 << i) != 0,
                  onSelected: (_) => setState(() => days ^= 1 << i),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => pickTime(true),
              icon: const Icon(Icons.schedule),
              label: Text('Start ${timeText(start)}'),
            ),
            OutlinedButton.icon(
              onPressed: () => pickTime(false),
              icon: const Icon(Icons.schedule),
              label: Text('End ${timeText(end)}'),
            ),
          ],
        ),
        if (end < start)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Ends the following day.'),
          ),
      ];
    return [
      Text('Name and review', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 14),
      TextField(
        controller: name,
        maxLength: 32,
        decoration: const InputDecoration(labelText: 'Name'),
      ),
      const SizedBox(height: 8),
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${daySummary(days)} · ${timeText(start)} – ${timeText(end)}'),
            const SizedBox(height: 8),
            for (final id in rules.keys.where(selected.contains))
              Text('${rules[id]!.$1} · ${options[id]![values[id]]}'),
            if (selected.contains('limiter') && values['limiter'] == 'on')
              Text('${apps.length} app(s) selected'),
          ],
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: FractionallySizedBox(
      heightFactor: .92,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.profile == null ? 'New automation' : 'Edit automation',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: (step + 1) / steps.length),
              const SizedBox(height: 6),
              Text(
                'Step ${step + 1} of ${steps.length}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Expanded(
                child: WizardPageMotion(
                  pageKey: current,
                  direction: direction,
                  duration: motion(context, 300),
                  child: SingleChildScrollView(
                    key: ValueKey(current),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ...page(),
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () =>
                          step == 0 ? Navigator.pop(context) : move(-1),
                      child: Text(step == 0 ? 'Cancel' : 'Back'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => move(1),
                      child: Text(
                        current == 'review' ? 'Save automation' : 'Next',
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class RadioOption extends StatelessWidget {
  const RadioOption({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    leading: Icon(
      selected ? Icons.radio_button_checked : Icons.radio_button_off,
    ),
    onTap: onTap,
  );
}

class AppPicker extends StatefulWidget {
  const AppPicker({super.key, required this.invoke, required this.selected});
  final Invoke invoke;
  final Set<String> selected;
  @override
  State<AppPicker> createState() => _AppPickerState();
}

class _AppPickerState extends State<AppPicker> {
  late final Future<dynamic> list = widget.invoke('apps');
  late final Set<String> selected = {...widget.selected};
  String query = '';
  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .85,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                decoration: const InputDecoration(
                  labelText: 'Search installed apps',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (v) => setState(() => query = v.toLowerCase()),
              ),
            ),
            Expanded(
              child: FutureBuilder<dynamic>(
                future: list,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done)
                    return const Center(child: CircularProgressIndicator());
                  if (!snapshot.hasData)
                    return const Center(child: Text('Apps unavailable'));
                  final apps = (snapshot.data as List)
                      .map((e) => Map<String, dynamic>.from(e as Map))
                      .where(
                        (a) =>
                            (a['label'].toString() +
                                    ' ' +
                                    a['package'].toString())
                                .toLowerCase()
                                .contains(query),
                      )
                      .toList();
                  if (apps.isEmpty)
                    return const Center(child: Text('No matching apps'));
                  return ListView.builder(
                    itemCount: apps.length,
                    itemBuilder: (_, i) {
                      final pkg = apps[i]['package'] as String;
                      return CheckboxListTile(
                        value: selected.contains(pkg),
                        title: Text(apps[i]['label'] as String),
                        onChanged: (v) => setState(() {
                          if (v == true)
                            selected.add(pkg);
                          else
                            selected.remove(pkg);
                        }),
                      );
                    },
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: HushButton(
                label: 'Done (' + selected.length.toString() + ')',
                filled: true,
                onTap: () => Navigator.pop(context, selected),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class AlarmSheet extends StatefulWidget {
  const AlarmSheet({super.key, required this.status, required this.act});
  final Json status;
  final Future<void> Function(String, [Map<String, dynamic>?]) act;
  @override
  State<AlarmSheet> createState() => _AlarmSheetState();
}

class _AlarmSheetState extends State<AlarmSheet> {
  late Json data = widget.status;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    scheduleUpdate();
  }

  void scheduleUpdate() {
    timer?.cancel();
    final wait =
        (data['testDue'] as int? ?? 0) - DateTime.now().millisecondsSinceEpoch;
    if (wait > 0) timer = Timer(Duration(milliseconds: wait + 200), load);
  }

  Future<void> load() async {
    final s = await _channel.invokeMapMethod<String, dynamic>('status');
    if (mounted && s != null) {
      setState(() => data = s);
      scheduleUpdate();
    }
  }

  Future<void> action(String method) async {
    await widget.act(method);
    if (mounted) await load();
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final due = data['testDue'] as int? ?? 0;
    final overdue = due > 0 && due <= DateTime.now().millisecondsSinceEpoch;
    return SheetBody(
      title: 'Alarm test',
      children: [
        Text(
          'Exact access · ' +
              (data['exactAllowed'] == true ? 'Granted' : 'Required'),
        ),
        Text(
          'Test · ' +
              (overdue
                  ? 'Overdue · no delivery recorded'
                  : due > 0 && data['alarmResult'] == 'Scheduled'
                  ? 'Pending'
                  : data['alarmResult'].toString()),
        ),
        Text('Alarm alerts · ' + data['alertState'].toString()),
        Text('Last alert · ' + data['alertResult'].toString()),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            HushButton(
              label: 'Alarm alerts',
              onTap: () => action('alarmAlerts'),
            ),
            if (data['exactAllowed'] != true)
              HushButton(
                label: 'Alarm settings',
                onTap: () => action('alarmSettings'),
              ),
            if (due == 0 && data['exactAllowed'] == true)
              HushButton(
                label: 'Schedule 60 s test',
                onTap: () => action('arm'),
              ),
            if (due > 0)
              HushButton(label: 'Cancel test', onTap: () => action('cancel')),
          ],
        ),
      ],
    );
  }
}

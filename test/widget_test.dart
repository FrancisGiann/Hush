import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hush_preflight/main.dart';
import 'package:hush_preflight/dns_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('app.hush/preflight');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  late Json status;
  late Json engine;

  setUp(() {
    calls.clear();
    engine = {
      'theme': 'cobalt',
      'profiles': <dynamic>[],
      'threshold': 0,
      'battery': 80,
      'cooldownDue': 0,
      'cooldownResult': 'Ready',
      'cachedResult': 'Not requested',
      'engineStatus': 'No settings pending',
      'dns': 'Off',
      'dnsPermission': false,
      'policyAccess': false,
      'simAccess': false,
      'alarmAccess': true,
      'alertState': 'Permission required',
      'shizuku': false,
      'binder': false,
    };
    status = {
      'setupDone': false,
      'engine': engine,
      'testDue': 0,
      'alarmResult': 'Not tested',
      'alertState': 'Permission required',
      'alertResult': 'Not tested',
      'exactAllowed': true,
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'status':
          return status;
        case 'setupComplete':
          status['setupDone'] = true;
          return null;
        case 'ackNavigation':
          if ((status['navigation'] as Map?)?['id'] ==
              (call.arguments as Map)['id']) {
            status.remove('navigation');
          }
          return null;
        case 'dnsProfileSave':
          return 'Provider saved';
        case 'configure':
          engine.addAll(Map<String, dynamic>.from(call.arguments as Map));
          return null;
        case 'saveProfile':
          return null;
        case 'cooldownStart':
          final now = DateTime.now().millisecondsSinceEpoch;
          engine.addAll({
            'cooldownStarted': now,
            'cooldownDue': now + 60000,
            'cooldownEnded': 0,
            'cooldownTempBefore': 327,
            'cooldownTempAfter': null,
            'cooldownResult': 'Active',
          });
          return null;
        case 'cooldownStop':
          engine.addAll({
            'cooldownDue': 0,
            'cooldownEnded': DateTime.now().millisecondsSinceEpoch,
            'cooldownTempAfter': null,
            'cooldownEndReason': 'stopped',
            'cooldownFinishing': true,
            'cooldownResult': 'Restoration pending',
          });
          return null;
        case 'apps':
          return <dynamic>[
            {'label': 'Example app', 'package': 'com.example.app'},
          ];
        case 'arm':
          status['testDue'] = DateTime.now().millisecondsSinceEpoch + 60000;
          status['alarmResult'] = 'Scheduled';
          return 'Alarm scheduled';
        case 'cancel':
          status['testDue'] = 0;
          status['alarmResult'] = 'Cancelled';
          return 'Alarm cancelled';
      }
      return null;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('First launch setup can be skipped and reopened', (tester) async {
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    expect(find.text('Alarms & alerts'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Shizuku'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Rule access'), findsOneWidget);
    await tester.tap(find.text('Finish'));
    await tester.pumpAndSettle();
    expect(calls.any((c) => c.method == 'setupComplete'), isTrue);
    expect(find.text('Automations'), findsOneWidget);
    await tester.tap(find.byTooltip('Setup'));
    await tester.pumpAndSettle();
    expect(find.text('Alarms & alerts'), findsOneWidget);
  });

  testWidgets('Wizard pages move in the navigation direction', (tester) async {
    var page = 'First';
    var direction = 1;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return Center(
                child: SizedBox(
                  width: 300,
                  height: 200,
                  child: WizardPageMotion(
                    pageKey: page,
                    direction: direction,
                    duration: motion(context, 300),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Text(page),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    final origin = tester.getTopLeft(find.text('First')).dx;
    update(() => page = 'Second');
    await tester.pump();
    expect(tester.getTopLeft(find.text('Second')).dx, greaterThan(origin));
    await tester.pump(const Duration(milliseconds: 70));
    expect(tester.getTopLeft(find.text('First')).dx, lessThan(origin));
    await tester.pumpAndSettle();
    update(() {
      page = 'First';
      direction = -1;
    });
    await tester.pump();
    expect(tester.getTopLeft(find.text('First')).dx, lessThan(origin));
    await tester.pump(const Duration(milliseconds: 70));
    expect(tester.getTopLeft(find.text('Second')).dx, greaterThan(origin));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('First')).dx, origin);
  });

  testWidgets('Reduced motion switches wizard pages immediately', (
    tester,
  ) async {
    var page = 'First';
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return WizardPageMotion(
                  pageKey: page,
                  direction: 1,
                  duration: motion(context, 300),
                  child: Text(page),
                );
              },
            ),
          ),
        ),
      ),
    );
    update(() => page = 'Second');
    await tester.pump();
    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsOneWidget);
  });

  testWidgets('Cooldown shows battery readings and pending restoration', (
    tester,
  ) async {
    status['setupDone'] = true;
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Start'));
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.byType(CooldownExperience), findsOneWidget);
    expect(find.text('Before · 32.7 °C'), findsOneWidget);
    expect(find.text('After · Pending'), findsOneWidget);
    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    expect(find.text('Stopped'), findsOneWidget);
    expect(find.text('Restoration pending'), findsOneWidget);
    expect(find.text('After · Unavailable'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Cooldown'));
    await tester.tap(find.text('Cooldown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View last result'));
    await tester.pumpAndSettle();
    expect(find.text('After · Unavailable'), findsOneWidget);
    expect(batteryTemperatureText(-5), '-0.5 °C');
  });

  testWidgets('A tile-started cooldown preserves the wizard underneath', (
    tester,
  ) async {
    status['setupDone'] = true;
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('New automation'));
    await tester.tap(find.byTooltip('New automation'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Silent Mode'));
    await tester.pumpAndSettle();
    final now = DateTime.now().millisecondsSinceEpoch;
    engine.addAll({
      'cooldownStarted': now,
      'cooldownDue': now + 60000,
      'cooldownTempBefore': 301,
    });
    status['showCooldownRequested'] = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(CooldownExperience), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Choose rules'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Silent Mode'), findsOneWidget);
  });

  testWidgets('A completed tile request opens the saved result', (
    tester,
  ) async {
    status['setupDone'] = true;
    status['showCooldownRequested'] = true;
    engine.addAll({
      'cooldownStarted': 1000,
      'cooldownEnded': 61000,
      'cooldownTempBefore': null,
      'cooldownTempAfter': 315,
      'cooldownEndReason': 'completed',
      'cooldownResult': 'Restoration finished',
    });
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    expect(find.text('Finished'), findsOneWidget);
    expect(find.text('Before · Unavailable'), findsOneWidget);
    expect(find.text('After · 31.5 °C'), findsOneWidget);
  });

  testWidgets('Narrow wizard guides selected rules, schedule and review', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    status['setupDone'] = true;
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byTooltip('New automation'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byTooltip('New automation'));
    await tester.pumpAndSettle();
    expect(find.text('Choose rules'), findsOneWidget);
    expect(find.textContaining('Select apps ('), findsNothing);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Choose at least one rule to continue.'), findsOneWidget);
    await tester.tap(find.text('Silent Mode'));
    await tester.ensureVisible(find.text('App Limiter'));
    await tester.tap(find.text('App Limiter'));
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Smart 5G / LTE'), findsNothing);
    expect(find.textContaining('Select apps ('), findsNothing);
    await tester.tap(find.text('Ring').last);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Select at least one app to limit.'), findsOneWidget);
    await tester.tap(find.textContaining('Select apps ('));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Example app'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weekdays'));
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Quiet hours');
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Weekdays'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Quiet hours'), findsOneWidget);
    await tester.tap(find.text('Save automation'));
    await tester.pumpAndSettle();
    final p =
        calls.lastWhere((c) => c.method == 'saveProfile').arguments as Map;
    expect(p['name'], 'Quiet hours');
    expect(p['days'], 31);
    expect(p['silent'], 'off');
    expect(p['network'], 'keep');
    expect(p['limiter'], 'on');
    expect(p['apps'], ['com.example.app']);
  });

  testWidgets('Editing preserves existing selections and disabled state', (
    tester,
  ) async {
    Json? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showModalBottomSheet<Json>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => ProfileEditor(
                    profile: {
                      'id': 'existing',
                      'name': 'Work',
                      'days': 31,
                      'start': 540,
                      'end': 1020,
                      'enabled': false,
                      'silent': 'keep',
                      'network': '5g',
                      'limiter': 'keep',
                      'apps': [],
                    },
                    invoke: (method, [args]) async => null,
                  ),
                );
              },
              child: const Text('Edit'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Prefer 5G'), findsOneWidget);
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save automation'));
    await tester.pumpAndSettle();
    expect(result?['id'], 'existing');
    expect(result?['network'], '5g');
    expect(result?['enabled'], false);
    expect(result?['days'], 31);
  });

  testWidgets(
    'Vibrate can be selected, reviewed, and saved for an automation',
    (tester) async {
      Json? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showModalBottomSheet<Json>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) =>
                        ProfileEditor(invoke: (method, [args]) async => null),
                  );
                },
                child: const Text('Create'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Silent Mode'));
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Vibrate'));
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(find.text('Silent Mode · Vibrate'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Vibration hours');
      await tester.tap(find.text('Save automation'));
      await tester.pumpAndSettle();

      expect(result?['silent'], 'vibrate');
      expect(
        ruleSummary({
          'silent': 'vibrate',
          'network': 'keep',
          'limiter': 'keep',
        }),
        'Ringer Vibrate',
      );
      expect(
        ruleSummary({'silent': 'off', 'network': 'keep', 'limiter': 'keep'}),
        'Ringer Ring',
      );
      expect(
        ruleSummary({'silent': 'on', 'network': 'keep', 'limiter': 'keep'}),
        'Ringer Silent',
      );
    },
  );

  testWidgets('DNS provider can be saved without secure settings permission', (
    tester,
  ) async {
    status['setupDone'] = true;
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Private DNS'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose provider'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cloudflare'));
    await tester.pumpAndSettle();
    expect(find.text('Malware protection'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Save and enable'),
          )
          .onPressed,
      isNull,
    );
    await tester.ensureVisible(find.text('Save provider'));
    await tester.tap(find.text('Save provider'));
    await tester.pumpAndSettle();
    final call = calls.lastWhere((c) => c.method == 'dnsProfileSave');
    expect(call.arguments, {
      'provider': 'cloudflare',
      'preset': 'standard',
      'value': '',
      'enable': false,
    });
    expect(
      calls.any((c) => c.method == 'dnsSet' || c.method == 'dnsToggle'),
      isFalse,
    );
  });

  test('DNS hostname validation and NextDNS formatting', () {
    expect(dnsHost('nextdns', 'personal', 'A1B2C3'), 'a1b2c3.dns.nextdns.io');
    expect(
      dnsHost('nextdns', 'personal', 'poco-a1b2c3.dns.nextdns.io'),
      'poco-a1b2c3.dns.nextdns.io',
    );
    expect(
      dnsHost('nextdns', 'personal', 'John--Router-a1b2c3.dns.nextdns.io'),
      'john--router-a1b2c3.dns.nextdns.io',
    );
    expect(
      dnsHost('nextdns', 'personal', 'https://a1b2c3.dns.nextdns.io'),
      isNull,
    );
    expect(
      dnsHost('adguard', 'personal', 'device'),
      'device.d.adguard-dns.com',
    );
    expect(
      dnsHost('cloudflare', 'personal', '9y65g5srsm'),
      '9y65g5srsm.cloudflare-gateway.com',
    );
    expect(dnsHost('custom', 'custom', '1.1.1.1'), isNull);
    expect(dnsHost('custom', 'custom', 'dns.example.org:853'), isNull);
  });

  testWidgets('AdGuard presets and saved personal input remain available', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: DnsProviderEditor(
          provider: 'adguard',
          config: {'preset': 'standard', 'personalValue': 'device'},
          permission: true,
        ),
      ),
    );
    expect(find.text('Ad blocking'), findsOneWidget);
    expect(find.text('Unfiltered'), findsOneWidget);
    expect(find.text('Family protection'), findsOneWidget);
    await tester.tap(find.text('Personal configuration'));
    await tester.pumpAndSettle();
    expect(find.text('device'), findsOneWidget);
    expect(find.text('Save and enable'), findsOneWidget);
  });

  testWidgets('NextDNS retains personal input after selecting public DNS', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: DnsProviderEditor(
          provider: 'nextdns',
          config: {'preset': 'standard', 'personalValue': 'a1b2c3'},
          permission: true,
        ),
      ),
    );
    await tester.tap(find.text('Personal configuration'));
    await tester.pumpAndSettle();
    expect(find.text('a1b2c3'), findsOneWidget);
  });

  testWidgets(
    'Tile settings navigation opens without changing device settings',
    (tester) async {
      status['setupDone'] = true;
      status['navigation'] = {'id': 'cold', 'destination': 'dns'};
      await tester.pumpWidget(const HushApp());
      await tester.pumpAndSettle();
      expect(find.byType(DnsSettingsPage), findsOneWidget);
      expect(calls.any((c) => c.method == 'ackNavigation'), isTrue);
      expect(
        calls.any(
          (c) => c.method.startsWith('dns') || c.method == 'cooldownStart',
        ),
        isFalse,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      status['navigation'] = {'id': 'warm', 'destination': 'cooldown'};
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(CooldownSettingsPage), findsOneWidget);
      expect(calls.any((c) => c.method == 'cooldownStart'), isFalse);
    },
  );

  testWidgets('Cooldown shows skipped and already-set controls', (
    tester,
  ) async {
    status['setupDone'] = true;
    engine['cooldownDetails'] = '[{"setting":"Brightness","result":"Skipped · Automatic brightness preserved"},{"setting":"Data Saver","result":"Already set · verified"}]';
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    expect(find.textContaining('Automatic brightness preserved'), findsNothing);
    await tester.tap(find.text('Cooldown'));
    await tester.pumpAndSettle();
    expect(
      find.text('Brightness · Skipped · Automatic brightness preserved'),
      findsOneWidget,
    );
    expect(find.text('Data Saver · Already set · verified'), findsOneWidget);
  });

  testWidgets('Dense results keep the first automation visible at phone size', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 810);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    status['setupDone'] = true;
    engine.addAll({
      'shizuku': true,
      'dnsMode': 'hostname',
      'dnsHost': 'dns.adguard-dns.com',
      'dnsPreferred': 'dns.adguard-dns.com',
      'cooldownResult': 'Restoration finished',
      'cooldownDetails': '[{"setting":"Brightness","result":"Skipped · Automatic brightness preserved"},{"setting":"Data Saver","result":"Already set · verified"}]',
      'profiles': [
        {
          'id': 'work',
          'name': 'Work hours',
          'days': 31,
          'start': 540,
          'end': 1020,
          'enabled': true,
          'silent': 'off',
          'network': '5g',
          'limiter': 'keep',
          'hasRules': true,
        },
      ],
    });
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    expect(find.text('Work hours'), findsOneWidget);
    expect(tester.getBottomRight(find.text('Work hours')).dy, lessThan(810));
    expect(find.textContaining('Automatic brightness preserved'), findsNothing);
    expect(find.text('Cooldown remaining'), findsNothing);
    await tester.tap(find.text('Start'));
    expect(calls.any((c) => c.method == 'cooldownStart'), isTrue);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Minimize cooldown'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Run now'));
    expect(calls.lastWhere((c) => c.method == 'editProfile').arguments, {
      'id': 'work',
      'action': 'run',
    });
  });

  testWidgets('Active cooldown supports large text and dark mode', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearPlatformBrightnessTestValue();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    status['setupDone'] = true;
    engine['cooldownDue'] = DateTime.now().millisecondsSinceEpoch + 60000;
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    expect(find.text('Stop'), findsOneWidget);
    expect(find.textContaining('seconds remaining'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Stop'));
    await tester.tap(find.text('Stop'));
    expect(calls.any((c) => c.method == 'cooldownStop'), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Alarm sheet shows overdue and can cancel', (tester) async {
    status['setupDone'] = true;
    status['testDue'] = DateTime.now().millisecondsSinceEpoch - 1000;
    status['alarmResult'] = 'Scheduled';
    await tester.pumpWidget(const HushApp());
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Alarm test'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Alarm test'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Overdue'), findsOneWidget);
    expect(find.text('Schedule 60 s test'), findsNothing);
    await tester.tap(find.text('Cancel test'));
    await tester.pumpAndSettle();
    expect(calls.any((c) => c.method == 'cancel'), isTrue);
    expect(find.text('Schedule 60 s test'), findsOneWidget);
  });
}

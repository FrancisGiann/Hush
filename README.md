# Hush

[![Download APK](https://img.shields.io/badge/Download-APK-3855A2?style=for-the-badge&logo=android&logoColor=white)](https://github.com/FrancisGiann/Hush/releases/latest)

Hush is a Flutter and native Android optimizer for scheduling device settings, managing Private DNS, and running a temporary Cooldown session. Version 0.1.9 supports Android 8.0 and later.

## Screenshots

Captured from the Hush Flutter UI using sample device and automation data. Select an image to view it at full size.

<table>
  <tr>
    <td align="center"><a href="docs/screenshots/dashboard.png"><img src="docs/screenshots/dashboard.png" alt="Hush dashboard with Cooldown, Private DNS, and scheduled automations" width="240"></a><br>Dashboard</td>
    <td align="center"><a href="docs/screenshots/automation.png"><img src="docs/screenshots/automation.png" alt="New automation wizard with Silent Mode and Smart 5G / LTE selected" width="240"></a><br>Automation setup</td>
    <td align="center"><a href="docs/screenshots/cooldown.png"><img src="docs/screenshots/cooldown.png" alt="Active Cooldown showing 42 seconds remaining and a sample battery temperature" width="240"></a><br>Active Cooldown</td>
  </tr>
</table>

## Features

- **Automations** schedule ringer mode (**Silent**, **Vibrate**, or **Ring**), preferred 5G/LTE on the default data SIM, and background limits for selected apps. Choose **Vibrate** for vibration without a ringtone. Rules can be edited, reordered, enabled, or run manually.
- **Cooldown** attempts temporary dimming, 60 Hz refresh rate, LTE, Battery Saver, and Data Saver for 60 seconds. It requests cached-app cleanup once and reports individual results and restoration status.
- **Private DNS** supports automatic, off, and provider hostnames, including presets and custom configurations. A Quick Settings tile can toggle the selected provider after permission is granted.
- **Low battery** can prefer LTE at a configurable threshold. Cooldown also has a Quick Settings tile.
- **Status and testing** show permission state, an exact-alarm test, and the latest scheduling and control results.

## Build and check

Install Flutter with Dart 3.13.2 or a compatible version, the Android SDK and platform tools, and JDK 17. The local development environment used Flutter 3.47.2. Configure the Android toolchain with `flutter doctor`.

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

The APK is written to `build/app/outputs/flutter-apk/app-release.apk`. The release build currently uses the local Android debug signing configuration for testing. Android tooling generates or uses the developer's local debug keystore. No signing keys or APKs are included in this repository. Configure a dedicated release signing key before distributing production builds.

## Device setup

1. Open **Setup** in Hush and grant exact alarm access for scheduled rules. Enable notification permission and alarm alerts if you want delivery and Cooldown notifications.
2. Install and start Shizuku using its normal setup, then grant Hush access. Privileged controls use a shell-backed Shizuku service. Some actions require the service to remain available.
3. Grant Notification Policy Access for silent-mode rules and phone-state access for cellular rules as needed.
4. For Private DNS, use the setup flow to grant `WRITE_SECURE_SETTINGS` through Shizuku. Once granted, the DNS tile can work while Shizuku is stopped. Add the DNS and Cooldown tiles from Android Quick Settings if desired.
5. Create an automation or start Cooldown. Review the displayed results and schedule details after the operation.

## Device limitations

Android and vendor firmware, including POCO/HyperOS, may restrict alarms, background execution, cellular controls, refresh-rate settings, or privileged commands. Available controls and readback can differ by device and Android version. The app reports skipped or pending operations when it cannot verify them. POCO-specific behavior requires testing on the actual device and firmware; no universal compatibility is claimed.

Temporary changes are journaled for restoration. Hush attempts to preserve newer manual settings and retries recovery when it can. Force-stopping the app, revoking permissions, or stopping Shizuku can prevent timely restoration. Check the displayed results and restore settings manually if recovery remains pending. Automatic brightness is preserved.

The Flutter tests cover UI behavior and DNS validation with a mocked platform channel. They do not verify privileged Android operations, alarm delivery, or OEM behavior. Use the in-app alarm test and verify each requested control and its restoration on a device.

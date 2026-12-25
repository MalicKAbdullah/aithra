import 'dart:convert';
import 'dart:typed_data';

import 'package:aithra/src/data/settings_store.dart';
import 'package:aithra/src/data/vault.dart';
import 'package:aithra/src/tools/modes.dart';
import 'package:aithra/src/ui/widgets/update_card.dart';
import 'package:aithra/src/ui/widgets/update_tiles.dart';
import 'package:aithra/src/updates.dart';
import 'package:core_update/core_update.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemVault extends Vault {
  _MemVault() : super('/dev/null', Uint8List(32));
  final Map<String, Object?> docs = {};

  @override
  Future<Object?> read(String name) async => docs[name];

  @override
  Future<void> write(String name, Object? value) async =>
      docs[name] = jsonDecode(jsonEncode(value));
}

const _info = UpdateInfo(
  version: '9.9.9',
  notes: '',
  downloadUrl: 'https://example.invalid/aithra.apk',
  releaseUrl: 'https://example.invalid/release',
);

class _FakeUpdates implements IUpdateService {
  _FakeUpdates(this.result);

  UpdateCheck result;
  int checks = 0;
  final opened = <UpdateInfo>[];

  @override
  Future<UpdateCheck> check() async {
    checks++;
    return result;
  }

  @override
  Future<bool> openDownload(UpdateInfo info) async {
    opened.add(info);
    return true;
  }
}

Future<({SettingsStore settings, UpdateWatcher watcher, _FakeUpdates service})>
_watcher(UpdateCheck result) async {
  final settings = SettingsStore(_MemVault());
  await settings.load();
  final service = _FakeUpdates(result);
  return (
    settings: settings,
    watcher: UpdateWatcher(service: service, settings: settings),
    service: service,
  );
}

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('the setting', () {
    test('is on until turned off, and stays off', () async {
      final vault = _MemVault();
      final first = SettingsStore(vault);
      await first.load();
      expect(first.checkForUpdates, isTrue);
      await first.update((s) => s.checkForUpdates = false);

      final reopened = SettingsStore(vault);
      await reopened.load();
      expect(reopened.checkForUpdates, isFalse);

      await reopened.update((s) => s.checkForUpdates = true);
      final again = SettingsStore(vault);
      await again.load();
      expect(again.checkForUpdates, isTrue);
    });
  });

  group('acting on the phone', () {
    test('is off after an update, whatever 0.9.1 stored', () async {
      // 0.9.1 saved its switch, on by default, with every other setting.
      final vault = _MemVault();
      vault.docs['settings'] = <String, Object?>{
        'onboarded': true,
        'actionsEnabled': true,
        'autoRun': false,
        'appModes': {'clock': 'ask'},
        'toolModes': {'set_alarm': 'off'},
      };
      final updated = SettingsStore(vault);
      await updated.load();
      expect(updated.onboarded, isTrue);
      expect(updated.actionsEnabled, isFalse);

      // Saving another setting makes no choice for the user.
      await updated.update((s) => s.showSpeed = false);
      final stored = vault.docs['settings']! as Map;
      expect(stored.containsKey('actionsEnabled'), isFalse);
      expect(stored.containsKey('actOnPhone'), isFalse);

      // Turned on, it finds the user's own set-up.
      await updated.update((s) => s.actionsEnabled = true);
      expect(updated.autoRun, isFalse);
      expect(updated.appModes, {'clock': ActionMode.ask});
      expect(updated.toolModes, {'set_alarm': ActionMode.off});
    });

    test('stays as the user set it after a restart', () async {
      final vault = _MemVault();
      final settings = SettingsStore(vault);
      await settings.load();
      expect(settings.actionsEnabled, isFalse);
      for (final on in [true, false]) {
        await settings.update((s) => s.actionsEnabled = on);
        final restarted = SettingsStore(vault);
        await restarted.load();
        expect(restarted.actionsEnabled, on);
      }
    });
  });

  group('the check on open', () {
    test('is settled once it answered, or at once when switched off', () async {
      final on = await _watcher(const UpToDate());
      expect(on.watcher.settled, isFalse);
      await on.watcher.checkOnOpen();
      expect(on.watcher.settled, isTrue);

      final off = await _watcher(const UpToDate());
      await off.settings.update((s) => s.checkForUpdates = false);
      expect(off.watcher.settled, isTrue);
    });

    test('offers a release only when one is available', () async {
      for (final result in <UpdateCheck>[
        const UpToDate(),
        const UpdateCheckFailed('No internet connection.'),
      ]) {
        final h = await _watcher(result);
        await h.watcher.checkOnOpen();
        expect(h.service.checks, 1);
        expect(h.watcher.offered, isNull, reason: '$result');
      }
      final h = await _watcher(const UpdateAvailable(_info));
      await h.watcher.checkOnOpen();
      expect(h.watcher.offered, _info);
    });

    test('does not contact GitHub when switched off', () async {
      final h = await _watcher(const UpdateAvailable(_info));
      await h.settings.update((s) => s.checkForUpdates = false);
      await h.watcher.checkOnOpen();
      expect(h.service.checks, 0);
      expect(h.watcher.offered, isNull);
    });

    test('switching it off hides a release already found; on checks', () async {
      final h = await _watcher(const UpdateAvailable(_info));
      await h.watcher.checkOnOpen();
      await h.watcher.setCheckOnOpen(false);
      expect(h.watcher.offered, isNull);
      expect(h.service.checks, 1);

      await h.watcher.setCheckOnOpen(true);
      expect(h.service.checks, 2);
      expect(h.watcher.offered, _info);
    });

    test('Remind later hides that release only', () async {
      final h = await _watcher(const UpdateAvailable(_info));
      await h.watcher.checkOnOpen();
      h.watcher.dismiss();
      expect(h.watcher.offered, isNull);

      const newer = UpdateInfo(
        version: '10.0.0',
        notes: '',
        downloadUrl: 'https://example.invalid/aithra-10.apk',
        releaseUrl: 'https://example.invalid/release-10',
      );
      h.service.result = const UpdateAvailable(newer);
      await h.watcher.checkOnOpen();
      expect(h.watcher.offered, newer);
    });
  });

  group('the banner', () {
    testWidgets('shows only when an update is available', (tester) async {
      for (final (result, shown) in <(UpdateCheck, bool)>[
        (const UpToDate(), false),
        (const UpdateCheckFailed('No internet connection.'), false),
        (const UpdateAvailable(_info), true),
      ]) {
        final h = await _watcher(result);
        await tester.pumpWidget(_app(UpdateCard(updates: h.watcher)));
        await tester.runAsync(h.watcher.checkOnOpen);
        await tester.pump();
        expect(
          find.byType(UpdateBanner),
          shown ? findsOneWidget : findsNothing,
          reason: '$result',
        );
        if (shown) {
          expect(find.text('Update v9.9.9 is here'), findsOneWidget);
        }
        expect(find.byType(SnackBar), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('Update now installs and Remind later hides it', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = await _watcher(const UpdateAvailable(_info));
      await tester.pumpWidget(_app(UpdateCard(updates: h.watcher)));
      await tester.runAsync(h.watcher.checkOnOpen);
      await tester.pump();

      await tester.tap(find.text('Update now'));
      await tester.pump();
      expect(h.service.opened, [_info]);

      await tester.tap(find.text('Remind later'));
      await tester.pump();
      expect(find.byType(UpdateBanner), findsNothing);
    });
  });

  group('Check now', () {
    Future<_FakeUpdates> tapCheckNow(
      WidgetTester tester,
      UpdateCheck result, {
      bool checkOnOpen = true,
    }) async {
      final h = await _watcher(result);
      await h.settings.update((s) => s.checkForUpdates = checkOnOpen);
      await tester.pumpWidget(
        _app(
          UpdateTiles(
            updates: h.watcher,
            settings: h.settings,
            separatorIndent: 66,
          ),
        ),
      );
      await tester.tap(find.text('Check now'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      return h.service;
    }

    testWidgets('says the app is up to date', (tester) async {
      await tapCheckNow(tester, const UpToDate());
      expect(find.text("You're on the latest version."), findsOneWidget);
    });

    testWidgets('shows why the check failed', (tester) async {
      await tapCheckNow(
        tester,
        const UpdateCheckFailed('No internet connection.'),
      );
      expect(
        find.text("Couldn't check for updates. No internet connection."),
        findsOneWidget,
      );
      expect(find.text('Update'), findsNothing);
    });

    testWidgets('offers to install an available update', (tester) async {
      final service = await tapCheckNow(tester, const UpdateAvailable(_info));
      expect(find.text('Version 9.9.9 is available.'), findsOneWidget);
      await tester.tap(find.text('Update'));
      expect(service.opened, [_info]);
    });

    testWidgets('still checks when the check on open is off', (tester) async {
      final service = await tapCheckNow(
        tester,
        const UpToDate(),
        checkOnOpen: false,
      );
      expect(service.checks, 1);
      expect(find.text("You're on the latest version."), findsOneWidget);
    });

    testWidgets('the switch saves the setting', (tester) async {
      final h = await _watcher(const UpToDate());
      await tester.pumpWidget(
        _app(
          UpdateTiles(
            updates: h.watcher,
            settings: h.settings,
            separatorIndent: 66,
          ),
        ),
      );
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(h.settings.checkForUpdates, isFalse);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });
  });
}

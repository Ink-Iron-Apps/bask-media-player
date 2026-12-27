import 'package:bask/focus/input_mode_tracker.dart';
import 'package:bask/i18n/strings.g.dart';
import 'package:bask/media/media_item.dart';
import 'package:bask/providers/multi_server_provider.dart';
import 'package:bask/screens/cast_screen.dart';
import 'package:bask/services/cast/cast_controller.dart';
import 'package:bask/services/cast/cast_discovery.dart';
import 'package:bask/services/cast/cast_session.dart';
import 'package:bask/services/multi_server_manager.dart';
import 'package:bask/services/settings_service.dart';
import 'package:bask/theme/mono_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/multi_server_fixtures.dart';
import '../test_helpers/prefs.dart';

void main() {
  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    LocaleSettings.setLocaleSync(AppLocale.en);
    await SettingsService.getInstance();
  });

  testWidgets('controls the television, and leaves when the video ends there', (tester) async {
    final cast = _Cast();
    final servers = testMultiServerProvider(MultiServerManager());
    addTearDown(servers.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: ChangeNotifierProvider<MultiServerProvider>.value(
          value: servers,
          child: InputModeTracker(
            child: MaterialApp(
              theme: monoTheme(MonoPalette.dark),
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () =>
                      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CastScreen(controller: cast))),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text(t.cast.castingTo(device: 'Den TV')), findsOneWidget);
    expect(find.text('Film'), findsOneWidget);
    expect(find.text('10:00'), findsOneWidget);

    await tester.tap(find.byIcon(Symbols.pause_rounded));
    await tester.tap(find.byIcon(Symbols.forward_30_rounded));
    await tester.tap(find.byIcon(Symbols.replay_10_rounded));
    await tester.pumpAndSettle();
    expect(cast.log, ['toggle', 'seek 630', 'seek 590']);

    cast.end();
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    expect(find.byType(CastScreen), findsNothing);
  });
}

class _Cast extends CastController {
  final List<String> log = [];
  bool _on = true;

  @override
  bool get isCasting => _on;
  @override
  bool get isReconnecting => false;
  @override
  MediaItem? get item => _on ? testMediaItem(title: 'Film', durationMs: 6000000) : null;
  @override
  CastDevice? get device => _on ? const CastDevice(id: 'a', name: 'Den TV', host: '10.0.0.5') : null;
  @override
  CastPlayerState get state => CastPlayerState.playing;
  @override
  Duration get duration => const Duration(minutes: 100);
  @override
  Duration get position => const Duration(minutes: 10);

  @override
  Future<void> togglePlayback() async => log.add('toggle');
  @override
  Future<void> seek(Duration target) async => log.add('seek ${target.inSeconds}');

  void end() {
    _on = false;
    notifyListeners();
  }
}

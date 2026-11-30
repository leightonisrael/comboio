// ignore_for_file: invalid_use_of_visible_for_testing_member
// Prévia da tela da sala em vários tamanhos de celular, para revisar o
// desenho sem aparelho. Não faz parte da suíte de testes.
//
//   flutter test tool/screenshots/sala_preview_test.dart
//
// Saída: build/previa/ (não vai para o repositório).

import 'dart:io';
import 'dart:ui' as ui;

import 'package:comboio/app.dart';
import 'package:comboio/core/feedback_service.dart';
import 'package:comboio/core/music_share.dart';
import 'package:comboio/core/peer_link.dart';
import 'package:comboio/core/platform_bridge.dart';
import 'package:comboio/core/protocol.dart';
import 'package:comboio/core/room_controller.dart';
import 'package:comboio/core/settings_store.dart';
import 'package:comboio/design/theme.dart';
import 'package:comboio/features/room_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _boundary = GlobalKey();

Future<void> _loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    loader.addFont(
      Future.value(ByteData.view(File(f).readAsBytesSync().buffer)),
    );
  }
  await loader.load();
}

void main() {
  late Settings settings;
  late FeedbackService feedback;
  late PlatformBridge platform;

  setUpAll(() async {
    final sdk = Platform.environment['FLUTTER_ROOT']!;
    final fonts = '$sdk/bin/cache/artifacts/material_fonts';
    await _loadFont('SairaCondensed', [
      'assets/fonts/SairaCondensed-SemiBold.ttf',
      'assets/fonts/SairaCondensed-Bold.ttf',
    ]);
    await _loadFont('Roboto', [
      '$fonts/roboto-regular.ttf',
      '$fonts/roboto-medium.ttf',
      '$fonts/roboto-bold.ttf',
    ]);
    await _loadFont('MaterialIcons', ['$fonts/materialicons-regular.otf']);
    SharedPreferences.setMockInitialValues({
      'peerId': 'a1b2c3d4e5f60718',
      'pin': '482915',
      'name': 'Israel',
      'color': 0,
      'onboarded': true,
      'guideSeen': true,
    });
    settings = Settings();
    await settings.load();
    feedback = FeedbackService()..voiceEnabled = false;
    platform = PlatformBridge();
  });

  RoomController room(
    List<(String, int, bool)> pilots, {
    bool music = false,
    int unread = 0,
    double volume = 1,
  }) {
    final r = RoomController(settings, feedback, platform)
      ..phase = RoomPhase.active
      ..isHost = true
      ..roomName = 'Sala de Israel'
      ..pin = '482915'
      ..localIps = const ['192.168.43.1']
      ..transmitting = true
      ..localLevel = 0.2
      ..unread = unread
      ..volume = volume;
    for (final (name, color, talking) in pilots) {
      r.pilots[name] = PilotView(PeerInfo(id: name, name: name, color: color))
        ..state = LinkState.connected
        ..everConnected = true
        ..quality = 4
        ..data = true
        ..rttMs = 14
        ..bufferMs = 86
        ..talking = talking
        ..level = talking ? 0.3 : 0;
    }
    if (music) {
      r.music
        ..dj = 'Léo'
        ..playing = true
        ..tracks.add(
          MusicTrack(id: 'abcd', name: 'Estrada Real ao vivo', size: 10)
            ..path = 'x',
        );
    }
    return r;
  }

  testWidgets('previa da sala', (tester) async {
    const sizes = {
      'pequeno': Size(360, 640),
      'medio': Size(393, 852),
      'grande': Size(412, 915),
    };
    final cases = {
      'um': () => room(const [('Léo', 2, true)]),
      'um-cheio': () =>
          room(const [('Léo', 2, true)], music: true, unread: 3, volume: 2.2),
      'grupo': () => room(const [
        ('Léo', 2, false),
        ('Marina', 3, true),
        ('Caio', 1, false),
        ('Bia', 5, false),
      ], music: true),
      'vazia': () => room(const []),
      'ptt': () {
        settings.mode = TalkMode.ptt;
        return room(const [('Léo', 2, false), ('Marina', 3, true)]);
      },
      'cinco': () {
        settings.mode = TalkMode.open;
        return room(const [
          ('Léo', 2, false),
          ('Marina', 3, true),
          ('Caio', 1, false),
          ('Bia', 5, false),
          ('Rafa', 4, false),
        ]);
      },
    };
    for (final s in sizes.entries) {
      for (final c in cases.entries) {
        const dpr = 2.0;
        tester.view.physicalSize = s.value * dpr;
        tester.view.devicePixelRatio = dpr;
        tester.view.padding = const FakeViewPadding(top: 56, bottom: 40);
        await tester.pumpWidget(
          RepaintBoundary(
            key: _boundary,
            child: Deps(
              settings: settings,
              room: c.value(),
              feedback: feedback,
              platform: platform,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildTheme(Brightness.dark),
                home: const RoomScreen(),
              ),
            ),
          ),
        );
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final ro = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(_boundary),
        );
        await tester.runAsync(() async {
          final image = await ro.toImage(pixelRatio: dpr);
          final data = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final rgba = img.Image.fromBytes(
            width: image.width,
            height: image.height,
            bytes: data!.buffer,
            numChannels: 4,
          );
          File('build/previa/${s.key}-${c.key}.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(img.encodePng(rgba.convert(numChannels: 3)));
        });
        await tester.pumpWidget(const SizedBox());
      }
    }
  });
}

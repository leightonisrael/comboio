import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:just_audio/just_audio.dart';

import 'music_share.dart';

/// Tocador da música compartilhada. Não pede foco de áudio nem mexe na sessão
/// de áudio do sistema: quem manda nela é a conversa. No Android a música usa
/// o mesmo caminho da voz, para sair no capacete junto com ela.
class JustMusicPlayer implements MusicPlayer {
  JustMusicPlayer() {
    _sub = _p.processingStateStream.listen((s) {
      if (s == ProcessingState.completed) _onCompleted?.call();
    });
    _p
        .setAndroidAudioAttributes(
          const AndroidAudioAttributes(
            contentType: AndroidAudioContentType.music,
            usage: AndroidAudioUsage.voiceCommunication,
          ),
        )
        .catchError((_) {});
  }

  final _p = AudioPlayer(
    handleInterruptions: false,
    handleAudioSessionActivation: false,
  );
  StreamSubscription<ProcessingState>? _sub;
  void Function()? _onCompleted;

  @override
  set onCompleted(void Function()? cb) => _onCompleted = cb;

  @override
  Future<void> load(String path) async {
    await _p.setFilePath(path);
  }

  @override
  void play() {
    // O future do play só termina quando a faixa acaba: não se espera por ele.
    unawaited(_p.play().catchError((_) {}));
  }

  @override
  Future<void> pause() => _p.pause();

  @override
  Future<void> seek(int ms) => _p.seek(Duration(milliseconds: ms < 0 ? 0 : ms));

  @override
  Future<void> setVolume(double v) => _p.setVolume(v);

  @override
  int get positionMs => _p.position.inMilliseconds;

  @override
  Future<void> dispose() async {
    await _sub?.cancel();
    await _p.dispose();
  }
}

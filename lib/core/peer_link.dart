import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'protocol.dart';

enum LinkState { connecting, connected, degraded, lost }

/// Versão dos recursos do canal de dados que este app entende. Vai no
/// heartbeat: quem anuncia 2 ou mais aceita chat e música.
const kLinkCaps = 2;

/// Uma conexão WebRTC de áudio com um piloto, mais dois canais de dados:
/// o de controle (heartbeat a cada 500 ms, sem retransmissão), usado para
/// detectar perda de link rapidamente, e o confiável, para chat e música.
class PeerLink {
  PeerLink({
    required this.remoteId,
    required this.sid,
    required this.bitrate,
    required this.sendSignal,
  });

  final String remoteId;

  /// Identifica esta tentativa de conexão; sinais de tentativas antigas são ignorados.
  final String sid;
  final int bitrate;
  final void Function(Map<String, dynamic>) sendSignal;

  final created = DateTime.now();
  RTCPeerConnection? pc;
  RTCDataChannel? _ctl;
  RTCDataChannel? _data;

  /// Mensagens e blocos de arquivo recebidos pelo canal confiável.
  void Function(Map<String, dynamic> msg)? onData;
  void Function(Uint8List bytes)? onBinary;

  /// Reforço de voz pedido pelo outro lado: quem ouve multiplica o volume
  /// dele por este valor (1.0 quando ele não pede nada).
  double remoteGain = 1.0;

  /// Recursos anunciados pelo outro lado (0 enquanto não chega heartbeat).
  int remoteCaps = 0;

  /// Ida e volta medida pelo heartbeat, em ms (-1 sem medida).
  int rttMs = -1;

  /// Atraso médio do buffer de áudio na última janela, em ms (-1 sem medida).
  int bufferMs = -1;
  double _jbDelay = 0;
  double _jbCount = 0;
  int _remoteTs = -1;
  int _remoteTsAt = 0;
  final _clock = Stopwatch()..start();
  MediaStreamTrack? remoteTrack;
  DateTime? lastSeen;
  bool remoteTx = false;
  bool remoteMuted = false;
  double remoteLevel = 0;
  int _seq = 0;
  int _lastRemoteSeq = -1;
  int _received = 0;
  int _expected = 0;

  final _pending = <RTCIceCandidate>[];
  bool _remoteSet = false;
  bool _disposed = false;
  late final Future<void> ready;

  void start(MediaStream local) {
    ready = _open(local);
  }

  Future<void> _open(MediaStream local) async {
    final conn = await createPeerConnection({
      'iceServers': <dynamic>[],
      'sdpSemantics': 'unified-plan',
      // Conversa ao vivo: melhor um corte curto do que acumular atraso. O
      // buffer de áudio fica limitado a ~0,5 s e acelera para voltar ao alvo
      // depois de uma rajada de pacotes atrasados.
      'audioJitterBufferMaxPackets': 25,
      'audioJitterBufferFastAccelerate': true,
    });
    if (_disposed) {
      await conn.close();
      return;
    }
    pc = conn;
    for (final t in local.getAudioTracks()) {
      await conn.addTrack(t, local);
    }
    conn.onIceCandidate = (c) {
      final cand = c.candidate;
      if (cand == null || cand.isEmpty) return;
      sendSignal({
        't': 'candidate',
        'to': remoteId,
        'sid': sid,
        'cand': c.toMap(),
      });
    };
    conn.onTrack = (e) {
      if (e.track.kind == 'audio') remoteTrack = e.track;
    };
    final init = RTCDataChannelInit()
      ..negotiated = true
      ..id = 0
      ..ordered = false
      ..maxRetransmits = 0;
    final ch = await conn.createDataChannel('ctl', init);
    _ctl = ch;
    ch.onMessage = (m) {
      if (m.isBinary) return;
      try {
        final j = jsonDecode(m.text) as Map;
        lastSeen = DateTime.now();
        remoteTx = j['tx'] == true;
        remoteMuted = j['muted'] == true;
        remoteCaps = (j['v'] as num?)?.toInt() ?? 1;
        remoteGain = (((j['g'] as num?)?.toDouble() ?? 100) / 100).clamp(
          1.0,
          3.0,
        );
        final ts = (j['ts'] as num?)?.toInt();
        if (ts != null) {
          _remoteTs = ts;
          _remoteTsAt = _clock.elapsedMilliseconds;
        }
        final echo = (j['echo'] as num?)?.toInt() ?? -1;
        if (echo >= 0) {
          final hold = (j['hold'] as num?)?.toInt() ?? 0;
          final rtt = _clock.elapsedMilliseconds - echo - hold;
          if (rtt >= 0 && rtt < 5000) {
            rttMs = rttMs < 0 ? rtt : ((rttMs * 3 + rtt) / 4).round();
          }
        }
        final seq = (j['seq'] as num?)?.toInt() ?? 0;
        if (_lastRemoteSeq >= 0 && seq > _lastRemoteSeq) {
          _expected += seq - _lastRemoteSeq;
          _received += 1;
        }
        _lastRemoteSeq = seq;
      } catch (_) {}
    };
    final dataInit = RTCDataChannelInit()
      ..negotiated = true
      ..id = 1
      ..ordered = true;
    final data = await conn.createDataChannel('data', dataInit);
    _data = data;
    data.onMessage = (m) {
      if (m.isBinary) {
        onBinary?.call(m.binary);
        return;
      }
      try {
        final j = jsonDecode(m.text);
        if (j is Map) onData?.call(Map<String, dynamic>.from(j));
      } catch (_) {}
    };
  }

  /// O outro lado entende chat e música e o canal confiável está aberto.
  bool get dataReady =>
      remoteCaps >= kLinkCaps &&
      _data?.state == RTCDataChannelState.RTCDataChannelOpen;

  bool sendData(Map<String, dynamic> msg) {
    final ch = _data;
    if (ch == null || !dataReady) return false;
    try {
      ch.send(RTCDataChannelMessage(jsonEncode(msg)));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Envia um bloco de arquivo, esperando a fila do canal esvaziar para não
  /// tomar a banda da voz. Retorna false se o link caiu.
  Future<bool> sendBytes(Uint8List bytes) async {
    final ch = _data;
    if (ch == null) return false;
    try {
      var waited = 0;
      while ((await ch.getBufferedAmount()) > 128 * 1024) {
        if (_disposed || !dataReady || waited > 20000) return false;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        waited += 30;
      }
      if (_disposed || !dataReady) return false;
      await ch.send(RTCDataChannelMessage.fromBinary(bytes));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Atualiza o atraso do buffer de áudio com os totais do getStats.
  void feedJitterBuffer(double delaySeconds, double emitted) {
    final dc = emitted - _jbCount;
    if (dc >= 2000) {
      bufferMs = ((delaySeconds - _jbDelay) / dc * 1000).round();
      _jbDelay = delaySeconds;
      _jbCount = emitted;
    } else if (dc < 0) {
      _jbDelay = delaySeconds;
      _jbCount = emitted;
    }
  }

  Future<void> makeOffer() async {
    await ready;
    final conn = pc;
    if (conn == null) return;
    final offer = await conn.createOffer({});
    await conn.setLocalDescription(offer);
    sendSignal({'t': 'offer', 'to': remoteId, 'sid': sid, 'sdp': offer.sdp});
  }

  Future<void> onOffer(String sdp) async {
    await ready;
    final conn = pc;
    if (conn == null) return;
    await conn.setRemoteDescription(
      RTCSessionDescription(tuneOpus(sdp, bitrate), 'offer'),
    );
    await _flushCandidates();
    final answer = await conn.createAnswer({});
    await conn.setLocalDescription(answer);
    sendSignal({'t': 'answer', 'to': remoteId, 'sid': sid, 'sdp': answer.sdp});
  }

  Future<void> onAnswer(String sdp) async {
    await ready;
    final conn = pc;
    if (conn == null) return;
    await conn.setRemoteDescription(
      RTCSessionDescription(tuneOpus(sdp, bitrate), 'answer'),
    );
    await _flushCandidates();
  }

  Future<void> onCandidate(Map<String, dynamic> cand) async {
    final c = RTCIceCandidate(
      cand['candidate'] as String?,
      cand['sdpMid'] as String?,
      (cand['sdpMLineIndex'] as num?)?.toInt(),
    );
    if (!_remoteSet) {
      _pending.add(c);
      return;
    }
    try {
      await pc?.addCandidate(c);
    } catch (_) {}
  }

  Future<void> _flushCandidates() async {
    _remoteSet = true;
    for (final c in List.of(_pending)) {
      try {
        await pc?.addCandidate(c);
      } catch (_) {}
    }
    _pending.clear();
  }

  void heartbeat({required bool tx, required bool muted, double gain = 1}) {
    final ch = _ctl;
    if (ch == null || ch.state != RTCDataChannelState.RTCDataChannelOpen) {
      return;
    }
    try {
      ch.send(
        RTCDataChannelMessage(
          jsonEncode({
            'seq': _seq++,
            'tx': tx,
            'muted': muted,
            'v': kLinkCaps,
            if (gain > 1.001) 'g': (gain * 100).round(),
            'ts': _clock.elapsedMilliseconds,
            if (_remoteTs >= 0) 'echo': _remoteTs,
            if (_remoteTs >= 0)
              'hold': _clock.elapsedMilliseconds - _remoteTsAt,
          }),
        ),
      );
    } catch (_) {}
  }

  LinkState get state {
    final seen = lastSeen;
    final now = DateTime.now();
    if (seen == null) {
      return now.difference(created).inSeconds < 8
          ? LinkState.connecting
          : LinkState.lost;
    }
    final ms = now.difference(seen).inMilliseconds;
    if (ms < 1500) return LinkState.connected;
    if (ms < 4000) return LinkState.degraded;
    return LinkState.lost;
  }

  /// Qualidade de 0 a 4 pela fração de heartbeats que chegaram na última janela.
  int takeQuality() {
    final s = state;
    if (s == LinkState.lost || s == LinkState.connecting) return 0;
    if (s == LinkState.degraded) return 1;
    final ratio = _expected == 0 ? 1.0 : _received / _expected;
    _received = 0;
    _expected = 0;
    if (ratio > 0.97) return 4;
    if (ratio > 0.88) return 3;
    if (ratio > 0.7) return 2;
    return 1;
  }

  Future<void> dispose() async {
    _disposed = true;
    onData = null;
    onBinary = null;
    try {
      await _ctl?.close();
    } catch (_) {}
    try {
      await _data?.close();
    } catch (_) {}
    try {
      await pc?.close();
    } catch (_) {}
    pc = null;
  }
}

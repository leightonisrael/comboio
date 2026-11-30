import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';

import 'discovery.dart';
import 'feedback_service.dart';
import 'music_player.dart';
import 'music_share.dart';
import 'peer_link.dart';
import 'platform_bridge.dart';
import 'protocol.dart';
import 'settings_store.dart';
import 'signaling_client.dart';
import 'signaling_host.dart';

enum RoomPhase { idle, starting, active, reconnecting }

/// O que a tela mostra de cada piloto remoto.
class PilotView {
  PilotView(this.info);

  PeerInfo info;
  LinkState state = LinkState.connecting;
  double level = 0;
  bool talking = false;
  bool muted = false;
  int quality = 0;
  bool everConnected = false;
  DateTime? lostSince;

  /// O app dele aceita chat e música (versões antigas só têm voz).
  bool data = false;

  /// Ida e volta na rede e espera no buffer de áudio, em ms (-1 sem medida).
  int rttMs = -1;
  int bufferMs = -1;
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.fromId,
    required this.name,
    required this.color,
    required this.text,
    required this.at,
    required this.mine,
  });

  final String id;
  final String fromId;
  final String name;
  final int color;
  final String text;
  final DateTime at;
  final bool mine;
}

const kMaxChatChars = 280;

/// Respostas prontas: um toque, sem digitar de luva.
const kQuickReplies = [
  'Vamos parar',
  'Preciso abastecer',
  'Tudo certo',
  'Devagar',
  'Perigo na pista',
  'Me esperem',
];

/// Orquestra a sala: sinalização, conexões de áudio, VOX/PTT, reconexão e avisos.
class RoomController extends ChangeNotifier implements MusicTransport {
  RoomController(this.settings, this.feedback, this.platform) {
    volume = settings.volume;
    micGain = settings.micGain;
    music = MusicShare(
      selfId: settings.peerId,
      transport: this,
      createPlayer: JustMusicPlayer.new,
      tempDir: _musicDir,
      onChanged: notifyListeners,
    )..volume = settings.musicVolume;
  }

  final Settings settings;
  final FeedbackService feedback;
  final PlatformBridge platform;

  RoomPhase phase = RoomPhase.idle;
  bool isHost = false;
  String roomName = '';
  String pin = '';
  String? hostIp;
  String? hostId;

  /// Mensagem para a Home depois que a sala termina por causa externa.
  String? endReason;

  final pilots = <String, PilotView>{};
  List<String> localIps = const [];

  bool muted = false;

  /// Fone mudo: para de ouvir os outros pilotos sem sair da sala.
  bool deafened = false;

  /// Áudio saindo pelo alto-falante do celular em vez do capacete.
  bool speaker = false;
  bool pttDown = false;
  bool transmitting = false;
  double localLevel = 0;
  double volume = 1.0;

  /// Reforço da minha voz (1 a 3). O microfone não é amplificado aqui: o
  /// valor vai junto com a conexão e o celular de quem ouve aumenta o volume.
  double micGain = 1.0;
  final _appliedVolume = <String, double>{};

  /// Nível da minha voz como os outros recebem (0..1), para o medidor.
  double get sentLevel =>
      transmitting ? (localLevel * micGain * 2.5).clamp(0.0, 1.0) : 0;

  /// Mensagens de texto desta sala (somem ao sair) e quantas não foram lidas.
  final chat = <ChatMessage>[];
  int unread = 0;
  bool chatOpen = false;

  late final MusicShare music;
  final _dataReady = <String, PeerLink>{};

  HelmetStatus helmet = const HelmetStatus.unknown();

  final _links = <String, PeerLink>{};
  final _lastOffer = <String, DateTime>{};
  Signaling? _sig;
  StreamSubscription<Map<String, dynamic>>? _sub;
  MediaStream? _local;
  Timer? _tick;
  Timer? _stats;
  int _ticks = 0;
  bool _statsBusy = false;
  DateTime _voxHold = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _duckHold = DateTime.fromMillisecondsSinceEpoch(0);
  int _session = 0;

  PeerInfo get _self => PeerInfo(
    id: settings.peerId,
    name: settings.name,
    color: settings.colorIndex,
  );

  TalkMode get mode => settings.mode;
  bool get inRoom => phase != RoomPhase.idle;

  // ---------------------------------------------------------------- entrada

  Future<void> createRoom() async {
    if (inRoom) return;
    final session = ++_session;
    phase = RoomPhase.starting;
    endReason = null;
    isHost = true;
    roomName = 'Sala de ${settings.name}';
    pin = settings.pin;
    hostId = settings.peerId;
    notifyListeners();
    try {
      await _startMedia();
      final host = SignalingHost(self: _self, pin: pin, roomName: roomName);
      await host.start();
      if (session != _session) {
        await host.close();
        return;
      }
      _attach(host);
      localIps = (await localAddresses()).map((a) => a.address).toList();
      phase = RoomPhase.active;
      notifyListeners();
      feedback.say('Sala criada');
    } catch (e) {
      await _teardown();
      endReason = 'Não foi possível criar a sala. ${_describe(e)}';
      notifyListeners();
    }
  }

  /// Retorna null em caso de sucesso, ou o erro para a tela tratar.
  Future<JoinError?> joinRoom(
    String ip,
    String pinCode, {
    String? knownHostId,
  }) async {
    if (inRoom) return null;
    final session = ++_session;
    phase = RoomPhase.starting;
    endReason = null;
    isHost = false;
    hostIp = ip;
    hostId = knownHostId;
    pin = pinCode;
    notifyListeners();
    try {
      final client = await SignalingClient.connect(
        host: ip,
        self: _self,
        pin: pinCode,
      );
      if (session != _session) {
        await client.close();
        return null;
      }
      await _startMedia();
      roomName = client.roomName;
      _attach(client);
      phase = RoomPhase.active;
      for (final p in client.peers) {
        _addPeer(p);
      }
      if (client.peers.isNotEmpty) hostId ??= client.peers.first.id;
      if (hostId != null) settings.rememberPin(hostId!, pinCode);
      notifyListeners();
      return null;
    } on JoinError catch (e) {
      await _teardown();
      notifyListeners();
      return e;
    } catch (e) {
      await _teardown();
      notifyListeners();
      return JoinError(_isMicError(e) ? 'mic' : 'network');
    }
  }

  bool _isMicError(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('permission') ||
        s.contains('notallowed') ||
        s.contains('getusermedia');
  }

  Future<void> leave({String? reason}) async {
    if (!inRoom) return;
    _session++;
    _sig?.send({'t': isHost ? 'room-closed' : 'bye'});
    // Dá tempo de o aviso sair antes de fechar o socket.
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await _teardown();
    endReason = reason;
    notifyListeners();
  }

  // ------------------------------------------------------------------ mídia

  Future<void> _startMedia() async {
    await platform.startBackground(
      roomName.isEmpty ? 'Conversa ativa' : roomName,
    );
    await platform.configureAudio();
    _local = await navigator.mediaDevices.getUserMedia({
      'audio': {
        'echoCancellation': true,
        'noiseSuppression': true,
        'autoGainControl': true,
        'googHighpassFilter': true,
      },
      'video': false,
    });
    await platform.routeToHelmet();
    await platform.keepScreenOn(settings.keepScreenOn);
    await platform.lowLatencyWifi(true);
    muted = false;
    deafened = false;
    speaker = false;
    pttDown = false;
    _applyGate(force: true);
  }

  void _attach(Signaling sig) {
    _sub?.cancel();
    _sig = sig;
    _sub = sig.messages.listen(_onMessage);
    _tick ??= Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _onTick(),
    );
    _stats ??= Timer.periodic(
      const Duration(milliseconds: 120),
      (_) => _pollStats(),
    );
  }

  Future<void> _teardown() async {
    _tick?.cancel();
    _tick = null;
    _stats?.cancel();
    _stats = null;
    await _sub?.cancel();
    _sub = null;
    final sig = _sig;
    _sig = null;
    for (final l in _links.values.toList()) {
      await l.dispose();
    }
    _links.clear();
    _appliedVolume.clear();
    _dataReady.clear();
    _lastOffer.clear();
    pilots.clear();
    await music.dispose();
    chat.clear();
    unread = 0;
    chatOpen = false;
    try {
      await sig?.close();
    } catch (_) {}
    final local = _local;
    _local = null;
    if (local != null) {
      for (final t in local.getTracks()) {
        try {
          await t.stop();
        } catch (_) {}
      }
      try {
        await local.dispose();
      } catch (_) {}
    }
    await platform.keepScreenOn(false);
    await platform.lowLatencyWifi(false);
    await platform.stopBackground();
    phase = RoomPhase.idle;
    transmitting = false;
    localLevel = 0;
    isHost = false;
  }

  // ----------------------------------------------------------- sinalização

  void _onMessage(Map<String, dynamic> m) {
    final from = m['from'] as String?;
    switch (m['t']) {
      case 'peer-joined':
        _addPeer(
          PeerInfo.fromJson(Map<String, dynamic>.from(m['peer'] as Map)),
        );
      case 'peer-left':
        final id = '${m['id']}';
        if (m['reason'] == 'bye') {
          final gone = pilots.remove(id);
          _links.remove(id)?.dispose();
          _dataReady.remove(id);
          music.onPeerGone(id, left: true);
          _lastOffer.remove(id);
          if (gone != null) feedback.say('${gone.info.name} saiu da sala');
        }
      // Queda sem aviso: o heartbeat decide quando marcar como fora do alcance.
      case 'offer':
        if (from != null) _onOffer(from, m);
      case 'answer':
        final link = _links[from];
        if (link != null && link.sid == m['sid']) {
          link.onAnswer('${m['sdp']}').catchError((_) {});
        }
      case 'candidate':
        final link = _links[from];
        if (link != null && link.sid == m['sid']) {
          link.onCandidate(Map<String, dynamic>.from(m['cand'] as Map));
        }
      case 'room-closed':
        leave(reason: 'O host encerrou a sala.');
        feedback.say('Sala encerrada', strong: true);
        return;
      case '_closed':
        if (!isHost && phase == RoomPhase.active) {
          phase = RoomPhase.reconnecting;
          _reconnectLoop(_session);
        }
    }
    notifyListeners();
  }

  void _addPeer(PeerInfo info) {
    if (info.id == settings.peerId) return;
    final view = pilots.putIfAbsent(info.id, () => PilotView(info));
    view.info = info;
    if (_isOfferer(info.id)) _startOffer(info.id);
  }

  /// Entre dois pilotos, quem tem o id menor envia a oferta.
  bool _isOfferer(String remoteId) => settings.peerId.compareTo(remoteId) < 0;

  PeerLink _newLink(String remoteId, String sid) {
    _links.remove(remoteId)?.dispose();
    final link = PeerLink(
      remoteId: remoteId,
      sid: sid,
      bitrate: settings.bitrate,
      sendSignal: (msg) => _sig?.send(msg),
    );
    _links[remoteId] = link;
    link.onData = (m) => _onData(remoteId, link, m);
    link.onBinary = (b) {
      if (identical(_links[remoteId], link)) music.onBinary(remoteId, b);
    };
    link.start(_local!);
    return link;
  }

  void _startOffer(String remoteId) {
    if (_local == null) return;
    _lastOffer[remoteId] = DateTime.now();
    _newLink(remoteId, randomHex(4)).makeOffer().catchError((_) {});
  }

  void _onOffer(String from, Map<String, dynamic> m) {
    if (_local == null) return;
    pilots.putIfAbsent(
      from,
      () => PilotView(PeerInfo(id: from, name: 'Piloto', color: 0)),
    );
    _newLink(from, '${m['sid']}').onOffer('${m['sdp']}').catchError((_) {});
  }

  Future<void> _reconnectLoop(int session) async {
    var attempt = 0;
    while (session == _session && phase == RoomPhase.reconnecting) {
      try {
        final client = await SignalingClient.connect(
          host: hostIp!,
          self: _self,
          pin: pin,
          timeout: const Duration(milliseconds: 1800),
        );
        if (session != _session || phase != RoomPhase.reconnecting) {
          await client.close();
          return;
        }
        final old = _sig;
        _attach(client);
        old?.close();
        phase = RoomPhase.active;
        for (final p in client.peers) {
          _addPeer(p);
        }
        notifyListeners();
        return;
      } on JoinError catch (e) {
        if (e.code == 'auth' || e.code == 'version' || e.code == 'full') {
          if (hostId != null && e.code == 'auth') settings.forgetPin(hostId!);
          await leave(reason: e.message);
          return;
        }
      } catch (_) {}
      attempt++;
      await Future<void>.delayed(Duration(seconds: attempt < 30 ? 2 : 5));
    }
  }

  // ---------------------------------------------------------------- relógio

  void _onTick() {
    _ticks++;
    final beat = _ticks.isEven;
    final takeQuality = _ticks % 8 == 0;
    final now = DateTime.now();
    for (final e in pilots.entries) {
      final id = e.key;
      final view = e.value;
      final link = _links[id];
      if (beat) {
        link?.heartbeat(tx: transmitting, muted: muted, gain: micGain);
      }

      final next = link?.state ?? LinkState.lost;
      final prev = view.state;
      if (next != prev) {
        if (next == LinkState.connected) {
          if (!view.everConnected) {
            view.everConnected = true;
            feedback.say('${view.info.name} conectado');
          } else if (view.lostSince != null) {
            feedback.say('${view.info.name} reconectado');
          }
          view.lostSince = null;
        } else if (next == LinkState.lost &&
            view.everConnected &&
            view.lostSince == null) {
          view.lostSince = now;
          feedback.say('${view.info.name} fora do alcance', strong: true);
        }
        view.state = next;
      }
      // Canal de dados: avisa a música quando abre ou cai para este piloto.
      final ready = link != null && link.dataReady;
      if (ready && !identical(_dataReady[id], link)) {
        _dataReady[id] = link;
        music.onPeerReady(id);
      } else if (!ready && _dataReady.remove(id) != null) {
        music.onPeerGone(id);
      }
      view.data = ready;
      view.rttMs = link?.rttMs ?? -1;
      view.bufferMs = link?.bufferMs ?? -1;
      if (link != null) {
        view.muted = link.remoteMuted;
        view.talking =
            next == LinkState.connected && link.remoteTx && !link.remoteMuted;
        view.level = view.talking ? link.remoteLevel : 0;
        if (takeQuality) view.quality = link.takeQuality();
      } else {
        view.talking = false;
        view.level = 0;
        view.quality = 0;
      }

      // Quem é o ofertante refaz a conexão enquanto o link estiver caído.
      if (next == LinkState.lost &&
          phase == RoomPhase.active &&
          _isOfferer(id)) {
        final last = _lastOffer[id];
        if (last == null || now.difference(last).inSeconds >= 4) {
          _startOffer(id);
        }
      }
    }
    if (_ticks % 8 == 0) {
      _refreshHelmet();
      music.tick();
    }
    // Conexões novas nascem no volume normal, e o reforço pedido por cada
    // piloto pode mudar: aplica de novo sempre que o alvo for outro.
    setVolumeSilently();
    // A música abaixa enquanto alguém fala (inclusive você) e só volta 1,5 s
    // depois da última voz, para não oscilar entre as palavras.
    final voice =
        (transmitting && localLevel >= settings.voxThreshold) ||
        pilots.values.any((v) => v.talking && v.level > 0.02);
    if (voice) _duckHold = now.add(const Duration(milliseconds: 1500));
    music.setDucked(now.isBefore(_duckHold));
    notifyListeners();
  }

  Future<void> _refreshHelmet() async {
    final h = await platform.helmet();
    if (h.connected != helmet.connected || h.name != helmet.name) {
      final was = helmet;
      helmet = h;
      // Sem alerta na tela nem na voz: quando o capacete volta, só devolve o
      // áudio para ele.
      if (was.known && h.known && h.connected) {
        speaker = false;
        await platform.routeToHelmet();
      }
    }
  }

  Future<void> _pollStats() async {
    if (_statsBusy || _links.isEmpty) return;
    _statsBusy = true;
    try {
      var gotLocal = false;
      for (final link in _links.values.toList()) {
        final conn = link.pc;
        if (conn == null) continue;
        final reports = await conn.getStats();
        for (final r in reports) {
          final v = r.values;
          if (v['kind'] != 'audio') continue;
          final lvl = (v['audioLevel'] as num?)?.toDouble();
          if (lvl == null) continue;
          if (r.type == 'inbound-rtp') {
            link.remoteLevel = lvl;
            final jb = (v['jitterBufferDelay'] as num?)?.toDouble();
            final n = (v['jitterBufferEmittedCount'] as num?)?.toDouble();
            if (jb != null && n != null) link.feedJitterBuffer(jb, n);
          } else if (r.type == 'media-source' && !gotLocal) {
            localLevel = lvl;
            gotLocal = true;
          }
        }
      }
    } catch (_) {
    } finally {
      _statsBusy = false;
    }
    _applyGate();
  }

  // ------------------------------------------------------------ fala e mudo

  void _applyGate({bool force = false}) {
    final now = DateTime.now();
    bool want;
    if (muted) {
      want = false;
    } else {
      switch (mode) {
        case TalkMode.open:
          want = true;
        case TalkMode.ptt:
          want = pttDown;
        case TalkMode.vox:
          if (localLevel >= settings.voxThreshold) {
            _voxHold = now.add(const Duration(milliseconds: 900));
          }
          want = now.isBefore(_voxHold);
      }
    }
    if (want == transmitting && !force) return;
    transmitting = want;
    for (final t in _local?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      t.enabled = want;
    }
  }

  void toggleMute() {
    muted = !muted;
    _applyGate(force: true);
    feedback.say(muted ? 'Mudo' : 'Microfone aberto');
    notifyListeners();
  }

  void setMode(TalkMode m) {
    settings.mode = m;
    pttDown = false;
    _applyGate(force: true);
    feedback.say(m.spoken);
    notifyListeners();
  }

  void setPtt(bool down) {
    if (pttDown == down) return;
    pttDown = down;
    feedback.tick();
    _applyGate(force: true);
    notifyListeners();
  }

  void toggleDeafen() {
    deafened = !deafened;
    setVolumeSilently();
    feedback.say(deafened ? 'Fone mudo' : 'Fone aberto');
    notifyListeners();
  }

  void toggleSpeaker() {
    speaker = !speaker;
    platform.setSpeaker(speaker);
    feedback.say(speaker ? 'Alto-falante' : 'Capacete');
    notifyListeners();
  }

  /// 0 a 3: até 1 é o volume normal, acima disso o app amplifica a voz dos
  /// outros (reforço). No Android o reforço também sobe o volume de chamada
  /// do sistema ao máximo, senão amplificaria um som que o sistema abaixou.
  void setVolume(double v) {
    final wasBoost = volume > 1.001;
    volume = v.clamp(0.0, 3.0);
    settings.volume = volume;
    deafened = false;
    if (volume > 1.001 && !wasBoost) platform.maxCallVolume();
    setVolumeSilently();
    notifyListeners();
  }

  void setMicGain(double v) {
    micGain = v.clamp(1.0, 3.0);
    settings.micGain = micGain;
    notifyListeners();
  }

  void setVolumeSilently() {
    for (final e in _links.entries) {
      final link = e.value;
      final t = link.remoteTrack;
      if (t == null) continue;
      // O WebRTC aceita ganho de 0 a 10.
      final want = deafened ? 0.0 : (volume * link.remoteGain).clamp(0.0, 10.0);
      final key = '${e.key}/${link.sid}/${t.id}';
      if (_appliedVolume[key] == want) continue;
      _appliedVolume
        ..removeWhere((k, _) => k.startsWith('${e.key}/'))
        ..[key] = want;
      platform.setTrackVolume(t, want);
    }
  }

  // -------------------------------------------------------- chat e música

  void _onData(String from, PeerLink link, Map<String, dynamic> m) {
    if (!identical(_links[from], link)) return;
    final k = '${m['k']}';
    if (k == 'chat') {
      _onChat(from, m);
    } else if (k.startsWith('mu-')) {
      music.onMessage(from, m);
    }
  }

  void _onChat(String from, Map<String, dynamic> m) {
    final id = '${m['id']}';
    var text = '${m['text'] ?? ''}'.trim();
    if (text.isEmpty || chat.any((c) => c.id == id)) return;
    if (text.length > kMaxChatChars) text = text.substring(0, kMaxChatChars);
    final info = pilots[from]?.info;
    final name = info?.name ?? 'Piloto';
    chat.add(
      ChatMessage(
        id: id,
        fromId: from,
        name: name,
        color: info?.color ?? 0,
        text: text,
        at: DateTime.now(),
        mine: false,
      ),
    );
    if (chat.length > 200) chat.removeAt(0);
    if (!chatOpen) unread++;
    if (settings.readMessages) {
      feedback.say('$name disse: $text');
    } else {
      feedback.say('Mensagem de $name');
    }
    notifyListeners();
  }

  /// Envia para todos na sala. Retorna false se ninguém pôde receber.
  bool sendChat(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return false;
    if (text.length > kMaxChatChars) text = text.substring(0, kMaxChatChars);
    final msg = {'k': 'chat', 'id': randomHex(6), 'text': text};
    var sent = 0;
    for (final link in _links.values) {
      if (link.sendData(msg)) sent++;
    }
    if (sent == 0) return false;
    chat.add(
      ChatMessage(
        id: '${msg['id']}',
        fromId: settings.peerId,
        name: settings.name,
        color: settings.colorIndex,
        text: text,
        at: DateTime.now(),
        mine: true,
      ),
    );
    feedback.tick();
    notifyListeners();
    return true;
  }

  void setChatOpen(bool open) {
    chatOpen = open;
    if (open && unread != 0) {
      unread = 0;
      notifyListeners();
    }
  }

  /// Pilotos conectados cujo app é antigo e não recebe chat nem música.
  List<String> get voiceOnlyPilots => [
    for (final v in pilots.values)
      if (v.state == LinkState.connected && !v.data) v.info.name,
  ];

  void setMusicVolume(double v) {
    settings.musicVolume = v;
    music.setVolume(v);
  }

  Future<Directory> _musicDir() async {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/comboio_musica');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  @override
  List<String> get dataPeers => [
    for (final e in _links.entries)
      if (e.value.dataReady) e.key,
  ];

  @override
  bool sendData(String peer, Map<String, dynamic> msg) =>
      _links[peer]?.sendData(msg) ?? false;

  @override
  Future<bool> sendBytes(String peer, Uint8List bytes) async =>
      await _links[peer]?.sendBytes(bytes) ?? false;

  @override
  int rttMs(String peer) => _links[peer]?.rttMs ?? -1;

  String _describe(Object e) {
    final s = e.toString();
    if (s.contains('SocketException')) return 'A porta de rede está em uso.';
    if (_isMicError(e)) return 'Permita o uso do microfone.';
    return '';
  }
}

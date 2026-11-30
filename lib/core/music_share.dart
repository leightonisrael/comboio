import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'protocol.dart';

/// Limites da música compartilhada.
const kMaxTrackBytes = 40 * 1024 * 1024;
const kMaxTracks = 20;
const kMusicExtensions = ['mp3', 'm4a', 'aac', 'wav', 'ogg', 'opus', 'flac'];

const _chunkBytes = 16 * 1024;

/// Uma faixa da fila. `path` só existe depois que o arquivo está inteiro
/// neste aparelho.
class MusicTrack {
  MusicTrack({required this.id, required this.name, required this.size});

  final String id;
  final String name;
  final int size;
  String? path;
  int received = 0;

  bool get ready => path != null;
  double get progress => ready ? 1 : (size <= 0 ? 0 : received / size);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'size': size};
}

/// Tocador local. A implementação real fica em `music_player.dart`.
abstract class MusicPlayer {
  Future<void> load(String path);
  void play();
  Future<void> pause();
  Future<void> seek(int ms);
  Future<void> setVolume(double v);
  int get positionMs;
  set onCompleted(void Function()? cb);
  Future<void> dispose();
}

/// Como a música fala com os outros pilotos (o canal confiável de cada link).
abstract class MusicTransport {
  List<String> get dataPeers;
  bool sendData(String peer, Map<String, dynamic> msg);
  Future<bool> sendBytes(String peer, Uint8List bytes);
  int rttMs(String peer);
}

class _Incoming {
  _Incoming(this.track, this.peer, this.file, this.sink);

  final MusicTrack track;
  final String peer;
  final File file;
  final IOSink sink;
}

/// Música da sala: um piloto (o "DJ") escolhe arquivos do próprio celular, o
/// app copia cada arquivo para os outros pela rede local e todos tocam a mesma
/// faixa no mesmo ponto. Só o DJ muda a fila; os outros pedem.
class MusicShare {
  MusicShare({
    required this.selfId,
    required this.transport,
    required this.createPlayer,
    required this.tempDir,
    required this.onChanged,
    int Function()? now,
  }) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final String selfId;
  final MusicTransport transport;
  final MusicPlayer Function() createPlayer;
  final Future<Directory> Function() tempDir;
  final void Function() onChanged;
  final int Function() _now;

  String? dj;
  final tracks = <MusicTrack>[];
  int index = 0;
  bool playing = false;

  /// Volume da música neste aparelho (0..1) e se este piloto quer ouvir.
  double volume = 0.7;
  bool listening = true;

  int _pos = 0;
  int _posAt = 0;
  int _rev = 0;
  int _epoch = 0;
  bool _ducked = false;

  MusicPlayer? _player;
  String? _loadedId;
  bool _playingNow = false;
  bool _syncing = false;
  bool _syncAgain = false;

  final _queues = <String, List<String>>{};
  final _pumping = <String>{};
  final _gen = <String, int>{};
  _Incoming? _incoming;
  String _lastHave = '';
  int _lastNotify = 0;

  bool get active => dj != null;
  bool get isDj => dj == selfId;
  MusicTrack? get current => index < tracks.length ? tracks[index] : null;

  /// Posição da faixa atual para a tela, em ms.
  int get positionMs {
    final p = _player;
    if (p != null && _playingNow) return p.positionMs;
    return _pos;
  }

  // ------------------------------------------------------------ ações do DJ

  /// Acrescenta arquivos à fila e vira DJ. Retorna um aviso para a tela
  /// quando algum arquivo fica de fora, ou null.
  Future<String?> addFiles(List<({String name, String path})> files) async {
    String? warn;
    if (!isDj) {
      await _reset();
      dj = selfId;
      _rev += 10;
    }
    final dir = await tempDir();
    final epoch = _epoch;
    for (final f in files) {
      if (tracks.length >= kMaxTracks) {
        warn = 'A fila aceita até $kMaxTracks músicas.';
        break;
      }
      final src = File(f.path);
      final size = await src.length();
      if (size > kMaxTrackBytes || size == 0) {
        warn = 'Arquivos com mais de 40 MB ficam de fora.';
        continue;
      }
      final id = randomHex(6);
      final ext = _ext(f.name);
      final copy = await src.copy('${dir.path}/$id.$ext');
      if (epoch != _epoch) return null;
      tracks.add(
        MusicTrack(id: id, name: _clean(f.name), size: size)
          ..path = copy.path
          ..received = size,
      );
    }
    if (tracks.isEmpty) {
      dj = null;
      onChanged();
      return warn ?? 'Nenhum arquivo de áudio foi escolhido.';
    }
    if (!playing && _pos == 0 && _loadedId == null) playing = true;
    _broadcast();
    for (final peer in transport.dataPeers) {
      _offer(peer, const []);
    }
    _sync();
    return warn;
  }

  void togglePlay() {
    if (!isDj) return _request('toggle');
    if (current == null) return;
    _pos = positionMs;
    playing = !playing;
    _broadcast();
    _sync();
  }

  void next() {
    if (!isDj) return _request('next');
    if (tracks.isEmpty) return;
    _jump((index + 1) % tracks.length);
  }

  void previous() {
    if (!isDj) return _request('prev');
    if (tracks.isEmpty) return;
    // Mais de 3 s tocados: volta ao início da mesma faixa.
    _jump(
      positionMs > 3000 ? index : (index - 1 + tracks.length) % tracks.length,
    );
  }

  void playAt(int i) {
    if (!isDj || i < 0 || i >= tracks.length) return;
    _jump(i);
  }

  void _jump(int i) {
    index = i;
    _pos = 0;
    _loadedId = null;
    playing = true;
    _broadcast();
    _sync();
  }

  /// O DJ encerra a música para todos.
  Future<void> stop() async {
    if (!isDj) return;
    for (final peer in transport.dataPeers) {
      transport.sendData(peer, {'k': 'mu-stop'});
    }
    await _reset();
    onChanged();
  }

  void _request(String op) {
    final d = dj;
    if (d != null) transport.sendData(d, {'k': 'mu-req', 'op': op});
  }

  // ------------------------------------------------------- ajustes locais

  void setVolume(double v) {
    volume = v.clamp(0.0, 1.0);
    _applyVolume();
    onChanged();
  }

  void setListening(bool v) {
    listening = v;
    _sync();
    onChanged();
  }

  /// Abaixa a música enquanto alguém fala.
  void setDucked(bool v) {
    if (_ducked == v) return;
    _ducked = v;
    _applyVolume();
  }

  void _applyVolume() {
    _player?.setVolume(volume * (_ducked ? 0.25 : 1)).catchError((_) {});
  }

  // ------------------------------------------------------------ rede: saída

  Map<String, dynamic> _state() => {
    'k': 'mu-state',
    'dj': dj,
    'rev': _rev,
    'tracks': [for (final t in tracks) t.toJson()],
    'index': index,
    'playing': playing,
    'pos': positionMs,
  };

  void _broadcast() {
    if (!isDj) return;
    _rev++;
    final s = _state();
    for (final peer in transport.dataPeers) {
      transport.sendData(peer, s);
    }
    onChanged();
  }

  /// Chamado a cada ~2 s pela sala: o DJ repete o estado (quem perdeu uma
  /// mensagem se acerta) e os outros corrigem o ponto da música.
  void tick() {
    if (!active) return;
    if (isDj) {
      if (playing) _broadcast();
    } else {
      _sync();
    }
  }

  /// Um link novo (ou refeito) com `peer` ficou pronto para dados.
  void onPeerReady(String peer) {
    _gen[peer] = (_gen[peer] ?? 0) + 1;
    _queues.remove(peer);
    _abortIncoming(peer);
    if (isDj) {
      transport.sendData(peer, _state());
    } else if (peer == dj) {
      _lastHave = '';
    }
  }

  /// O link com `peer` caiu. `left` quando ele saiu da sala de vez.
  void onPeerGone(String peer, {bool left = false}) {
    _gen[peer] = (_gen[peer] ?? 0) + 1;
    _queues.remove(peer);
    _abortIncoming(peer);
    if (left && peer == dj) {
      _reset().then((_) => onChanged());
    }
  }

  void _offer(String peer, List<String> have) {
    if (!isDj) return;
    final q = _queues.putIfAbsent(peer, () => []);
    final cur = current?.id;
    for (final t in tracks) {
      if (have.contains(t.id) || q.contains(t.id)) continue;
      // A faixa que está tocando vai na frente.
      if (t.id == cur) {
        q.insert(0, t.id);
      } else {
        q.add(t.id);
      }
    }
    _pump(peer);
  }

  Future<void> _pump(String peer) async {
    if (_pumping.contains(peer)) return;
    _pumping.add(peer);
    final gen = _gen[peer] ?? 0;
    final epoch = _epoch;
    bool stale() => epoch != _epoch || gen != (_gen[peer] ?? 0) || !isDj;
    try {
      while (!stale()) {
        final q = _queues[peer];
        if (q == null || q.isEmpty) break;
        final id = q.first;
        final t = tracks.where((t) => t.id == id).firstOrNull;
        final path = t?.path;
        if (t == null || path == null) {
          q.remove(id);
          continue;
        }
        if (!transport.sendData(peer, {
          'k': 'mu-file',
          'id': id,
          'size': t.size,
        })) {
          break;
        }
        final raf = await File(path).open();
        var ok = true;
        try {
          while (true) {
            final bytes = await raf.read(_chunkBytes);
            if (bytes.isEmpty) break;
            if (stale() || !await transport.sendBytes(peer, bytes)) {
              ok = false;
              break;
            }
          }
        } finally {
          await raf.close();
        }
        if (!ok || stale()) break;
        transport.sendData(peer, {'k': 'mu-file-end', 'id': id});
        _queues[peer]?.remove(id);
      }
    } catch (_) {
    } finally {
      _pumping.remove(peer);
    }
  }

  // ---------------------------------------------------------- rede: entrada

  void onMessage(String peer, Map<String, dynamic> m) {
    switch (m['k']) {
      case 'mu-state':
        _onState(peer, m);
      case 'mu-have':
        if (isDj) {
          _offer(peer, [for (final id in (m['ids'] as List? ?? [])) '$id']);
        }
      case 'mu-file':
        _onFileBegin(peer, m);
      case 'mu-file-end':
        _onFileEnd(peer, '${m['id']}');
      case 'mu-req':
        if (!isDj) return;
        switch (m['op']) {
          case 'toggle':
            togglePlay();
          case 'next':
            next();
          case 'prev':
            previous();
        }
      case 'mu-stop':
        if (peer == dj) _reset().then((_) => onChanged());
    }
  }

  Future<void> _onState(String peer, Map<String, dynamic> m) async {
    // Cada DJ só fala por si.
    if (m['dj'] != peer) return;
    final rev = (m['rev'] as num?)?.toInt() ?? 0;
    if (rev <= _rev && active) return;
    if (dj != peer) await _reset();
    dj = peer;
    _rev = rev;

    final wanted = <MusicTrack>[];
    for (final raw in (m['tracks'] as List? ?? []).take(kMaxTracks)) {
      final j = Map<String, dynamic>.from(raw as Map);
      final id = '${j['id']}';
      final size = (j['size'] as num?)?.toInt() ?? 0;
      if (!RegExp(r'^[0-9a-f]{4,32}$').hasMatch(id)) continue;
      if (size <= 0 || size > kMaxTrackBytes) continue;
      wanted.add(
        tracks.where((t) => t.id == id).firstOrNull ??
            MusicTrack(id: id, name: _clean('${j['name']}'), size: size),
      );
    }
    for (final old in tracks) {
      if (wanted.contains(old)) continue;
      if (_incoming?.track == old) _abortIncoming(peer);
      _delete(old.path);
    }
    tracks
      ..clear()
      ..addAll(wanted);

    final i = (m['index'] as num?)?.toInt() ?? 0;
    index = tracks.isEmpty ? 0 : i.clamp(0, tracks.length - 1);
    playing = m['playing'] == true;
    _pos = (m['pos'] as num?)?.toInt() ?? 0;
    _posAt = _now();

    final missing = tracks.where((t) => !t.ready).map((t) => t.id).join(',');
    final key = '${tracks.map((t) => t.id).join(',')}|$missing';
    if (missing.isNotEmpty && key != _lastHave && _incoming == null) {
      _lastHave = key;
      transport.sendData(peer, {
        'k': 'mu-have',
        'ids': [
          for (final t in tracks)
            if (t.ready) t.id,
        ],
      });
    }
    _sync();
    onChanged();
  }

  Future<void> _onFileBegin(String peer, Map<String, dynamic> m) async {
    if (peer != dj) return;
    _abortIncoming(peer);
    final t = tracks.where((t) => t.id == '${m['id']}').firstOrNull;
    if (t == null || t.ready) return;
    final dir = await tempDir();
    final file = File('${dir.path}/${t.id}.${_ext(t.name)}');
    t.received = 0;
    _incoming = _Incoming(t, peer, file, file.openWrite());
  }

  void onBinary(String peer, Uint8List bytes) {
    final inc = _incoming;
    if (inc == null || inc.peer != peer) return;
    inc.track.received += bytes.length;
    if (inc.track.received > inc.track.size) {
      _abortIncoming(peer);
      return;
    }
    inc.sink.add(bytes);
    final now = _now();
    if (now - _lastNotify > 300) {
      _lastNotify = now;
      onChanged();
    }
  }

  Future<void> _onFileEnd(String peer, String id) async {
    final inc = _incoming;
    if (inc == null || inc.peer != peer || inc.track.id != id) return;
    _incoming = null;
    final epoch = _epoch;
    try {
      await inc.sink.close();
    } catch (_) {}
    if (epoch != _epoch) {
      _delete(inc.file.path);
      return;
    }
    if (inc.track.received == inc.track.size) {
      inc.track.path = inc.file.path;
    } else {
      inc.track.received = 0;
      _delete(inc.file.path);
      _lastHave = '';
    }
    _sync();
    onChanged();
  }

  void _abortIncoming(String peer) {
    final inc = _incoming;
    if (inc == null || inc.peer != peer) return;
    _incoming = null;
    inc.track.received = 0;
    _lastHave = '';
    inc.sink
        .close()
        .catchError((_) {})
        .whenComplete(() => _delete(inc.file.path));
  }

  // --------------------------------------------------------------- tocador

  int _expected(String? from) {
    if (isDj || !playing) return _pos;
    final rtt = from == null ? -1 : transport.rttMs(from);
    return _pos + (_now() - _posAt) + (rtt > 0 ? rtt ~/ 2 : 0);
  }

  /// Leva o tocador local ao estado combinado. Chamadas concorrentes viram
  /// uma repetição no fim, para nunca haver dois comandos cruzados.
  Future<void> _sync() async {
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        await _syncOnce();
      } while (_syncAgain);
    } catch (_) {
    } finally {
      _syncing = false;
    }
  }

  Future<void> _syncOnce() async {
    final t = current;
    final path = t?.path;
    final p = _player;
    if (!active || t == null || path == null) {
      if (p != null && _playingNow) {
        _playingNow = false;
        await p.pause();
      }
      return;
    }
    final player = p ?? _newPlayer();
    if (_loadedId != t.id) {
      _playingNow = false;
      await player.load(path);
      _loadedId = t.id;
      _applyVolume();
    }
    final should = playing && (listening || isDj);
    if (!should) {
      if (_playingNow) {
        _playingNow = false;
        await player.pause();
      }
      return;
    }
    final want = _expected(dj);
    if (!_playingNow) {
      await player.seek(want);
      player.play();
      _playingNow = true;
    } else if (!isDj && (player.positionMs - want).abs() > 800) {
      await player.seek(want);
    }
  }

  MusicPlayer _newPlayer() {
    final player = createPlayer();
    _player = player;
    player.onCompleted = _onCompleted;
    return player;
  }

  void _onCompleted() {
    _playingNow = false;
    if (!isDj) return;
    if (index + 1 < tracks.length) {
      index++;
      _pos = 0;
      _loadedId = null;
    } else {
      index = 0;
      _pos = 0;
      _loadedId = null;
      playing = false;
    }
    _broadcast();
    _sync();
  }

  // --------------------------------------------------------------- limpeza

  Future<void> _reset() async {
    _epoch++;
    final inc = _incoming;
    _incoming = null;
    if (inc != null) {
      inc.sink
          .close()
          .catchError((_) {})
          .whenComplete(() => _delete(inc.file.path));
    }
    for (final t in tracks) {
      _delete(t.path);
    }
    tracks.clear();
    _queues.clear();
    dj = null;
    index = 0;
    playing = false;
    _pos = 0;
    _lastHave = '';
    _loadedId = null;
    _playingNow = false;
    final p = _player;
    _player = null;
    if (p != null) {
      p.onCompleted = null;
      try {
        await p.dispose();
      } catch (_) {}
    }
  }

  /// Ao sair da sala.
  Future<void> dispose() async {
    if (isDj) {
      for (final peer in transport.dataPeers) {
        transport.sendData(peer, {'k': 'mu-stop'});
      }
    }
    await _reset();
    _gen.clear();
  }

  void _delete(String? path) {
    if (path == null) return;
    File(path).delete().catchError((_) => File(path));
  }

  static String _ext(String name) {
    final i = name.lastIndexOf('.');
    final e = i < 0 ? '' : name.substring(i + 1).toLowerCase();
    return kMusicExtensions.contains(e) ? e : 'mp3';
  }

  static String _clean(String name) {
    var n = name.replaceAll(RegExp(r'[\x00-\x1f]'), ' ').trim();
    final i = n.lastIndexOf('.');
    if (i > 0 && kMusicExtensions.contains(n.substring(i + 1).toLowerCase())) {
      n = n.substring(0, i);
    }
    if (n.length > 80) n = n.substring(0, 80);
    return n.isEmpty ? 'Música' : n;
  }
}

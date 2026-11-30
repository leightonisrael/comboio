import 'dart:io';
import 'dart:typed_data';

import 'package:comboio/core/music_share.dart';
import 'package:flutter_test/flutter_test.dart';

class FakePlayer implements MusicPlayer {
  String? loaded;
  bool playing = false;
  int pos = 0;
  double vol = 1;
  void Function()? _done;

  @override
  set onCompleted(void Function()? cb) => _done = cb;
  void finish() => _done?.call();

  @override
  Future<void> load(String path) async => loaded = path;
  @override
  void play() => playing = true;
  @override
  Future<void> pause() async => playing = false;
  @override
  Future<void> seek(int ms) async => pos = ms;
  @override
  Future<void> setVolume(double v) async => vol = v;
  @override
  int get positionMs => pos;
  @override
  Future<void> dispose() async => playing = false;
}

/// Rede de mentira: entrega as mensagens entre os nós na ordem de envio.
class Net {
  final nodes = <String, Node>{};
  final cut = <String>{};
  var _chain = Future<void>.value();

  void deliver(String from, String to, Object payload) {
    if (cut.contains(from) || cut.contains(to)) return;
    _chain = _chain.then((_) async {
      final n = nodes[to];
      if (n == null) return;
      if (payload is Uint8List) {
        n.music.onBinary(from, payload);
      } else {
        n.music.onMessage(from, Map<String, dynamic>.from(payload as Map));
      }
      await Future<void>.delayed(Duration.zero);
    });
  }

  Future<void> settle() async {
    for (var i = 0; i < 40; i++) {
      await _chain;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

class Node implements MusicTransport {
  Node(this.id, this.net, this.dir) {
    net.nodes[id] = this;
    music = MusicShare(
      selfId: id,
      transport: this,
      createPlayer: () => player = FakePlayer(),
      tempDir: () async => dir,
      onChanged: () => changes++,
      now: () => clock,
    );
  }

  final String id;
  final Net net;
  final Directory dir;
  late final MusicShare music;
  FakePlayer? player;
  int changes = 0;
  int clock = 1000;

  @override
  List<String> get dataPeers => [
    for (final k in net.nodes.keys)
      if (k != id && !net.cut.contains(k) && !net.cut.contains(id)) k,
  ];

  @override
  bool sendData(String peer, Map<String, dynamic> msg) {
    if (!dataPeers.contains(peer)) return false;
    net.deliver(id, peer, Map<String, dynamic>.from(msg));
    return true;
  }

  @override
  Future<bool> sendBytes(String peer, Uint8List bytes) async {
    if (!dataPeers.contains(peer)) return false;
    net.deliver(id, peer, Uint8List.fromList(bytes));
    return true;
  }

  @override
  int rttMs(String peer) => 40;
}

void main() {
  late Directory root;
  late Net net;
  late Node a, b, c;

  Future<({String name, String path})> song(String name, int bytes) async {
    final f = File('${root.path}/src_$name');
    await f.writeAsBytes(List.generate(bytes, (i) => i % 251));
    return (name: name, path: f.path);
  }

  Node node(String id) =>
      Node(id, net, Directory('${root.path}/$id')..createSync());

  setUp(() {
    root = Directory.systemTemp.createTempSync('comboio_musica_');
    net = Net();
    a = node('aa');
    b = node('bb');
    c = node('cc');
  });

  tearDown(() async {
    for (final n in [a, b, c]) {
      await n.music.dispose();
    }
    await net.settle();
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('o arquivo chega inteiro e todos tocam a mesma faixa', () async {
    final s = await song('viagem.mp3', 50000);
    expect(await a.music.addFiles([s]), isNull);
    await net.settle();

    expect(a.music.isDj, isTrue);
    expect(a.player!.playing, isTrue);
    for (final n in [b, c]) {
      expect(n.music.dj, 'aa');
      expect(n.music.tracks.single.name, 'viagem');
      expect(n.music.tracks.single.ready, isTrue);
      final got = File(n.music.tracks.single.path!).readAsBytesSync();
      expect(got, File(s.path).readAsBytesSync());
      expect(n.player!.playing, isTrue);
    }
  });

  test('quem ouve entra no ponto certo, contando o tempo que passou', () async {
    await a.music.addFiles([await song('um.mp3', 20000)]);
    await net.settle();
    a.player!.pos = 30000;
    b.clock += 5000;
    b.player!.pos = 0;
    a.music.tick();
    await net.settle();
    b.music.tick();
    await net.settle();
    // 30 s do DJ + metade do ida e volta (20 ms); o relógio de b não andou
    // depois de receber o estado.
    expect(b.player!.pos, 30020);
  });

  test(
    'pausar e pular valem para todos, e ouvinte pede em vez de mandar',
    () async {
      await a.music.addFiles([
        await song('um.mp3', 20000),
        await song('dois.mp3', 20000),
      ]);
      await net.settle();

      b.music.togglePlay();
      await net.settle();
      expect(a.music.playing, isFalse);
      expect(a.player!.playing, isFalse);
      expect(c.player!.playing, isFalse);

      c.music.next();
      await net.settle();
      for (final n in [a, b, c]) {
        expect(n.music.index, 1);
        expect(n.music.current!.name, 'dois');
        expect(n.player!.playing, isTrue);
      }
    },
  );

  test(
    'ao fim da faixa o DJ passa para a próxima e para no fim da fila',
    () async {
      await a.music.addFiles([
        await song('um.mp3', 20000),
        await song('dois.mp3', 20000),
      ]);
      await net.settle();
      a.player!.finish();
      await net.settle();
      expect(b.music.index, 1);
      expect(b.music.playing, isTrue);
      a.player!.finish();
      await net.settle();
      expect(b.music.index, 0);
      expect(b.music.playing, isFalse);
    },
  );

  test('outro piloto assume a música e a fila antiga some', () async {
    await a.music.addFiles([await song('um.mp3', 20000)]);
    await net.settle();
    final old = b.music.tracks.single.path!;
    await b.music.addFiles([await song('outra.mp3', 30000)]);
    await net.settle();
    for (final n in [a, b, c]) {
      expect(n.music.dj, 'bb');
      expect(n.music.tracks.single.name, 'outra');
      expect(n.music.tracks.single.ready, isTrue);
    }
    expect(a.music.isDj, isFalse);
    expect(File(old).existsSync(), isFalse);
  });

  test('quem entra depois recebe a fila e o arquivo', () async {
    net.cut.add('cc');
    await a.music.addFiles([await song('um.mp3', 40000)]);
    await net.settle();
    expect(c.music.active, isFalse);

    net.cut.remove('cc');
    a.music.onPeerReady('cc');
    c.music.onPeerReady('aa');
    await net.settle();
    expect(c.music.tracks.single.ready, isTrue);
    expect(c.player!.playing, isTrue);
  });

  test(
    'parar de ouvir só vale para quem pediu; encerrar vale para todos',
    () async {
      await a.music.addFiles([await song('um.mp3', 20000)]);
      await net.settle();
      b.music.setListening(false);
      await net.settle();
      expect(b.player!.playing, isFalse);
      expect(c.player!.playing, isTrue);

      final path = c.music.tracks.single.path!;
      await a.music.stop();
      await net.settle();
      for (final n in [a, b, c]) {
        expect(n.music.active, isFalse);
      }
      expect(File(path).existsSync(), isFalse);
    },
  );

  test('a música abaixa enquanto alguém fala', () async {
    await a.music.addFiles([await song('um.mp3', 20000)]);
    await net.settle();
    b.music.setVolume(0.8);
    b.music.setDucked(true);
    expect(b.player!.vol, closeTo(0.2, 1e-9));
    b.music.setDucked(false);
    expect(b.player!.vol, closeTo(0.8, 1e-9));
  });

  test('estado de quem não é o DJ é ignorado', () async {
    await a.music.addFiles([await song('um.mp3', 20000)]);
    await net.settle();
    b.music.onMessage('cc', {
      'k': 'mu-state',
      'dj': 'aa',
      'rev': 999,
      'tracks': <dynamic>[],
      'index': 0,
      'playing': false,
      'pos': 0,
    });
    await net.settle();
    expect(b.music.tracks, hasLength(1));
    expect(b.music.playing, isTrue);
  });
}

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../core/music_share.dart';
import '../core/room_controller.dart';
import '../design/tokens.dart';
import '../design/widgets.dart';

/// Música da sala: quem escolhe os arquivos vira o DJ, os outros recebem uma
/// cópia pela rede local e ouvem a mesma faixa no mesmo ponto.
class MusicScreen extends StatefulWidget {
  const MusicScreen({super.key});

  @override
  State<MusicScreen> createState() => _MusicScreenState();
}

class _MusicScreenState extends State<MusicScreen> {
  RoomController? _room;
  bool _picking = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _room ??= Deps.of(context).room..addListener(_onRoom);
  }

  @override
  void dispose() {
    _room?.removeListener(_onRoom);
    super.dispose();
  }

  void _onRoom() {
    if (!_room!.inRoom && mounted) Navigator.of(context).maybePop();
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _pick() async {
    if (_picking) return;
    final room = _room!;
    setState(() => _picking = true);
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: kMusicExtensions,
      );
      final files = [
        for (final f in picked)
          if (f.path != null) (name: f.name, path: f.path!),
      ];
      if (files.isEmpty || !room.inRoom) return;
      final warn = await room.music.addFiles(files);
      if (warn != null) _say(warn);
    } catch (_) {
      _say('Não foi possível abrir os arquivos.');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = Deps.of(context).room;
    final p = context.pal;
    return Scaffold(
      appBar: AppBar(title: const Text('MÚSICA DA SALA')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: room,
          builder: (context, _) {
            final music = room.music;
            final old = room.voiceOnlyPilots;
            return ListView(
              padding: const EdgeInsets.all(Sp.md),
              children: [
                if (old.isNotEmpty) ...[
                  Text(
                    old.length == 1
                        ? '${old.first} usa uma versão antiga do app e não '
                              'recebe a música.'
                        : '${old.join(', ')} usam uma versão antiga do app e '
                              'não recebem a música.',
                    style: Ty.label.copyWith(color: p.warn),
                  ),
                  const SizedBox(height: Sp.md),
                ],
                if (!music.active)
                  _Empty(picking: _picking, onPick: _pick)
                else ...[
                  _NowPlaying(room: room),
                  const SizedBox(height: Sp.md),
                  _Transport(music: music),
                  const SizedBox(height: Sp.md),
                  _MusicVolume(room: room),
                  const SizedBox(height: Sp.lg),
                  Text('FILA', style: Ty.label.copyWith(color: p.textDim)),
                  const SizedBox(height: Sp.sm),
                  for (var i = 0; i < music.tracks.length; i++)
                    _TrackRow(music: music, i: i),
                  const SizedBox(height: Sp.md),
                  if (music.isDj) ...[
                    BigButton(
                      label: _picking ? 'Abrindo…' : 'Adicionar músicas',
                      icon: Icons.library_add_rounded,
                      kind: BigButtonKind.quiet,
                      height: Touch.min,
                      onPressed: _picking ? null : _pick,
                    ),
                    const SizedBox(height: Sp.md),
                    BigButton(
                      label: 'Encerrar a música',
                      kind: BigButtonKind.outlined,
                      height: Touch.min,
                      onPressed: music.stop,
                    ),
                  ] else ...[
                    BigButton(
                      label: music.listening
                          ? 'Parar de ouvir'
                          : 'Voltar a ouvir',
                      icon: music.listening
                          ? Icons.headset_off_rounded
                          : Icons.headset_rounded,
                      kind: BigButtonKind.quiet,
                      height: Touch.min,
                      onPressed: () => music.setListening(!music.listening),
                    ),
                    const SizedBox(height: Sp.md),
                    BigButton(
                      label: _picking ? 'Abrindo…' : 'Tocar as minhas',
                      kind: BigButtonKind.outlined,
                      height: Touch.min,
                      onPressed: _picking ? null : _pick,
                    ),
                    const SizedBox(height: Sp.sm),
                    Text(
                      'Tocar as suas músicas troca a fila de todos pela sua.',
                      textAlign: TextAlign.center,
                      style: Ty.label.copyWith(color: p.textDim),
                    ),
                  ],
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.picking, required this.onPick});

  final bool picking;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: Sp.lg),
        Icon(Icons.queue_music_rounded, size: 72, color: p.accentText),
        const SizedBox(height: Sp.md),
        Text(
          'NINGUÉM ESTÁ TOCANDO',
          textAlign: TextAlign.center,
          style: Ty.title.copyWith(color: p.text),
        ),
        const SizedBox(height: Sp.sm),
        Text(
          'Escolha arquivos de música guardados neste celular. O app envia uma '
          'cópia para cada piloto pela rede da sala e todos ouvem juntos. A '
          'música abaixa sozinha quando alguém fala.',
          textAlign: TextAlign.center,
          style: Ty.body.copyWith(color: p.textDim),
        ),
        const SizedBox(height: Sp.lg),
        BigButton(
          label: picking ? 'Abrindo…' : 'Escolher músicas',
          icon: Icons.library_music_rounded,
          onPressed: picking ? null : onPick,
        ),
        const SizedBox(height: Sp.md),
        Text(
          'Só arquivos (MP3, M4A, AAC, WAV, OGG, FLAC), até 40 MB cada. '
          'Aplicativos de streaming não deixam outro app pegar o som deles. '
          'Compartilhe apenas músicas que você pode compartilhar.',
          textAlign: TextAlign.center,
          style: Ty.label.copyWith(color: p.textDim),
        ),
      ],
    );
  }
}

String _clock(int ms) {
  final s = (ms < 0 ? 0 : ms) ~/ 1000;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class _NowPlaying extends StatelessWidget {
  const _NowPlaying({required this.room});

  final RoomController room;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final music = room.music;
    final t = music.current;
    final who = music.isDj
        ? 'VOCÊ ESTÁ TOCANDO'
        : 'TOCANDO POR ${(room.pilots[music.dj]?.info.name ?? 'PILOTO').toUpperCase()}';
    final String status;
    if (t == null) {
      status = 'Fila vazia';
    } else if (!t.ready) {
      status = 'Recebendo ${(t.progress * 100).round()}%';
    } else if (!music.playing) {
      status = 'Pausada · ${_clock(music.positionMs)}';
    } else if (!music.listening && !music.isDj) {
      status = 'Você parou de ouvir';
    } else {
      status = _clock(music.positionMs);
    }
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(who, style: Ty.label.copyWith(color: p.textDim)),
          const SizedBox(height: Sp.xs),
          Text(
            (t?.name ?? '—').toUpperCase(),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Ty.title.copyWith(color: p.text),
          ),
          const SizedBox(height: Sp.xs),
          Text(
            status,
            style: Ty.body.copyWith(
              color: music.playing && (t?.ready ?? false) ? p.live : p.textDim,
            ),
          ),
          if (t != null && !t.ready) ...[
            const SizedBox(height: Sp.sm),
            LinearProgressIndicator(
              value: t.progress,
              color: p.accent,
              backgroundColor: p.surfaceHigh,
            ),
          ],
        ],
      ),
    );
  }
}

class _Transport extends StatelessWidget {
  const _Transport({required this.music});

  final MusicShare music;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    Widget key(
      IconData icon,
      String label,
      VoidCallback onTap, {
      bool main = false,
    }) {
      return Expanded(
        flex: main ? 3 : 2,
        child: Semantics(
          button: true,
          label: label,
          child: Material(
            color: main ? p.accent : p.surfaceHigh,
            borderRadius: BorderRadius.circular(Rd.md),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                height: Touch.primary,
                child: Icon(icon, size: 40, color: main ? p.onAccent : p.text),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      children: [
        Row(
          children: [
            key(Icons.skip_previous_rounded, 'Música anterior', music.previous),
            const SizedBox(width: Sp.md),
            key(
              music.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              music.playing ? 'Pausar' : 'Tocar',
              music.togglePlay,
              main: true,
            ),
            const SizedBox(width: Sp.md),
            key(Icons.skip_next_rounded, 'Próxima música', music.next),
          ],
        ),
        if (!music.isDj) ...[
          const SizedBox(height: Sp.sm),
          Text(
            'Os botões pedem a quem está tocando; vale para todos.',
            textAlign: TextAlign.center,
            style: Ty.label.copyWith(color: p.textDim),
          ),
        ],
      ],
    );
  }
}

class _MusicVolume extends StatelessWidget {
  const _MusicVolume({required this.room});

  final RoomController room;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        Icon(Icons.music_note_rounded, size: 28, color: p.textDim),
        Expanded(
          child: Slider(
            value: room.music.volume,
            divisions: 10,
            semanticFormatterCallback: (v) =>
                'Volume da música ${(v * 100).round()} por cento',
            onChanged: room.setMusicVolume,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            '${(room.music.volume * 100).round()}%',
            textAlign: TextAlign.end,
            style: Ty.label.copyWith(color: p.textDim),
          ),
        ),
      ],
    );
  }
}

class _TrackRow extends StatelessWidget {
  const _TrackRow({required this.music, required this.i});

  final MusicShare music;
  final int i;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final t = music.tracks[i];
    final cur = i == music.index;
    return Padding(
      padding: const EdgeInsets.only(bottom: Sp.sm),
      child: Material(
        color: p.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Rd.sm),
          side: BorderSide(
            color: cur ? p.accent : p.border,
            width: cur ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: music.isDj ? () => music.playAt(i) : null,
          child: Container(
            constraints: const BoxConstraints(minHeight: Touch.min),
            padding: const EdgeInsets.symmetric(horizontal: Sp.md),
            child: Row(
              children: [
                Icon(
                  cur ? Icons.graphic_eq_rounded : Icons.music_note_rounded,
                  size: 26,
                  color: cur ? p.accentText : p.textDim,
                ),
                const SizedBox(width: Sp.sm + Sp.xs),
                Expanded(
                  child: Text(
                    t.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Ty.body.copyWith(color: p.text),
                  ),
                ),
                if (!t.ready) ...[
                  const SizedBox(width: Sp.sm),
                  Text(
                    t.received == 0
                        ? 'NA FILA'
                        : '${(t.progress * 100).round()}%',
                    style: Ty.label.copyWith(color: p.warn),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../core/peer_link.dart';
import '../core/room_controller.dart';
import '../core/settings_store.dart';
import '../design/tokens.dart';
import '../design/widgets.dart';
import 'chat_screen.dart';
import 'music_screen.dart';
import 'settings_screen.dart';

const double _gap = Sp.sm + Sp.xs;

class RoomScreen extends StatelessWidget {
  const RoomScreen({super.key});

  Future<void> _confirmLeave(BuildContext context, RoomController room) async {
    final p = context.pal;
    final leave = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Rd.lg)),
      ),
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(Sp.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                room.isHost ? 'ENCERRAR A SALA?' : 'SAIR DA SALA?',
                textAlign: TextAlign.center,
                style: Ty.headline.copyWith(color: p.text),
              ),
              if (room.isHost) ...[
                const SizedBox(height: Sp.sm),
                Text(
                  'Todos os pilotos serão desconectados.',
                  textAlign: TextAlign.center,
                  style: Ty.body.copyWith(color: p.textDim),
                ),
              ],
              const SizedBox(height: Sp.lg),
              BigButton(
                label: room.isHost ? 'Encerrar' : 'Sair',
                kind: BigButtonKind.danger,
                onPressed: () => Navigator.of(sheet).pop(true),
              ),
              const SizedBox(height: Sp.md),
              BigButton(
                label: 'Continuar na conversa',
                kind: BigButtonKind.outlined,
                onPressed: () => Navigator.of(sheet).pop(false),
              ),
            ],
          ),
        ),
      ),
    );
    if (leave == true) await room.leave();
  }

  @override
  Widget build(BuildContext context) {
    final room = Deps.of(context).room;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave(context, room);
      },
      child: Scaffold(
        body: SafeArea(
          child: ListenableBuilder(
            listenable: room,
            builder: (context, _) {
              final p = context.pal;
              final pilots = room.pilots.values.toList();
              return Padding(
                padding: const EdgeInsets.fromLTRB(Sp.md, Sp.sm, Sp.md, Sp.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Header(
                      room: room,
                      onLeave: () => _confirmLeave(context, room),
                    ),
                    if (room.phase == RoomPhase.reconnecting) ...[
                      const SizedBox(height: Sp.sm),
                      _Banner(
                        color: p.danger,
                        icon: Icons.wifi_off_rounded,
                        text: 'FORA DO ALCANCE · reconectando sozinho',
                      ),
                    ],
                    const SizedBox(height: _gap),
                    Expanded(
                      child: room.phase == RoomPhase.starting
                          ? Center(
                              child: CircularProgressIndicator(color: p.accent),
                            )
                          : pilots.isEmpty
                          ? _Waiting(room: room)
                          : _PilotArea(pilots: pilots),
                    ),
                    const SizedBox(height: _gap),
                    _SoundPanel(room: room),
                    const SizedBox(height: _gap),
                    _Actions(room: room),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.room, required this.onLeave});

  final RoomController room;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Row(
      children: [
        Material(
          color: p.surfaceHigh,
          borderRadius: BorderRadius.circular(Rd.sm),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onLeave,
            child: SizedBox(
              height: Touch.min,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Sp.md),
                child: Row(
                  children: [
                    Icon(Icons.logout_rounded, size: 28, color: p.danger),
                    const SizedBox(width: Sp.sm),
                    Text('SAIR', style: Ty.button.copyWith(color: p.text)),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: Sp.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                room.roomName.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Ty.title.copyWith(color: p.text),
              ),
              Text(
                room.isHost ? 'PIN ${room.pin}' : 'Conectado como convidado',
                style: Ty.label.copyWith(color: p.textDim),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Configurações',
          iconSize: 30,
          constraints: const BoxConstraints(
            minWidth: Touch.min,
            minHeight: Touch.min,
          ),
          icon: Icon(Icons.settings_rounded, color: p.text),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
          ),
        ),
      ],
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.color, required this.icon, required this.text});

  final Color color;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Sp.md,
        vertical: Sp.sm + Sp.xs,
      ),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(Rd.sm),
      ),
      child: Row(
        children: [
          Icon(icon, size: 28, color: p.onAccent),
          const SizedBox(width: Sp.sm + Sp.xs),
          Expanded(
            child: Text(
              text,
              style: Ty.button.copyWith(color: p.onAccent, fontSize: 19),
            ),
          ),
        ],
      ),
    );
  }
}

/// Sala criada, ninguém entrou ainda: mostra como o outro piloto entra.
class _Waiting extends StatelessWidget {
  const _Waiting({required this.room});

  final RoomController room;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    if (!room.isHost) {
      return Center(
        child: Text(
          'Conectando aos pilotos…',
          style: Ty.title.copyWith(color: p.textDim),
        ),
      );
    }
    final ips = room.localIps;
    return Panel(
      padding: const EdgeInsets.all(Sp.lg),
      child: SingleChildScrollView(
        child: Column(
          children: [
            Text(
              'AGUARDANDO PILOTOS',
              style: Ty.title.copyWith(color: p.textDim),
            ),
            const SizedBox(height: Sp.md),
            Text('PIN DA SALA', style: Ty.label.copyWith(color: p.textDim)),
            FittedBox(
              child: Text(
                '${room.pin.substring(0, 3)} ${room.pin.substring(3)}',
                style: Ty.display.copyWith(
                  color: p.accentText,
                  fontSize: 72,
                  letterSpacing: 4,
                ),
              ),
            ),
            const SizedBox(height: Sp.md),
            if (ips.isEmpty) ...[
              Icon(Icons.warning_rounded, size: 40, color: p.warn),
              const SizedBox(height: Sp.sm),
              Text(
                'Este celular não está em nenhuma rede local. Ligue o hotspot (roteador Wi-Fi) '
                'para o outro piloto conectar.',
                textAlign: TextAlign.center,
                style: Ty.body.copyWith(color: p.text),
              ),
              const SizedBox(height: Sp.md),
              BigButton(
                label: 'Abrir hotspot',
                kind: BigButtonKind.quiet,
                height: Touch.min,
                onPressed: () =>
                    Deps.of(context).platform.openSettings('hotspot'),
              ),
            ] else ...[
              Text(
                'O outro piloto conecta no seu Wi-Fi, abre o Comboio e toca na sala.',
                textAlign: TextAlign.center,
                style: Ty.body.copyWith(color: p.text),
              ),
              const SizedBox(height: Sp.sm),
              Text(
                'Endereço: ${ips.join('  ·  ')}',
                textAlign: TextAlign.center,
                style: Ty.label.copyWith(color: p.textDim),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Todos os pilotos cabem na tela: um só vira o destaque; em grupo, a grade
/// divide a altura que sobrou e os cartões encolhem em vez de sair da tela.
class _PilotArea extends StatelessWidget {
  const _PilotArea({required this.pilots});

  final List<PilotView> pilots;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        if (pilots.length == 1) {
          return Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _PilotHero(view: pilots.first),
            ),
          );
        }
        final cols = pilots.length <= 2 ? 1 : 2;
        final rows = (pilots.length / cols).ceil();
        final natural = (box.maxHeight - _gap * (rows - 1)) / rows;
        final h = natural.clamp(76.0, 240.0);
        final grid = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var r = 0; r < rows; r++) ...[
              if (r > 0) const SizedBox(height: _gap),
              SizedBox(
                height: h,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var c = 0; c < cols; c++)
                      if (r * cols + c < pilots.length) ...[
                        if (c > 0) const SizedBox(width: _gap),
                        Expanded(
                          child: _PilotCard(
                            view: pilots[r * cols + c],
                            tall: h >= 168,
                            roomy: h >= 200,
                            wide:
                                cols == 1 ||
                                r * cols + c == pilots.length - 1 && c == 0,
                          ),
                        ),
                      ],
                  ],
                ),
              ),
            ],
          ],
        );
        return natural < 76
            ? SingleChildScrollView(child: grid)
            : Center(child: grid);
      },
    );
  }
}

/// Onde o atraso está: ida e volta na rede e espera no buffer de áudio.
/// O que sobra para chegar ao que se ouve é do Bluetooth do capacete.
String _delayText(PilotView v) {
  if (v.state != LinkState.connected || v.rttMs < 0) return '';
  final net = 'REDE ${v.rttMs} ms';
  return v.bufferMs < 0 ? net : '$net · BUFFER ${v.bufferMs} ms';
}

({Color color, String label, double pulse}) _linkLook(Palette p, PilotView v) {
  if (v.state == LinkState.connected) {
    if (v.muted) return (color: p.textDim, label: 'MUDO', pulse: 0);
    if (v.talking) return (color: p.live, label: 'FALANDO', pulse: 0);
    return (color: p.live, label: 'CONECTADO', pulse: 0);
  }
  return switch (v.state) {
    LinkState.degraded => (color: p.warn, label: 'SINAL FRACO', pulse: 1),
    LinkState.lost => (color: p.danger, label: 'FORA DO ALCANCE', pulse: 2),
    _ => (color: p.textDim, label: 'CONECTANDO', pulse: 1),
  };
}

class _PilotHero extends StatelessWidget {
  const _PilotHero({required this.view});

  final PilotView view;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final look = _linkLook(p, view);
    final own = pilotColor(view.info.color);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SweepHalo(
          color: p.accent,
          size: 232,
          child: StatusRing(
            color: look.color,
            pulseHz: look.pulse,
            glow: view.talking,
            size: 200,
            thickness: 8,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                VoiceWave(
                  level: view.level,
                  color: own,
                  active: view.talking,
                  height: 56,
                ),
                const SizedBox(height: Sp.sm),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Sp.lg),
                  child: Text(
                    view.info.name.toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Ty.headline.copyWith(color: p.text),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: Sp.md),
        Text(look.label, style: Ty.headline.copyWith(color: look.color)),
        const SizedBox(height: Sp.sm),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            LinkBars(quality: view.quality, color: look.color),
            const SizedBox(width: Sp.sm),
            Text(
              'LINK ${view.quality}/4',
              style: Ty.label.copyWith(color: p.textDim),
            ),
          ],
        ),
        if (_delayText(view).isNotEmpty) ...[
          const SizedBox(height: Sp.xs),
          Text(_delayText(view), style: Ty.label.copyWith(color: p.textDim)),
        ],
      ],
    );
  }
}

class _PilotCard extends StatelessWidget {
  const _PilotCard({
    required this.view,
    required this.tall,
    required this.roomy,
    required this.wide,
  });

  final PilotView view;

  /// Há altura para o desenho em coluna (onda em cima, nome, estado).
  final bool tall;

  /// Sobra altura também para a linha do atraso.
  final bool roomy;

  /// O cartão ocupa a largura toda.
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final look = _linkLook(p, view);
    final own = pilotColor(view.info.color);
    final name = Text(
      view.info.name.toUpperCase(),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Ty.title.copyWith(color: p.text),
    );
    final status = Text(
      look.label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Ty.label.copyWith(
        color: look.color,
        fontSize: tall || wide ? 14 : 12,
      ),
    );
    final Widget body;
    if (tall) {
      body = Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          VoiceWave(level: view.level, color: own, active: view.talking),
          const SizedBox(height: Sp.sm),
          name,
          const SizedBox(height: Sp.xs),
          status,
          const SizedBox(height: Sp.sm),
          LinkBars(quality: view.quality, color: look.color),
          if (roomy && view.rttMs >= 0 && view.bufferMs >= 0) ...[
            const SizedBox(height: Sp.xs),
            Text(
              'ATRASO ${view.rttMs ~/ 2 + view.bufferMs} ms',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Ty.label.copyWith(color: p.textDim, fontSize: 12),
            ),
          ],
        ],
      );
    } else {
      body = wide
          ? Row(
              children: [
                SizedBox(
                  width: 56,
                  child: VoiceWave(
                    level: view.level,
                    color: own,
                    active: view.talking,
                    height: 32,
                  ),
                ),
                const SizedBox(width: _gap),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [name, status],
                  ),
                ),
                const SizedBox(width: Sp.sm),
                LinkBars(quality: view.quality, color: look.color),
              ],
            )
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: own,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: Sp.sm),
                    Expanded(child: name),
                  ],
                ),
                Row(
                  children: [
                    Expanded(child: status),
                    const SizedBox(width: Sp.sm),
                    LinkBars(quality: view.quality, color: look.color),
                  ],
                ),
              ],
            );
    }
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: _gap,
        vertical: tall ? Sp.sm : 5,
      ),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(Rd.md),
        border: Border.all(color: look.color, width: view.talking ? 4 : 2),
      ),
      child: body,
    );
  }
}

/// Som da conversa em um painel só: o quanto você ouve os outros e o quanto
/// a sua voz chega neles, cada um com o seu controle e o seu número.
class _SoundPanel extends StatelessWidget {
  const _SoundPanel({required this.room});

  final RoomController room;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final settings = Deps.of(context).settings;

    final String voice;
    final Color voiceColor;
    if (room.muted) {
      voice = 'MUDO';
      voiceColor = p.danger;
    } else if (room.transmitting) {
      voice = 'TRANSMITINDO';
      voiceColor = p.live;
    } else {
      voice = room.mode == TalkMode.ptt
          ? 'SEGURE PARA FALAR'
          : 'AGUARDANDO VOZ';
      voiceColor = p.textDim;
    }
    final hearBoost = !room.deafened && room.volume > 1.001;
    final voiceBoost = room.micGain > 1.001;

    return Panel(
      padding: const EdgeInsets.fromLTRB(_gap, Sp.sm, _gap, Sp.xs),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SoundRow(
            title: 'OUVIR OS OUTROS',
            state: room.deafened ? 'FONE MUDO' : '',
            stateColor: p.danger,
            percent: room.deafened ? 0 : (room.volume * 100).round(),
            boost: hearBoost,
            leading: Semantics(
              button: true,
              label: room.deafened
                  ? 'Fone mudo. Toque para voltar a ouvir.'
                  : 'Silenciar o fone',
              child: Material(
                color: room.deafened ? p.danger : p.surfaceHigh,
                borderRadius: BorderRadius.circular(Rd.sm),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: room.toggleDeafen,
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: Icon(
                      room.deafened
                          ? Icons.headset_off_rounded
                          : Icons.headset_rounded,
                      size: 26,
                      color: room.deafened ? p.onAccent : p.text,
                    ),
                  ),
                ),
              ),
            ),
            slider: Slider(
              value: room.deafened ? 0 : room.volume,
              min: 0,
              max: 3,
              divisions: 30,
              activeColor: hearBoost ? p.warn : null,
              semanticFormatterCallback: (v) =>
                  'Volume dos outros ${(v * 100).round()} por cento',
              onChanged: room.setVolume,
            ),
          ),
          Divider(height: Sp.sm, thickness: 1, color: p.border),
          _SoundRow(
            title: 'MINHA VOZ',
            state: voice,
            stateColor: voiceColor,
            percent: (room.micGain * 100).round(),
            boost: voiceBoost,
            // O medidor mostra a sua voz já com o reforço: é o que chega
            // nos outros.
            leading: _MicMeter(
              level: room.sentLevel,
              color: room.muted ? p.danger : pilotColor(settings.colorIndex),
              muted: room.muted,
            ),
            slider: Slider(
              value: room.micGain,
              min: 1,
              max: 3,
              divisions: 20,
              activeColor: voiceBoost ? p.warn : null,
              semanticFormatterCallback: (v) =>
                  'Reforço da minha voz ${(v * 100).round()} por cento',
              onChanged: room.setMicGain,
            ),
          ),
        ],
      ),
    );
  }
}

class _SoundRow extends StatelessWidget {
  const _SoundRow({
    required this.title,
    required this.state,
    required this.stateColor,
    required this.percent,
    required this.boost,
    required this.leading,
    required this.slider,
  });

  final String title;
  final String state;
  final Color stateColor;
  final int percent;
  final bool boost;
  final Widget leading;
  final Widget slider;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Ty.label.copyWith(color: p.textDim, fontSize: 13),
                    ),
                  ),
                  if (state.isNotEmpty) ...[
                    const SizedBox(width: Sp.sm),
                    Text(
                      state,
                      maxLines: 1,
                      style: Ty.label.copyWith(color: stateColor, fontSize: 13),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: Sp.sm),
            Text(
              boost ? 'REFORÇO $percent%' : '$percent%',
              style: Ty.label.copyWith(
                color: boost ? p.warn : p.text,
                fontSize: 13,
              ),
            ),
          ],
        ),
        SizedBox(
          height: 48,
          child: Row(
            children: [
              leading,
              Expanded(child: slider),
            ],
          ),
        ),
      ],
    );
  }
}

/// Microfone com medidor: a barra sobe com a voz que está saindo.
class _MicMeter extends StatelessWidget {
  const _MicMeter({
    required this.level,
    required this.color,
    required this.muted,
  });

  final double level;
  final Color color;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return SizedBox(
      width: 48,
      height: 48,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            muted ? Icons.mic_off_rounded : Icons.mic_rounded,
            size: 26,
            color: muted ? p.danger : p.text,
          ),
          const SizedBox(width: Sp.xs),
          Container(
            width: 8,
            height: 40,
            alignment: Alignment.bottomCenter,
            decoration: BoxDecoration(
              color: p.surfaceHigh,
              borderRadius: BorderRadius.circular(4),
            ),
            child: AnimatedContainer(
              duration: Dur.fast,
              width: 8,
              height: 40 * level.clamp(0.0, 1.0),
              decoration: BoxDecoration(
                color: level > 0.92 ? p.warn : color,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Atalhos (modo, mensagens, música, viva-voz) e o botão de silenciar.
class _Actions extends StatelessWidget {
  const _Actions({required this.room});

  final RoomController room;

  void _nextMode() {
    const order = TalkMode.values;
    room.setMode(order[(room.mode.index + 1) % order.length]);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final short = MediaQuery.sizeOf(context).height < 760;
    final music = room.music;

    void open(Widget page) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => page));

    Widget tile({
      required IconData icon,
      required String label,
      required String semantics,
      required VoidCallback onTap,
      bool lit = false,
      int badge = 0,
      Color? labelColor,
    }) {
      return Expanded(
        child: Semantics(
          button: true,
          label: semantics,
          child: Material(
            color: lit ? p.accent : p.surfaceHigh,
            borderRadius: BorderRadius.circular(Rd.sm),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                height: Touch.min,
                child: ExcludeSemantics(
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            icon,
                            size: 26,
                            color: lit ? p.onAccent : p.text,
                          ),
                          const SizedBox(height: 2),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Ty.label.copyWith(
                                fontSize: 12,
                                color: lit
                                    ? p.onAccent
                                    : (labelColor ?? p.textDim),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (badge > 0)
                        Positioned(
                          top: 6,
                          right: 8,
                          child: Container(
                            constraints: const BoxConstraints(minWidth: 22),
                            height: 22,
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            decoration: BoxDecoration(
                              color: lit ? p.onAccent : p.accent,
                              borderRadius: BorderRadius.circular(11),
                            ),
                            child: Text(
                              badge > 99 ? '99+' : '$badge',
                              style: Ty.label.copyWith(
                                fontSize: 12,
                                color: lit ? p.accent : p.onAccent,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            tile(
              icon: Icons.record_voice_over_rounded,
              label: room.mode.label,
              labelColor: p.accentText,
              semantics:
                  'Modo de fala: ${room.mode.spoken}. Toque para trocar.',
              onTap: _nextMode,
            ),
            const SizedBox(width: Sp.sm),
            tile(
              icon: Icons.chat_bubble_rounded,
              label: 'CHAT',
              semantics: room.unread > 0
                  ? 'Mensagens, ${room.unread} não lidas'
                  : 'Mensagens',
              onTap: () => open(const ChatScreen()),
              lit: room.unread > 0,
              badge: room.unread,
            ),
            const SizedBox(width: Sp.sm),
            tile(
              icon: music.active && music.playing
                  ? Icons.graphic_eq_rounded
                  : Icons.music_note_rounded,
              label: music.active ? 'TOCANDO' : 'MÚSICA',
              labelColor: music.active ? p.accentText : null,
              semantics: music.active
                  ? 'Música da sala: ${music.current?.name ?? ''}'
                  : 'Música da sala',
              onTap: () => open(const MusicScreen()),
            ),
            const SizedBox(width: Sp.sm),
            tile(
              icon: Icons.volume_up_rounded,
              label: 'VIVA-VOZ',
              semantics: room.speaker
                  ? 'Alto-falante ligado. Toque para voltar ao capacete.'
                  : 'Ouvir pelo alto-falante do celular',
              onTap: room.toggleSpeaker,
              lit: room.speaker,
            ),
          ],
        ),
        const SizedBox(height: _gap),
        if (room.mode == TalkMode.ptt && !room.muted)
          _PttButton(room: room, height: short ? 120 : Touch.ptt),
        if (room.mode != TalkMode.ptt || room.muted)
          BigButton(
            label: room.muted
                ? 'Mudo · toque para falar'
                : 'Silenciar microfone',
            icon: room.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
            kind: room.muted ? BigButtonKind.danger : BigButtonKind.filled,
            height: short ? Touch.min : Touch.primary,
            onPressed: room.toggleMute,
          ),
      ],
    );
  }
}

/// Segurar para falar. Usa Listener para não soltar com a trepidação do dedo.
class _PttButton extends StatelessWidget {
  const _PttButton({required this.room, required this.height});

  final RoomController room;
  final double height;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final down = room.pttDown;
    return Semantics(
      button: true,
      label: 'Segure para falar',
      child: Listener(
        onPointerDown: (_) => room.setPtt(true),
        onPointerUp: (_) => room.setPtt(false),
        onPointerCancel: (_) => room.setPtt(false),
        child: AnimatedContainer(
          duration: Dur.fast,
          height: height,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: down ? p.live : p.surface,
            borderRadius: BorderRadius.circular(Rd.lg),
            border: Border.all(color: down ? p.live : p.accent, width: 4),
          ),
          child: ExcludeSemantics(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.mic_rounded,
                  size: height < 140 ? 32 : 48,
                  color: down ? p.onAccent : p.accentText,
                ),
                SizedBox(height: height < 140 ? Sp.xs : Sp.sm),
                Text(
                  down ? 'FALANDO' : 'SEGURE PARA FALAR',
                  style: (height < 140 ? Ty.title : Ty.headline).copyWith(
                    color: down ? p.onAccent : p.text,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

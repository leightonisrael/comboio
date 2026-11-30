import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../core/room_controller.dart';
import '../design/tokens.dart';

/// Mensagens de texto da sala. Vão direto de celular para celular e somem
/// quando a sala termina.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  RoomController? _room;
  int _seen = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_room == null) {
      _room = Deps.of(context).room..addListener(_onRoom);
      _seen = _room!.chat.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _room?.setChatOpen(true);
        _toEnd(jump: true);
      });
    }
  }

  @override
  void dispose() {
    _room?.removeListener(_onRoom);
    _room?.setChatOpen(false);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onRoom() {
    final room = _room!;
    if (!room.inRoom) {
      if (mounted) Navigator.of(context).maybePop();
      return;
    }
    if (room.chat.length != _seen) {
      _seen = room.chat.length;
      WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd());
    }
  }

  void _toEnd({bool jump = false}) {
    if (!_scroll.hasClients) return;
    final end = _scroll.position.maxScrollExtent;
    if (jump) {
      _scroll.jumpTo(end);
    } else {
      _scroll.animateTo(end, duration: Dur.base, curve: Curves.easeOut);
    }
  }

  void _send(String text) {
    final room = _room!;
    if (text.trim().isEmpty) return;
    if (room.sendChat(text)) {
      _input.clear();
    } else {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('Ninguém conectado para receber a mensagem.'),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = Deps.of(context).room;
    final p = context.pal;
    return Scaffold(
      appBar: AppBar(title: const Text('MENSAGENS')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: room,
          builder: (context, _) {
            final old = room.voiceOnlyPilots;
            return Column(
              children: [
                if (old.isNotEmpty)
                  Container(
                    width: double.infinity,
                    color: p.surfaceHigh,
                    padding: const EdgeInsets.symmetric(
                      horizontal: Sp.md,
                      vertical: Sp.sm,
                    ),
                    child: Text(
                      old.length == 1
                          ? '${old.first} usa uma versão antiga do app e não '
                                'recebe mensagens.'
                          : '${old.join(', ')} usam uma versão antiga do app e '
                                'não recebem mensagens.',
                      style: Ty.label.copyWith(color: p.warn),
                    ),
                  ),
                Expanded(
                  child: room.chat.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(Sp.lg),
                            child: Text(
                              'Nenhuma mensagem ainda.\nUse uma resposta pronta '
                              'ou escreva abaixo.',
                              textAlign: TextAlign.center,
                              style: Ty.body.copyWith(color: p.textDim),
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: _scroll,
                          padding: const EdgeInsets.all(Sp.md),
                          itemCount: room.chat.length,
                          itemBuilder: (_, i) => _Bubble(msg: room.chat[i]),
                        ),
                ),
                SizedBox(
                  height: Touch.min,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: Sp.md),
                    itemCount: kQuickReplies.length,
                    separatorBuilder: (_, _) => const SizedBox(width: Sp.sm),
                    itemBuilder: (_, i) => Center(
                      child: Material(
                        color: p.surfaceHigh,
                        borderRadius: BorderRadius.circular(Rd.sm),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: () => _send(kQuickReplies[i]),
                          child: Container(
                            height: 52,
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(
                              horizontal: Sp.md,
                            ),
                            child: Text(
                              kQuickReplies[i].toUpperCase(),
                              style: Ty.button.copyWith(
                                color: p.text,
                                fontSize: 18,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Sp.md,
                    Sp.sm,
                    Sp.md,
                    Sp.md,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _input,
                          maxLength: kMaxChatChars,
                          minLines: 1,
                          maxLines: 3,
                          textCapitalization: TextCapitalization.sentences,
                          textInputAction: TextInputAction.send,
                          onSubmitted: _send,
                          style: Ty.body.copyWith(color: p.text),
                          decoration: InputDecoration(
                            hintText: 'Escreva uma mensagem',
                            counterText: '',
                            filled: true,
                            fillColor: p.surface,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(Rd.sm),
                              borderSide: BorderSide(color: p.border),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: Sp.sm),
                      Semantics(
                        button: true,
                        label: 'Enviar mensagem',
                        child: Material(
                          color: p.accent,
                          borderRadius: BorderRadius.circular(Rd.sm),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => _send(_input.text),
                            child: SizedBox(
                              width: Touch.min,
                              height: Touch.min,
                              child: Icon(
                                Icons.send_rounded,
                                size: 30,
                                color: p.onAccent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.msg});

  final ChatMessage msg;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final hh = msg.at.hour.toString().padLeft(2, '0');
    final mm = msg.at.minute.toString().padLeft(2, '0');
    return Align(
      alignment: msg.mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: Sp.sm),
        padding: const EdgeInsets.symmetric(
          horizontal: Sp.md,
          vertical: Sp.sm + Sp.xs,
        ),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.8,
        ),
        decoration: BoxDecoration(
          color: msg.mine ? p.surfaceHigh : p.surface,
          borderRadius: BorderRadius.circular(Rd.sm),
          border: Border.all(
            color: msg.mine ? p.border : pilotColor(msg.color),
            width: msg.mine ? 1 : 2,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${msg.mine ? 'VOCÊ' : msg.name.toUpperCase()} · $hh:$mm',
              style: Ty.label.copyWith(color: p.textDim),
            ),
            const SizedBox(height: Sp.xs),
            Text(msg.text, style: Ty.body.copyWith(color: p.text)),
          ],
        ),
      ),
    );
  }
}

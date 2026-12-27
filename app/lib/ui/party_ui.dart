import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaDeviceInfo;
import 'package:share_plus/share_plus.dart';

import '../core/diag.dart';
import '../core/links.dart';
import '../core/models.dart';
import '../core/party.dart';
import '../core/settings.dart';
import '../core/site.dart';
import '../core/streams.dart';
import '../core/voice.dart';
import 'player.dart';
import 'player_host.dart';
import 'widgets.dart';

/// Asks for a room code, joins, and opens the film the room is watching.
Future<void> joinPartyDialog(BuildContext context) async {
  final c = TextEditingController();
  final code = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('Смотреть вместе'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Введи код комнаты, который прислал друг.', style: TextStyle(color: AppColors.secondary, fontSize: 13)),
        const SizedBox(height: 12),
        TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          maxLength: 7,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 26, letterSpacing: 6, fontWeight: FontWeight.w700),
          decoration: const InputDecoration(counterText: '', hintText: 'ABC234'),
          onSubmitted: (v) => Navigator.pop(d, v),
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Отмена')),
        TextButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Войти')),
      ],
    ),
  );
  if (code == null || !context.mounted) return;
  // A pasted invite link works as well as the code itself.
  final norm = Links.codeOf(code) ?? WatchParty.normalize(code);
  if (norm == null) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Код из 6 букв и цифр')));
    return;
  }
  PlayerHost.open(PartyLoader(code: norm));
}

/// Joins a room (or takes the state already known) and loads the film, then hands over to the player.
class PartyLoader extends StatefulWidget {
  const PartyLoader({super.key, this.code, this.state});
  final String? code;
  final PartyState? state;

  @override
  State<PartyLoader> createState() => _PartyLoaderState();
}

class _PartyLoaderState extends State<PartyLoader> {
  String status = 'Подключаюсь к комнате…';
  String? error;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() => error = null);
    try {
      var s = widget.state;
      if (s == null) {
        s = await WatchParty.shared.join(widget.code!);
        if (s == null) throw Exception('Комната не найдена: проверь код. Тот, кто её создал, должен быть в плеере.');
      }
      if (!mounted) return;
      setState(() => status = 'Открываю «${s!.title}»…');
      final d = await SiteClient.shared.detail(s.url, urgent: true);
      final content = await StreamResolver.load(d);
      final eps = content.episodes;
      final i = eps.indexWhere((e) => e.id == s!.episode);
      if (eps.isEmpty) throw Exception('Не удалось найти видео для «${s.title}»');
      final media = MediaItem(
        url: s.url,
        title: d.title.isNotEmpty ? d.title : s.title,
        year: d.year,
        poster: d.poster.isNotEmpty ? d.poster : s.poster,
        genre: d.genre,
        kp: d.kp,
      );
      Diag.log('party', 'loaded', {'episodes': eps.length, 'mounted': mounted});
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PlayerScreen(media: media, episodes: eps, start: i < 0 ? 0 : i, party: s),
      ));
    } on PartySuperseded {
      Diag.log('party', 'join-superseded');
    } catch (e) {
      Diag.log('party', 'load-failed', {'error': '$e'});
      if (mounted) setState(() => error = '$e'.replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          automaticallyImplyLeading: false,
          leading: IconButton(icon: const Icon(CupertinoIcons.xmark), onPressed: PlayerHost.closeAndLeave),
          title: const Text('Смотреть вместе'),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: error == null
                ? Column(mainAxisSize: MainAxisSize.min, children: [
                    const CircularProgressIndicator(color: AppColors.accent),
                    const SizedBox(height: 16),
                    Text(status, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                  ])
                : Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(CupertinoIcons.person_2, size: 48, color: AppColors.secondary),
                    const SizedBox(height: 12),
                    Text(error!, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    if (widget.state != null || widget.code != null)
                      FilledButton(onPressed: _run, child: const Text('Повторить')),
                  ]),
          ),
        ),
      );
}

String partyInvite(String code, String title) =>
    'Смотрим вместе «$title» в Vzor: ${Links.invite(code)}\nИли открой Vzor → Профиль → Смотреть вместе и введи код $code';

/// Room info over the player: the code to share, who is here, leave.
void showPartySheet(BuildContext context, {required PartyState Function() snapshot}) {
  showModalBottomSheet(
    context: context,
    backgroundColor: AppColors.card,
    constraints: const BoxConstraints(maxWidth: 520),
    isScrollControlled: true,
    useSafeArea: true,
    builder: (c) => ListenableBuilder(
      listenable: Listenable.merge([WatchParty.shared, Voice.shared]),
      builder: (c, _) {
        final p = WatchParty.shared;
        if (!p.active) {
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(CupertinoIcons.person_2_fill, size: 40, color: AppColors.accent),
                const SizedBox(height: 12),
                const Text('Смотреть вместе', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                const Text(
                  'Пауза, перемотка и серии будут общими, а в комнате есть чат. Видео каждый смотрит со своего интернета.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppColors.secondary, fontSize: 13),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: AppColors.accent, minimumSize: const Size.fromHeight(46)),
                  onPressed: () => p.create(snapshot()),
                  icon: const Icon(CupertinoIcons.add),
                  label: const Text('Создать комнату'),
                ),
              ]),
            ),
          );
        }
        final others = p.members.values.toList();
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('КОД КОМНАТЫ', textAlign: TextAlign.center, style: TextStyle(color: AppColors.secondary, fontSize: 12)),
              const SizedBox(height: 4),
              SelectableText(p.code!,
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 34, letterSpacing: 8, fontWeight: FontWeight.w800)),
              if (!p.connected)
                const Text('Нет связи с комнатой, переподключаюсь…',
                    textAlign: TextAlign.center, style: TextStyle(color: Colors.orangeAccent, fontSize: 12)),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: p.code!));
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Код скопирован')));
                    },
                    icon: const Icon(CupertinoIcons.doc_on_doc, size: 18),
                    label: const Text('Копировать'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: AppColors.accent),
                    onPressed: () => SharePlus.instance.share(ShareParams(text: partyInvite(p.code!, snapshot().title))),
                    icon: const Icon(CupertinoIcons.share, size: 18),
                    label: const Text('Пригласить'),
                  ),
                ),
              ]),
              const SizedBox(height: 16),
              const _VoiceControls(),
              const SizedBox(height: 12),
              Text('В КОМНАТЕ: ${others.length + 1}', style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(CupertinoIcons.person_crop_circle_fill, color: AppColors.accent),
                title: Text('${p.myName} (ты)'),
                subtitle: p.leader ? const Text('ведущий', style: TextStyle(color: AppColors.secondary, fontSize: 12)) : null,
                trailing: _micIcon(Voice.shared.on, Voice.shared.muted),
              ),
              for (final m in others)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(CupertinoIcons.person_crop_circle, color: AppColors.secondary),
                  title: Text(m.name),
                  subtitle: m.loading
                      ? const Text('загружает видео…', style: TextStyle(color: Colors.orangeAccent, fontSize: 12))
                      : null,
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    PingBars(m),
                    const SizedBox(width: 8),
                    _micIcon(m.voice, m.muted, linked: Voice.shared.connected.contains(m.id)),
                  ]),
                ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () {
                  p.leave();
                  Navigator.pop(c);
                },
                icon: const Icon(CupertinoIcons.square_arrow_left, color: Colors.redAccent),
                label: const Text('Выйти из комнаты', style: TextStyle(color: Colors.redAccent)),
              ),
            ]),
          ),
        );
      },
    ),
  );
}

/// Chat over the right side of the video.
class PartyChat extends StatefulWidget {
  const PartyChat({super.key, required this.onClose});
  final VoidCallback onClose;

  @override
  State<PartyChat> createState() => _PartyChatState();
}

class _PartyChatState extends State<PartyChat> {
  final input = TextEditingController();
  final scroll = ScrollController();

  void _send() {
    WatchParty.shared.say(input.text);
    input.clear();
  }

  @override
  void dispose() {
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.82),
      child: SafeArea(
        left: false,
        child: Column(children: [
          Row(children: [
            const SizedBox(width: 14),
            const Expanded(child: Text('Чат комнаты', style: TextStyle(fontWeight: FontWeight.w700))),
            IconButton(icon: const Icon(CupertinoIcons.xmark, size: 18), onPressed: widget.onClose),
          ]),
          Expanded(
            child: ListenableBuilder(
              listenable: WatchParty.shared,
              builder: (context, _) {
                final msgs = WatchParty.shared.messages;
                return ListView.builder(
                  controller: scroll,
                  reverse: true,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  itemCount: msgs.length,
                  itemBuilder: (_, i) {
                    final m = msgs[msgs.length - 1 - i];
                    if (m.system) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(m.text, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white54, fontSize: 12)),
                      );
                    }
                    return Align(
                      alignment: m.mine ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 3),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        constraints: const BoxConstraints(maxWidth: 240),
                        decoration: BoxDecoration(
                          color: m.mine ? AppColors.accent.withValues(alpha: 0.85) : const Color(0xFF2C2C30),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          if (!m.mine)
                            Text(m.name, style: const TextStyle(color: AppColors.accent, fontSize: 11, fontWeight: FontWeight.w600)),
                          Text(m.text, style: const TextStyle(fontSize: 14)),
                        ]),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 6, 10),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: input,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  maxLength: 500,
                  decoration: InputDecoration(
                    counterText: '',
                    isDense: true,
                    hintText: 'Сообщение',
                    filled: true,
                    fillColor: const Color(0xFF2C2C30),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                  ),
                ),
              ),
              IconButton(icon: const Icon(CupertinoIcons.arrow_up_circle_fill, color: AppColors.accent, size: 30), onPressed: _send),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// The connection to a friend as signal bars: green, yellow or red by the round trip through the
/// room. A tap shows the ping in ms under them.
class PingBars extends StatefulWidget {
  const PingBars(PartyMember this.member, {super.key});

  /// The worst connection in the room (over the player, by the room button).
  const PingBars.room({super.key}) : member = null;
  final PartyMember? member;

  @override
  State<PingBars> createState() => _PingBarsState();
}

class _PingBarsState extends State<PingBars> {
  bool _shown = false;

  PartyMember? _worst() {
    final all = WatchParty.shared.active ? WatchParty.shared.members.values.toList() : <PartyMember>[];
    if (all.isEmpty) return null;
    int rank(PartyMember m) => m.pingAt == null ? -1 : DateTime.now().difference(m.pingAt!).inSeconds >= 35 ? 1 << 30 : m.ping ?? 0;
    return all.reduce((a, b) => rank(b) > rank(a) ? b : a);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: WatchParty.shared,
    builder: (context, _) {
      final m = widget.member ?? _worst();
      if (m == null) return const SizedBox.shrink();
      final fresh = m.pingAt != null && DateTime.now().difference(m.pingAt!) < const Duration(seconds: 35);
      final ms = fresh ? m.ping : null;
      // No answer for half a minute after one came: the worst.
      final (int bars, Color color, String text) = switch (ms) {
        null when m.pingAt == null => (0, AppColors.secondary, 'меряю…'),
        null => (1, Colors.redAccent, 'нет ответа'),
        final v when v <= 200 => (3, Colors.greenAccent, '$v мс'),
        final v when v <= 500 => (2, Colors.amber, '$v мс'),
        final v => (1, Colors.redAccent, '$v мс'),
      };
      return Semantics(
        button: true,
        label: 'Пинг: $text',
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _shown = !_shown),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < 3; i++)
                      Container(
                        width: 4,
                        height: 6.0 + i * 4,
                        margin: const EdgeInsets.symmetric(horizontal: 1),
                        decoration: BoxDecoration(color: i < bars ? color : Colors.white24, borderRadius: BorderRadius.circular(1)),
                      ),
                  ],
                ),
                if (_shown)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(text, style: TextStyle(color: bars == 0 ? AppColors.secondary : color, fontSize: 10)),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

Widget _micIcon(bool on, bool muted, {bool linked = true}) => Icon(
      !on ? CupertinoIcons.mic_slash : (muted ? CupertinoIcons.mic_slash_fill : CupertinoIcons.mic_fill),
      size: 18,
      color: !on ? AppColors.secondary : (muted ? Colors.redAccent : (linked ? Colors.greenAccent : Colors.orangeAccent)),
    );

/// Voice on or off, microphone on or off.
class _VoiceControls extends StatelessWidget {
  const _VoiceControls();

  @override
  Widget build(BuildContext context) {
    final v = Voice.shared;
    if (!Voice.available) {
      return const Text('В сборке для телевизора нет голоса: говорить можно с телефона, войдя в эту же комнату.',
          style: TextStyle(color: AppColors.secondary, fontSize: 13));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: v.on
              ? OutlinedButton.icon(
                  onPressed: v.stop,
                  icon: const Icon(CupertinoIcons.phone_down_fill, color: Colors.redAccent, size: 18),
                  label: const Text('Выйти из голоса'),
                )
              : FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: Colors.green),
                  onPressed: v.starting ? null : v.start,
                  icon: const Icon(CupertinoIcons.mic_fill, size: 18),
                  label: Text(v.starting ? 'Подключаю…' : 'Включить голос'),
                ),
        ),
        if (v.on) ...[
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: v.muted ? Colors.redAccent : const Color(0xFF3A3A3E)),
              onPressed: v.toggleMute,
              icon: Icon(v.muted ? CupertinoIcons.mic_slash_fill : CupertinoIcons.mic_fill, size: 18),
              label: Text(v.muted ? 'Микрофон выкл.' : 'Микрофон вкл.'),
            ),
          ),
        ],
      ]),
      if (v.error != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(v.error!, style: const TextStyle(color: Colors.orangeAccent, fontSize: 12)),
        )
      else if (v.on)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('С наушниками звук фильма не попадёт в микрофон.',
              style: TextStyle(color: AppColors.secondary, fontSize: 12)),
        ),
      Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: const ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: EdgeInsets.zero,
          title: Text('Настройки голоса', style: TextStyle(fontSize: 14)),
          children: [VoiceSettings()],
        ),
      ),
    ]);
  }
}

/// Microphone, noise suppression, film ducking and pause-on-talk. In the room sheet and in Профиль.
class VoiceSettings extends StatefulWidget {
  const VoiceSettings({super.key});

  @override
  State<VoiceSettings> createState() => _VoiceSettingsState();
}

class _VoiceSettingsState extends State<VoiceSettings> {
  List<MediaDeviceInfo> mics = const [];

  @override
  void initState() {
    super.initState();
    Voice.shared.inputs().then((m) {
      if (mounted) setState(() => mics = m);
    });
  }

  @override
  Widget build(BuildContext context) {
    final st = Settings.shared;
    const sub = TextStyle(color: AppColors.secondary, fontSize: 12);
    final known = mics.any((m) => m.deviceId == st.mic);
    return ListenableBuilder(
      listenable: st,
      builder: (context, _) => Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(CupertinoIcons.mic, color: AppColors.secondary),
          title: const Text('Микрофон'),
          trailing: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 190),
            child: DropdownButton<String>(
              isExpanded: true,
              value: known ? st.mic : '',
              underline: const SizedBox.shrink(),
              items: [
                const DropdownMenuItem(value: '', child: Text('Как в системе')),
                for (final (i, m) in mics.indexed)
                  if (m.deviceId.isNotEmpty && m.deviceId != 'default')
                    DropdownMenuItem(
                      value: m.deviceId,
                      child: Text(m.label.isEmpty ? 'Микрофон ${i + 1}' : m.label, overflow: TextOverflow.ellipsis),
                    ),
              ],
              onChanged: (v) {
                if ((v ?? '') == st.mic) return;
                st.setMic(v ?? '');
                Voice.shared.reopenMic();
              },
            ),
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(CupertinoIcons.waveform, color: AppColors.secondary),
          title: const Text('Шумоподавление'),
          subtitle: Text(st.noise.hint, style: sub),
          trailing: DropdownButton<NoiseMode>(
            value: st.noise,
            underline: const SizedBox.shrink(),
            items: [for (final m in NoiseMode.values) DropdownMenuItem(value: m, child: Text(m.title))],
            onChanged: (v) {
              final before = st.noise;
              if (v == null || v == before) return;
              st.setNoise(v);
              Voice.shared.noiseChanged(before);
            },
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(CupertinoIcons.phone_fill, color: AppColors.secondary),
          title: const Text('Голос сразу при входе в комнату'),
          subtitle: const Text('Можно говорить, пока грузится видео', style: sub),
          value: st.voiceOnJoin,
          onChanged: st.setVoiceOnJoin,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(CupertinoIcons.speaker_1, color: AppColors.secondary),
          title: const Text('Тише фильм, когда говорят'),
          value: st.duck,
          onChanged: st.setDuck,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(CupertinoIcons.pause_circle, color: AppColors.secondary),
          title: const Text('Пауза, когда долго говорят'),
          subtitle: Text(
              'Кто-то говорит дольше ${Settings.talkPauseSecs} с: пауза у всех. '
              'Все молчат ${Settings.quietResumeSecs} с: фильм продолжается',
              style: sub),
          value: st.talkPause,
          onChanged: st.setTalkPause,
        ),
      ]),
    );
  }
}

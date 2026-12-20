import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'account.dart';
import 'chime.dart';
import 'diag.dart';
import 'site_relay.dart';
import 'models.dart';
import 'profile.dart';
import 'settings.dart';
import 'transfer.dart';
import 'build_info.dart';

/// What everyone in the room should be watching right now.
class PartyState {
  PartyState({
    required this.url,
    required this.title,
    required this.poster,
    required this.episode,
    required this.pos,
    required this.playing,
    this.at,
    this.from,
    this.received,
    this.prov,
    this.held = false,
  });

  /// Playing, but standing still now: the room waits for someone loading. [pos] does not move on
  /// with time then (a state from the wait, taken as going on, put one 1.6 s ahead, 9.12).
  final bool held;

  /// Seconds the position went on since it was read ([age] by [Party.ageOf]).
  double ran(double age) => playing && !held ? age : 0;

  /// The player whose timeline [pos] is in (versions differ by sewn-in ads or intros; receivers on
  /// another player convert it, see Aligner). Null from older versions.
  final String? prov;

  final String url, title, poster;
  final String episode;
  final double pos;
  final bool playing;

  /// Sender's clock (ms) when [pos] was read, and who sent it: to know how old the position is.
  final int? at;
  final String? from;

  /// Our clock (ms) when it arrived; null for states made here.
  final int? received;

  MediaItem get media => MediaItem(url: url, title: title, poster: poster);

  Map<String, dynamic> toJson() => {
        'url': url,
        'title': title,
        'poster': poster,
        'episode': episode,
        'pos': pos,
        'playing': playing,
        'at': at ?? DateTime.now().millisecondsSinceEpoch,
        if (prov != null) 'prov': prov,
        if (held) 'held': true,
      };

  static PartyState? fromJson(Object? j) {
    if (j is! Map || j['url'] is! String || j['episode'] is! String) return null;
    return PartyState(
      url: j['url'],
      title: '${j['title'] ?? ''}',
      poster: '${j['poster'] ?? ''}',
      episode: j['episode'],
      pos: (j['pos'] as num?)?.toDouble() ?? 0,
      playing: j['playing'] == true,
      at: (j['at'] as num?)?.toInt(),
      from: j['from'] as String?,
      received: DateTime.now().millisecondsSinceEpoch,
      prov: j['prov'] as String?,
      held: j['held'] == true,
    );
  }
}

class PartyMember {
  PartyMember(this.id, this.name, this.joined);

  /// Their app version ('' from versions before 2.9.7, which don't say).
  String version = '';
  final String id;
  String name;
  /// When they came into the room, by their clock (from "here"); the earliest leads.
  int joined;
  DateTime seen = DateTime.now();

  /// Opening the video or buffering: the room waits for them.
  bool loading = false;
  DateTime? loadingSince;

  bool voice = false;
  bool muted = false;

  /// Their profile picture and account (for a photo), as in comments.
  String avatar = '', uid = '';

  /// What they watch with: player, voice, quality ('' when not told).
  String player = '', dub = '', quality = '';

  /// The last round trip to them through the room, ms (null until the first answer).
  int? ping;
  DateTime? pingAt;
}

class PartyMessage {
  PartyMessage(this.name, this.text, {this.mine = false, this.system = false});
  final String name, text;
  final bool mine, system;
  final DateTime at = DateTime.now();
}

/// Watching together: a room is a public Realtime channel on the shared Vzor server, joined by a
/// 6-character code. Only commands travel (play, pause, seek, episode, chat); everyone streams the
/// video from their own source. The longest-present member is the leader and sends the clock.
/// A join that another join (or leaving) replaced: it ends quietly, without leaving the room.
class PartySuperseded implements Exception {
  const PartySuperseded();
}

class WatchParty extends ChangeNotifier {
  WatchParty._();
  static final shared = WatchParty._();

  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  String? code;
  PartyState? state;
  final members = <String, PartyMember>{};
  final messages = <PartyMessage>[];
  int unread = 0;
  bool chatOpen = false;
  bool connected = false;

  /// The player hooks in here: a remote command to apply, and a short line to show over the video.
  void Function(PartyState s, String who)? onRemote;

  /// Same, when no player is open (it then opens one to follow the room).
  void Function(PartyState s, String who)? onIdleRemote;
  void Function(String text)? onNotice;

  /// Voice chat rides on the room: its own events, and to know who came and went.
  void Function(String event, String from, Map payload)? onSignal;
  void Function(String id)? onJoined, onLeft;

  /// "fp-ask" and "fp": friends on different players exchange the loudness line of their video to
  /// find how far apart the versions are (see Aligner).
  void Function(String event, String from, Map payload)? onAlign;

  bool _loading = false;

  /// Clock difference to each member (their clock minus ours, ms), from ping round trips; the
  /// sample with the shortest round trip wins, it is the most precise.
  final _clock = <String, ({int offset, int rtt})>{};
  Timer? _ping;

  /// How many seconds ago [s] was true on the sender's side: time since it arrived plus how long it
  /// travelled (from the clock difference measured by pings; half a round trip until there is one).
  double ageOf(PartyState s) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rec = s.received;
    if (rec == null || s.from == null || s.from == me) return s.at == null ? 0 : (now - s.at!) / 1000;
    final c = _clock[s.from];
    final double transit;
    if (c != null && s.at != null) {
      transit = ((rec - (s.at! - c.offset)) / 1000).clamp(0.0, 2.0);
    } else {
      transit = c != null ? c.rtt / 2000 : 0.15;
    }
    return (now - rec) / 1000 + transit;
  }

  void _sendPing() => _broadcast('ping', {'t0': DateTime.now().millisecondsSinceEpoch});

  /// Members the room is waiting for (opening the video or buffering), at most a minute each.
  List<PartyMember> get waitingFor {
    final limit = DateTime.now().subtract(const Duration(seconds: 60));
    return members.values.where((m) => m.loading && (m.loadingSince?.isAfter(limit) ?? false)).toList();
  }

  void setLoading(bool v) {
    if (v == _loading || !active) return;
    _loading = v;
    Diag.log('party', 'loading', {'v': v});
    _broadcast('load', {'loading': v});
  }

  void send(String event, Map<String, dynamic> payload) => _broadcast(event, payload);

  late final String me = _randomId();
  int _joinedAt = 0;
  _Socket? _socket;
  Timer? _here;
  Completer<PartyState?>? _waiting;

  bool get active => code != null;
  /// The nickname from Profile, else the part of the account email before @, else the device name.
  String get myName {
    final n = Settings.shared.nick;
    if (n.isNotEmpty) return n;
    final email = Account.shared.session?.email ?? '';
    if (email.contains('@')) return email.split('@').first;
    return TransferServer.shared.name;
  }

  /// The member who keeps the clock: the one who has been in the room the longest.
  bool get leader {
    _prune();
    return !members.values.any((m) => m.joined < _joinedAt || (m.joined == _joinedAt && m.id.compareTo(me) < 0));
  }

  static String _randomId() {
    final r = Random.secure();
    return List.generate(12, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  static String? normalize(String input) {
    final c = input.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    return c.length == 6 ? c : null;
  }

  Future<String> create(PartyState s) async {
    final r = Random.secure();
    final c = List.generate(6, (_) => _alphabet[r.nextInt(_alphabet.length)]).join();
    state = s;
    await _open(c);
    _system('Комната $c создана. Отправь код друзьям.');
    return c;
  }

  /// Joins and waits for the current film from someone already there; null if the room is empty.
  Future<PartyState?> join(String c) async {
    // A try still waiting (left, or tried again) ends now: its timeout used to leave the room the
    // next try had just joined, so joining took 3 to 5 tries (log 19.12 13:21).
    final before = _waiting;
    if (before != null && !before.isCompleted) before.complete(null);
    state = null;
    // [_open] leaves first (that ends any other join), up to its first wait; this join's turn is
    // taken right after, so only a later join or leaving can end it.
    final opening = _open(c);
    final gen = ++_joinGen;
    await opening;
    if (gen != _joinGen) throw const PartySuperseded();
    final w = _waiting = Completer<PartyState?>();
    // Said until someone answers: one said before the server let us in is lost (it is said again
    // as soon as it does, see [_open]), and so is one when the connection drops.
    _broadcast('hello', {'ask': true});
    final again = Timer.periodic(const Duration(seconds: 2), (_) => _broadcast('hello', {'ask': true}));
    // 12 s for the room's host to answer, counted from when the server let us in: a connection
    // that went silent is made again first (through the relay where the network needs it), and
    // the first try failed with "not found" meanwhile (19.12). 35 s at most in all.
    Timer? afterJoin;
    void joined() {
      if (connected && afterJoin == null) {
        afterJoin = Timer(const Duration(seconds: 12), () {
          if (!w.isCompleted) w.complete(null);
        });
      }
    }

    addListener(joined);
    joined();
    final s = await w.future.timeout(const Duration(seconds: 35), onTimeout: () => null);
    removeListener(joined);
    afterJoin?.cancel();
    again.cancel();
    if (gen != _joinGen) throw const PartySuperseded();
    _waiting = null;
    if (s == null) {
      leave();
      return null;
    }
    _system('Ты в комнате $c');
    return s;
  }

  int _joinGen = 0;

  void leave() {
    _joinGen++;
    final w = _waiting;
    _waiting = null;
    if (w != null && !w.isCompleted) w.complete(null);
    if (code != null) _broadcast('bye', {});
    Diag.log('party', 'leave', {'code': code});
    _here?.cancel();
    _ping?.cancel();
    _clock.clear();
    _socket?.close();
    _socket = null;
    code = null;
    state = null;
    connected = false;
    _loading = false;
    members.clear();
    messages.clear();
    unread = 0;
    chatOpen = false;
    notifyListeners();
  }

  /// A local action in the player (play, pause, seek, new episode): everyone follows.
  void publish(PartyState s, {String? action}) {
    if (!active) return;
    state = s;
    _publishedAt = DateTime.now();
    _broadcast('state', {...s.toJson(), if (action != null) 'action': action});
  }

  /// When this one last played, paused or jumped (see the 'tick' case).
  DateTime _publishedAt = DateTime(2000);

  /// The leader's clock, every few seconds while playing, so others can correct drift.
  void tick(PartyState s) {
    if (!active || !leader) return;
    state = s;
    _broadcast('tick', s.toJson());
  }

  void say(String text) {
    final t = text.trim();
    if (t.isEmpty || !active) return;
    final cut = t.length > 500 ? t.substring(0, 500) : t;
    messages.add(PartyMessage(myName, cut, mine: true));
    _broadcast('chat', {'text': cut});
    notifyListeners();
  }

  void setChatOpen(bool open) {
    chatOpen = open;
    if (open) unread = 0;
    notifyListeners();
  }

  // ---- internals

  Future<void> _open(String c) async {
    leave();
    code = c;
    _joinedAt = DateTime.now().millisecondsSinceEpoch;
    Diag.log('party', 'open', {'code': c});
    _socket = _Socket('realtime:vzor-party-$c', _handle, (ok) {
      connected = ok;
      if (ok) _announce();
      if (ok && _waiting != null) _broadcast('hello', {'ask': true});
      notifyListeners();
    });
    await _socket!.connect();
    // Often enough for the signal bars by each friend to be current.
    _ping = Timer.periodic(const Duration(seconds: 10), (_) => _sendPing());
    _here = Timer.periodic(const Duration(seconds: 15), (_) {
      _announce();
      _prune();
      notifyListeners();
    });
    notifyListeners();
  }

  void _announce() => _broadcast('here', {
        'joined': _joinedAt,
        'loading': _loading,
        'ver': withBuild(appVersion),
        'av': Profile.shared.avatar,
        'uid': Account.shared.session?.userID ?? '',
        if (_watching.isNotEmpty) 'watch': _watching,
      });

  /// Player, voice and quality this device plays with, told to the room (each member's circle in
  /// the player menu shows them).
  Map<String, String> _watching = const {};

  void watching(String player, String dub, String quality) {
    final w = {'player': player, 'dub': dub, 'quality': quality};
    if (mapEquals(w, _watching)) return;
    _watching = w;
    if (active) _announce();
  }

  /// This app's version, told to the room (the log then shows who runs what). Set at start.
  static String appVersion = '';

  void _prune() {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 40));
    for (final id in members.keys.where((k) => members[k]!.seen.isBefore(cutoff)).toList()) {
      final m = members.remove(id)!;
      _shout('${m.name} пропал из комнаты: нет связи', Chime.left);
      onLeft?.call(id);
    }
  }

  /// Something everyone should notice: in the chat, over the player, and a short sound.
  void _shout(String text, Chime sound) {
    _system(text);
    onNotice?.call(text);
    sound.play();
  }

  void _system(String text) {
    messages.add(PartyMessage('', text, system: true));
    notifyListeners();
  }

  void _broadcast(String event, Map<String, dynamic> payload) =>
      _socket?.broadcast(event, {'joined': _joinedAt, ...payload, 'from': me, 'name': myName});

  void _handle(String event, Map p) {
    final from = p['from'];
    if (from is! String || from == me) return;
    final name = '${p['name'] ?? 'Друг'}';
    final known = members[from];
    if (event == 'bye') {
      if (members.remove(from) != null) {
        _shout('$name вышел из комнаты', Chime.left);
        onLeft?.call(from);
      }
      notifyListeners();
      return;
    }
    if (known == null) {
      final joined = (p['joined'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
      members[from] = PartyMember(from, name, joined);
      _shout('$name в комнате', Chime.joined);
      onJoined?.call(from);
      _sendPing();
      // Newcomer: tell them who we are and what is playing.
      _announce();
      if (leader && state != null) _broadcast('state', state!.toJson());
    } else {
      known.seen = DateTime.now();
      known.name = name;
      // First heard of by another message ("tick", "fit"), which doesn't say when they came: taken
      // for now, the newcomer counted itself the elder and both led, each following the other's
      // clock (1-2 s apart, never still). Their own word puts it right.
      final j = (p['joined'] as num?)?.toInt();
      if (j != null && j != known.joined) {
        Diag.log('party', 'joined-fixed', {'id': from.length > 8 ? from.substring(0, 8) : from, 'was': known.joined, 'now': j});
        known.joined = j;
      }
    }
    final m = members[from]!;
    if (p['av'] is String) m.avatar = p['av'] as String;
    if (p['uid'] is String) m.uid = p['uid'] as String;
    final w = p['watch'];
    if (w is Map) {
      m.player = '${w['player'] ?? ''}';
      m.dub = '${w['dub'] ?? ''}';
      m.quality = '${w['quality'] ?? ''}';
    }
    if (p['ver'] is String && m.version != p['ver']) {
      m.version = p['ver'] as String;
      Diag.log('party', 'member', {'id': from.length > 8 ? from.substring(0, 8) : from, 'ver': m.version});
    }
    if (p['loading'] is bool && (event == 'here' || event == 'load')) {
      final l = p['loading'] as bool;
      if (l && !m.loading) m.loadingSince = DateTime.now();
      m.loading = l;
    }
    switch (event) {
      case 'closed':
        _shout('$name закрыл плеер', Chime.left);
        return;
      case 'ping':
        final t0 = p['t0'];
        if (t0 is num) _broadcast('pong', {'to': from, 't0': t0, 't1': DateTime.now().millisecondsSinceEpoch});
        return;
      case 'pong':
        if (p['to'] != me || p['t0'] is! num || p['t1'] is! num) return;
        final t2 = DateTime.now().millisecondsSinceEpoch;
        final t0 = (p['t0'] as num).toInt(), t1 = (p['t1'] as num).toInt();
        final rtt = t2 - t0;
        final offset = t1 - (t0 + rtt ~/ 2);
        final old = _clock[from];
        // Keep the tightest sample, but let a stale one go after a while (clocks drift).
        if (old == null || rtt <= old.rtt || rtt < 400) _clock[from] = (offset: offset, rtt: rtt);
        m.ping = rtt;
        m.pingAt = DateTime.now();
        notifyListeners();
        return;
      case 'voice':
      case 'rtc':
      case 'talk':
        if (event == 'voice') {
          m.voice = p['on'] == true;
          m.muted = p['muted'] == true;
        }
        onSignal?.call(event, from, p);
      case 'fp-ask':
      case 'fp-stage':
      case 'fp':
      case 'fit':
        onAlign?.call(event, from, p);
      case 'hello':
        if (p['ask'] == true && state != null && leader) _broadcast('state', state!.toJson());
      case 'state':
      case 'tick':
        final s = PartyState.fromJson(p);
        if (s == null) break;
        // A tick sent before the leader heard this one's pause (or play) says the opposite: taken,
        // it played the film again here (a pause kept playing 6 s, then jumped back, 20.12).
        if (state != null && s.playing != state!.playing && DateTime.now().difference(_publishedAt) < const Duration(seconds: 4)) break;
        final filmChanged = state?.url != s.url;
        state = s;
        final w = _waiting;
        if (w != null && !w.isCompleted) {
          w.complete(s);
          break;
        }
        final who = event == 'tick' ? '' : name;
        if (onRemote != null) {
          onRemote!(s, who);
        } else if (filmChanged) {
          onIdleRemote?.call(s, who);
        }
        final action = p['action'];
        if (action is String && action.isNotEmpty) onNotice?.call('$name $action');
      case 'chat':
        final text = '${p['text'] ?? ''}';
        if (text.isEmpty) break;
        messages.add(PartyMessage(name, text.length > 500 ? text.substring(0, 500) : text));
        if (messages.length > 300) messages.removeAt(0);
        if (!chatOpen) {
          unread++;
          onNotice?.call('$name: $text');
        }
    }
    notifyListeners();
  }
}

/// A Phoenix channel on the shared Supabase Realtime server, reconnecting with backoff.
class _Socket {
  _Socket(this.topic, this.onEvent, this.onState);
  final String topic;
  final void Function(String event, Map payload) onEvent;
  final void Function(bool connected) onState;

  WebSocket? _ws;
  Timer? _beat, _retry, _noReply;
  int _ref = 0, _attempts = 0;
  String _joinRef = '';
  bool _closed = false;

  Future<void> connect() async {
    if (_closed) return;
    try {
      final ws = await WebSocket.connect(
              '${Supabase.defaultUrl.replaceFirst('https://', 'wss://')}/realtime/v1/websocket?apikey=${Supabase.defaultKey}&vsn=1.0.0')
          .timeout(const Duration(seconds: 12));
      if (_closed) {
        ws.close();
        return;
      }
      _ws = ws;
      Diag.log('party', 'socket-open', {'attempt': _attempts});
      _joinRef = '${_ref + 1}';
      _send({
        'topic': topic,
        'event': 'phx_join',
        'join_ref': '1',
        'payload': {
          'config': {
            'broadcast': {'ack': false, 'self': false},
            'presence': {'key': ''},
            'private': false
          },
        }
      });
      _beat = Timer.periodic(const Duration(seconds: 25), (_) => _send({'topic': 'phoenix', 'event': 'heartbeat', 'payload': {}}));
      ws.listen(_handle, onDone: _lost, onError: (_) => _lost(), cancelOnError: true);
      // No answer to the join: the connection opened and went silent (Russia without a VPN, 19.12:
      // it waited for ever). Closed, the network checked again, and connected anew.
      _noReply?.cancel();
      _noReply = Timer(const Duration(seconds: 6), () {
        if (_closed || !identical(_ws, ws)) return;
        Diag.log('party', 'no-reply', {'attempt': _attempts});
        // The next try through the relay (ready before it starts, 2 s on).
        unawaited(SiteRelay.shared.cloudStalled());
        ws.close();
      });
    } catch (e) {
      Diag.log('party', 'connect-failed', {'error': '$e'});
      _lost();
    }
  }

  void broadcast(String event, Map<String, dynamic> payload) => _send({
        'topic': topic,
        'event': 'broadcast',
        'join_ref': '1',
        'payload': {'type': 'broadcast', 'event': event, 'payload': payload}
      });

  void close() {
    _closed = true;
    _noReply?.cancel();
    _retry?.cancel();
    _beat?.cancel();
    _ws?.close();
    _ws = null;
  }

  void _lost() {
    _beat?.cancel();
    _ws = null;
    if (_closed) return;
    onState(false);
    _attempts++;
    final secs = min(60, 2 * pow(2, min(_attempts - 1, 5)).toInt());
    _retry = Timer(Duration(seconds: secs), connect);
  }

  void _send(Map<String, dynamic> m) {
    final ws = _ws;
    if (ws == null) return;
    _ref++;
    try {
      ws.add(jsonEncode({...m, 'ref': '$_ref'}));
    } catch (_) {}
  }

  void _handle(dynamic text) {
    if (text is! String) return;
    Map obj;
    try {
      obj = jsonDecode(text) as Map;
    } catch (_) {
      return;
    }
    final payload = obj['payload'] is Map ? obj['payload'] as Map : const {};
    if (obj['event'] == 'phx_reply' && obj['topic'] == topic && obj['ref'] == _joinRef) {
      _noReply?.cancel();
      final ok = payload['status'] == 'ok';
      if (ok) _attempts = 0;
      Diag.log('party', ok ? 'joined' : 'refused', {'reason': '${payload['response']}'});
      if (ok) {
        onState(true);
      } else {
        _ws?.close();
      }
      return;
    }
    if (obj['event'] == 'broadcast') {
      final inner = payload['payload'];
      final event = payload['event'];
      if (inner is Map && event is String) onEvent(event, inner);
    }
  }
}

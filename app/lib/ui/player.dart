import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'dart:async';
import 'dart:io';
import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/build_info.dart';
import '../core/autotest.dart';
import '../core/diag.dart';
import '../core/models.dart';
import '../core/kinoton_line.dart';
import '../core/line_meter.dart';
import '../core/net.dart';
import '../core/downloads.dart';
import '../core/cast.dart';
import '../core/library.dart';
import '../core/media_proxy.dart';
import '../core/party.dart';
import '../core/pip.dart';
import '../core/site.dart' show SiteClient;
import '../core/voice.dart';
import '../core/settings.dart';
import '../core/streams.dart';
import '../core/torrents.dart';
import 'feedback_screen.dart';
import 'party_ui.dart';
import 'float_window.dart';
import 'glow.dart';
import 'player_host.dart';
import '../core/aligner.dart';
import '../core/alloha.dart';
import '../core/feedback.dart';
import '../core/soundtrack.dart' show SoundtrackPlayer;
import '../core/recognizer.dart';
import '../core/film_tap.dart';
import '../core/progressive.dart';
import 'avatar.dart';
import 'cast_ui.dart';
import 'tv_bar.dart';
import 'widgets.dart';
import '../core/tizen.dart';
import 'film_view.dart';

/// One way to play an episode: a provider plus the exact stream.
class _Option {
  _Option({
    required this.source,
    required this.label,
    required this.url,
    this.dub = 0,
    this.height,
    this.offline = false,
    this.progressive = false,
  });
  final bool offline;

  /// The episode still downloading, played through the device's own server (disk, then internet).
  final bool progressive;

  /// ACDN, or a player that didn't load: the link is found when this option is opened.
  bool get lazy => url.isEmpty && !offline;
  final EpisodeSource source;
  final String label;
  final String url;
  final int dub;
  final int? height;
  Provider get provider => source.provider;
}

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, required this.media, required this.episodes, required this.start, this.party});
  final MediaItem media;
  final List<Episode> episodes;
  final int start;

  /// Joined a room: start where the room is, not where this device stopped.
  final PartyState? party;

  /// The self-check (AutoTest) works the player on screen through these.
  static _PlayerScreenState? _test;
  static void wireAutoTest() {
    AutoTest.makeRoom = () async {
      final t = _test;
      if (t == null || !t.mounted) return null;
      return WatchParty.shared.create(t._snapshot());
    };
    AutoTest.seek = (secs) => _test?.player.seek(Duration(milliseconds: (secs * 1000).round()));
    AutoTest.full = () => _test?._video.currentState?.toggleFullscreen();
    AutoTest.glow = (on) => Glow.tooSlow.value = !on;
    AutoTest.pick = (what, n) => what == 'dub' ? _test?._acdn(n) : _test?._acdnQuality(n);
    AutoTest.playPause = (play) => play ? _test?.player.play() : _test?.player.pause();
    AutoTest.episode = (ep, at) {
      final t = _test;
      if (t == null) return;
      final i = t.widget.episodes.indexWhere((e) => e.id == ep);
      if (i >= 0) t._go(i, at: Duration(milliseconds: (at * 1000).round()));
    };
    AutoTest.check = () async {
      final t = _test;
      if (t == null || !t.mounted || t._playing == null || t._playingProv != Provider.kinoton) return;
      final low = t._kinotonLow();
      if (low == null) return;
      final at = t.player.state.position.inMilliseconds / 1000;
      final shown = t._playing!;
      Diag.log('autotest', 'check-start', {'at': at, 'low': Uri.parse(low.url).pathSegments.last, 'shown': Uri.parse(shown.url).pathSegments.last});
      final f = await Aligner.offset(shown, low, at);
      Diag.log('autotest', 'check', {'fit': f?.toString(), 'shift': f == null ? null : f.map(at) - at, 'speed': f?.speed, 'r': f?.r});
    };
    AutoTest.where = () {
      final t = _test;
      if (t == null || !t.mounted) return null;
      final me = t._myProv;
      final from = t.party.state?.prov;
      final other = Provider.values.where((p) => p.name == from).firstOrNull;
      final pos = t.player.state.position.inMilliseconds / 1000;
      final fit = other == null || me == null || other == me ? null : t._fitAt(t._offKey(other, me), pos);
      return {
        'started': t.started,
        'ep': t.episode.id,
        'pos': (pos * 100).round() / 100,
        'prov': me?.name,
        'playing': t.player.state.playing,
        'roomProv': from,
        'roomEp': t.party.state?.episode,
        'roomPos': t._roomPos() == null ? null : (t._roomPos()! * 100).round() / 100,
        'fit': fit?.toString(),
        'url': t._playing?.url,
      };
    };
  }

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final player = Tizen.player(const PlayerConfiguration(title: 'Vzor', bufferSize: 64 << 20, logLevel: MPVLogLevel.warn));

  /// mpv's own warnings for the stream being opened (why a link didn't open), a few per open.
  int _mpvLogLeft = 0;
  final _video = GlobalKey<VideoState>();
  late final FileBars? _fileBars = Glow.supported ? FileBars(player) : null;
  late final controller = VideoController(player,
      configuration: Platform.isAndroid && Settings.shared.plainVideo
          ? const VideoControllerConfiguration(vo: 'mediacodec_embed', hwdec: 'mediacodec')
          : const VideoControllerConfiguration());
  bool _voSwitched = false;
  late int index = widget.start;
  List<_Option> options = [];
  int optionIndex = 0;
  String? status;
  String? error;
  bool started = false;

  /// From choosing an option to the player having its file: the old file may still play (ACDN
  /// takes seconds to give a link), and its time must not count as the new one started.
  bool _opening = false;

  /// Bumped when the option changes: the player's controls take the top bar once and keep it, so
  /// the names in it listen to this instead of waiting for a rebuild (they showed the old player).
  final _shown = ValueNotifier<int>(0);

  /// The last place the playing file reported. The player's own state said 0 at times when a
  /// switch asked for it (and the new player started from the beginning), so switches take this.
  Duration _placeNow = Duration.zero;

  /// Where the video is now, for a switch.
  Duration get _here {
    final p = player.state.position;
    if (p != _placeNow) Diag.log('player', 'here', {'state': p.inSeconds, 'last': _placeNow.inSeconds});
    return p > Duration.zero ? p : _placeNow;
  }
  bool buffering = false;
  /// When a piece of the stream was refused last, and the place reached by plain playing (not a
  /// jump) before that: a refused piece can carry the player to "the end" (see [_ended]).
  DateTime _brokeAt = DateTime(2000);
  Duration _steadyPos = Duration.zero, _prevPos = Duration.zero;
  Timer? _endTimer;
  Timer? _loadedTimer;
  Timer? startTimer;

  /// The option whose link is in the player now. An ACDN option takes a few seconds to get its
  /// link, and an error the previous link reports meanwhile is not about it.
  _Option? _inPlayer;

  /// The player opened last.
  static State? _latest;
  Timer? saveTimer;

  /// How smoothly the picture goes: dropped frames are counted and written to the log every 15 s.
  Timer? _framesTimer;
  Timer? _acdnTimer;
  int _drops = 0, _decoderDrops = 0;
  bool _lightDecoding = false;
  final subs = <StreamSubscription>[];
  Provider? preferred = Settings.shared.provider;

  /// The dub picked for this title last time (its name, per player), see Settings.choiceFor.
  String? savedDub;

  /// The dub heard last ([_dubKey]): another player opens with the same one where it has it.
  /// KINOGO took its first dub instead, 11 dB quieter than the one playing in CCDN (22.12).
  String? _heardDub;
  void _noteDub() {
    if (started) _heardDub = _playingKey() ?? _heardDub;
  }

  /// [_heardDub]'s place among [dubs], -1 when not there.
  int _heardIn(List<Dub> dubs) => _heardDub == null ? -1 : dubs.indexWhere((d) => _dubKey(d.name) == _heardDub);
  /// The quality picked: kept in the settings, so the next title opens in it too.
  int? _preferredHeight = Settings.shared.quality;
  int? get preferredHeight => _preferredHeight;
  set preferredHeight(int? h) {
    _preferredHeight = h;
    Settings.shared.setQuality(h);
  }

  int preferredDub = 0;
  int preferredCcdnDub = 0;
  int preferredAcdnDub = 0;

  /// ACDN: the qualities its link for the playing episode and dub came in, highest first.
  List<int> _acdnHeights = const [];
  int? _acdnHeight;

  /// ACDN: the quality the line keeps up with, found while it stood still, and when. Shared by the
  /// players of this run for a while; a quality picked by hand ([_acdnPicked]) is kept as it is.
  static (int, DateTime)? _acdnFits;
  bool _acdnPicked = false;
  int _acdnWaits = 0;

  /// Opening titles the playing stream marks (seconds, ACDN's skip marks), and the ones jumped over.
  List<(int, int)> _skips = const [];
  final _skipped = <int>{};

  Episode get episode => widget.episodes[index];

  // ---- watching together
  final party = WatchParty.shared;
  DateTime _quietUntil = DateTime(2000);
  PartyState? _pendingRemote;
  PartyState? _otherFilm;
  bool _switching = false;
  Timer? _tickTimer, _rateTimer;
  Duration _lastPos = Duration.zero;
  DateTime _lastPosAt = DateTime.now();
  final _notices = <(int, String)>[];
  int _noticeId = 0;

  /// Paused because someone in the room is still loading; resumes by itself when they are ready.
  bool _held = false;
  Timer? _loadTimer;

  bool get _quiet => DateTime.now().isBefore(_quietUntil);

  /// Tell the room when this device is opening the video or stuck buffering (after a short grace).
  void _reportLoading() {
    if (!party.active) return;
    final loading = !started || buffering;
    _loadTimer?.cancel();
    if (!loading) {
      party.setLoading(false);
    } else {
      _loadTimer = Timer(Duration(milliseconds: started ? 1200 : 0), () {
        if (mounted && (!started || buffering)) party.setLoading(true);
      });
    }
  }

  /// Someone else is loading: hold here. Everyone ready again: carry on if the room is playing.
  void _onParty() {
    if (!mounted || !party.active) return;
    final waiting = party.waitingFor.isNotEmpty;
    if (waiting && started && player.state.playing) {
      Diag.log('party', 'hold', {'for': [for (final m in party.waitingFor) m.id.length > 8 ? m.id.substring(0, 8) : m.id]});
      _held = true;
      player.pause();
    } else if (!waiting && _held) {
      _held = false;
      if (party.state?.playing ?? true) {
        player.play();
        // Where it goes on from, at once: the last tick said it stood (see PartyState.held).
        if (party.leader) party.tick(_snapshot(playing: true));
      }
    }
    setState(() {});
  }
  void _hush([int ms = 1500]) => _quietUntil = DateTime.now().add(Duration(milliseconds: ms));

  PartyState _snapshot({bool? playing}) => PartyState(
        url: widget.media.url,
        title: widget.media.title,
        poster: widget.media.poster,
        episode: episode.id,
        pos: player.state.position.inMilliseconds / 1000,
        playing: playing ?? (player.state.playing || _held),
        held: _held && playing == null,
        at: DateTime.now().millisecondsSinceEpoch,
        prov: _myProv?.name,
      );

  void _publish(String action) {
    _tellWatching();
    if (party.active && started && !_quiet) party.publish(_snapshot(), action: action);
  }

  /// Player, voice and quality playing here, for the others' menus (see Party.watching).
  void _tellWatching() {
    if (!party.active || !mounted) return;
    final o = current;
    if (o == null) return;
    final player = o.offline ? 'Скачано (${_dl?.provider.title ?? ''})' : o.provider.title;
    var dub = '';
    if ((o.provider == Provider.kinoton || o.provider == Provider.alloha || o.provider == Provider.collaps) && o.source.dubs.isNotEmpty && !o.offline) {
      dub = o.source.dubs[o.dub.clamp(0, o.source.dubs.length - 1)].name;
    } else {
      final tr = _audioTracks;
      final i = tr.indexWhere((t) => t.id == this.player.state.track.audio.id);
      if (i >= 0 && tr.length > 1) dub = _audioName(tr[i], i, tr);
    }
    final h = o.provider == Provider.alloha ? _acdnHeight : o.height;
    final w = this.player.state.width ?? 0, vh = this.player.state.height ?? 0;
    final quality = h != null ? '${h}p' : vh > 0 ? '${HLS.nominalHeight(w, vh)}p' : '';
    party.watching(player, dub, quality);
  }

  /// Where the room is right now, by the last state anyone sent; null if it's another film or episode.
  double? _roomPos() {
    final s = party.state;
    if (s == null || s.url != widget.media.url || s.episode != episode.id) return null;
    final at = s.pos + s.ran(party.ageOf(s));
    return at + _shiftFrom(s.prov, at);
  }

  // ---- the same scene in another version (another player): see Aligner

  /// The player whose timeline this one plays (a download keeps its player's).
  Provider? get _myProv {
    final o = current;
    if (o == null) return null;
    if (o.offline) return _dl?.provider;
    return o.provider;
  }

  /// Measures of where the scenes of one player are in another (see [Fit]), by pair, in the order
  /// of the first one's time: between two the earlier holds (an ad or a cut between them belongs
  /// to the later one). Kept both ways.
  final _fits = <String, List<Fit>>{};
  final _measuring = <String>{};

  /// When a pair can be measured again after a try that gave nothing: a minute after an error, 20 s
  /// after an unsure answer (the next one may agree with it). Each try opens hidden players, and a
  /// room state comes every few seconds.
  final _measureFailed = <String, DateTime>{};

  /// When this episode's first measure in a room began, and whether an automatic report went out
  /// because none was taken for minutes (the friend's log is the one nobody can read otherwise).
  DateTime? _alignSince;
  bool _alignReported = false;

  /// A pair's last measures that were likely but not clear (see [Fit.likely]).
  final _unsure = <String, List<Fit>>{};
  String _offKey(Provider a, Provider b) => '${episode.id}|${a.name}|${b.name}';

  /// Pairs measured (or told by a friend) in this player: a kept measure from before is used at
  /// once but measured again.
  final _checked = <String>{};

  /// The measures of pair [k], from disk the first time (see [FitStore]). None for this episode:
  /// the pair's shift on another episode of the film, for now (the same two players mostly differ
  /// by the same logo or intro each episode; following with no shift at all was surely off).
  List<Fit>? _fitsOf(String k) {
    if (!_fits.containsKey(k)) {
      var kept = FitStore.get(widget.media.url, k);
      if (kept.isNotEmpty) {
        Diag.log('align', 'kept', {'pair': k, 'fit': '${kept.first}'});
      } else {
        final pair = k.substring(k.indexOf('|'));
        final other = [
          for (final e in _fits.entries)
            if (e.key.endsWith(pair) && e.key != k && e.value.isNotEmpty) e.value.first
        ].lastOrNull ?? FitStore.anyFor(widget.media.url, pair);
        if (other != null) {
          final shift = other.y - other.x;
          kept = [Fit(0, shift, 1, -1, 0)]; // r -1: a guess (its speed is no measure)
          Diag.log('align', 'guess', {'pair': k, 'shift': shift.toStringAsFixed(1)});
        }
      }
      _fits[k] = kept;
    }
    return _fits[k];
  }

  /// Where to open on joining a room: its place moved into this player's timeline when a measure
  /// of the pair is kept from before (else this one opens off by the versions' difference and
  /// jumps once it plays).
  double _roomStart(PartyState p) {
    final from = Provider.values.where((v) => v.name == p.prov).firstOrNull;
    final me = _optionsFor(episode).firstOrNull?.provider;
    if (from == null || me == null || from == me || p.episode != episode.id) return p.pos;
    final fit = _fitAt(_offKey(from, me), p.pos);
    final at = fit?.map(p.pos) ?? p.pos;
    return at < 0 ? 0 : at;
  }

  /// The measure of pair [k] for the first player's position [at].
  Fit? _fitAt(String k, double at) {
    final fs = _fitsOf(k);
    if (fs == null || fs.isEmpty) return null;
    Fit? got;
    for (final f in fs) {
      if (f.x <= at) got = f;
    }
    return got ?? fs.first;
  }

  void _addFit(String k, Fit f) {
    final fs = _fitsOf(k)!;
    if (!_checked.contains(k)) fs.clear(); // a kept one from before gives way to a fresh one
    _checked.add(k);
    // A measure replaces the ones of the same stretch (the piece it compared is 40 s long).
    fs.removeWhere((o) => (o.x - f.x).abs() < 40);
    fs
      ..add(f)
      ..sort((p, q) => p.x.compareTo(q.x));
    FitStore.put(widget.media.url, k, fs);
  }

  /// How far apart players stay sure: a new measure once the scene is this far from every earlier
  /// one (playing on or a jump), so an ad or a cut in one of them is caught where it is. 150 s let a
  /// sponsor's piece in the middle of CCDN's film (20.12, 19 s) put a room out of step for minutes.
  static const _remeasureEvery = 90.0;

  double _shiftFrom(String? fromName, [double? at]) {
    final from = Provider.values.where((p) => p.name == fromName).firstOrNull, me = _myProv;
    if (from == null || me == null || from == me) return 0;
    final k = _offKey(from, me);
    final pos = at ?? player.state.position.inMilliseconds / 1000;
    final fit = _fitAt(k, pos);
    // Not measured near here yet: the last measure (or 0) for now, measure in the background.
    final near = _checked.contains(k) && (_fits[k]?.any((f) => (pos - f.x - Aligner.half).abs() < _remeasureEvery) ?? false);
    // A kept measure does for the first 40 s after a start or a jump: checking it at once read
    // KINOGO beside a film just loading there, on 1 MB/s it stood 20-30 s (9.12).
    final settling = fit != null && fit.r >= 0 && DateTime.now().difference(_steadySince) < const Duration(seconds: 40);
    if (started && !near && !settling) _measure(from, me, pos);
    // A guess from another episode is not said: a friend would take it for a measure and stop
    // measuring.
    if (fit != null && fit.r >= 0) _resendFit(from, me, fit);
    return fit?.shiftAt(pos) ?? 0;
  }

  /// A pair with a fit only here: say it again now and then. A friend that missed the first "fit"
  /// (its room connection came and went) followed this device with no shift while this one followed
  /// it with one: both jumped after each other, 13 s every time.
  final _fitSent = <String, DateTime>{};
  void _resendFit(Provider from, Provider to, Fit f) {
    if (!party.active) return;
    final k = _offKey(from, to);
    final last = _fitSent[k];
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 15)) return;
    _fitSent[k] = DateTime.now();
    _sendFit(from, to, f);
  }

  void _sendFit(Provider from, Provider to, Fit f) => party.send('fit', {
        'url': widget.media.url,
        'ep': episode.id,
        // Not "from": the room marks every message with its sender under that name.
        'fromProv': from.name,
        'toProv': to.name,
        'x': f.x,
        'y': f.y,
        'speed': f.speed,
        'r': f.r,
        'next': f.next,
      });

  /// Whether positions from player [fromName] can be lined up here: the same player, or a fit for
  /// the pair is known.
  bool _canMap(String? fromName) {
    final me = _myProv;
    if (fromName == null || me == null || fromName == me.name) return true;
    final from = Provider.values.where((p) => p.name == fromName).firstOrNull;
    return from == null || (_fitsOf(_offKey(from, me))?.isNotEmpty ?? false);
  }

  // Friends on different players: the one on player A sends the loudness line of its video around
  // a moment, the one on B looks for it in its own. Nobody has to open the other's player (which
  // may not load on this device at all).
  final _fpWait = <String, Completer<(List<double>, double?)>>{};

  /// Where this player began playing on after the last jump or opening.
  double? _playedFrom;

  /// ACDN: the moment whose line [Aligner.known] can read without asking ACDN for anything: 60 s
  /// whose pieces the proxy holds already (played lately, a jump or not). ACDN gives the app only
  /// pieces near where its player is: a line from elsewhere got no sound at all. Asking for a
  /// minute played on without a jump never came while the room jumped about.
  /// The moment and the half of the piece around it: the whole minute, or before it is there
  /// 40 s (see [Aligner.shortHalf]; later measures, once the minute is played, take it whole).
  /// [near]: the moment a friend asked about; the minute is looked for no earlier than 90 s
  /// before it (after a jump the old minute came back, 250 s from where the friend had read its
  /// own player ahead, and that reading went for nothing).
  (double, double)? _acdnPlayedMoment({double? near}) {
    if (!started) return null;
    final pos = player.state.position.inMilliseconds / 1000;
    final from = (near ?? 0) - 90 > Aligner.firstAt ? near! - 90 : Aligner.firstAt;
    final m = MediaProxy.shared.keptMoment(pos, Aligner.half, from);
    if (m != null) return (m, Aligner.half);
    final s = MediaProxy.shared.keptMoment(pos, Aligner.shortHalf, from);
    return s == null ? null : (s, Aligner.shortHalf);
  }

  /// Waits (up to [limit]) for [_acdnPlayedMoment].
  Future<(double, double)?> _acdnMoment({double? near, Duration limit = const Duration(seconds: 90)}) async {
    final end = DateTime.now().add(limit);
    final ep = episode;
    // Another episode now: its pieces are no minute of the one asked about.
    while (mounted && episode == ep) {
      final m = _acdnPlayedMoment(near: near);
      if (m != null) return m;
      if (DateTime.now().isAfter(end)) return null;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return null;
  }
  /// The episode a friend's ask is being answered for (one at a time; an ask about another episode
  /// no longer holds a new one back: it ends by itself once the episode changed).
  String? _fpBusy;

  void _onAlign(String event, String from, Map p) async {
    if (event != 'fit' && p['at'] is! num) return;
    final at = (p['at'] as num?)?.toDouble() ?? 0;
    if (event == 'fp-ask') {
      // "wide" goes back in every answer: the asker waits under a key with it.
      final base = {'url': p['url'], 'ep': p['ep'], 'prov': p['prov'], 'at': at, if (p['wide'] == true) 'wide': true};
      // Every refusal is said out loud: the asker's log is the only one anybody reads.
      void refuse(String why) {
        Diag.log('align', 'fp-refuse', {'why': why});
        party.send('fp', {...base, 'err': why});
      }
      if (p['url'] != widget.media.url || p['ep'] != episode.id) {
        return refuse('другая серия: ${episode.id}');
      }
      if (p['prov'] != _playingProv?.name) return refuse('играет ${_playingProv?.name}');
      final src = _playing;
      if (src == null || !started) return refuse('видео ещё не идёт');
      if (_fpBusy == episode.id) return refuse('занят прошлым замером');
      final busy = _fpBusy = episode.id;
      // The dub asked for if this player has it; ACDN and KINOGO only the one shown (see _fixedDub).
      final askedKey = p['key'] is String ? p['key'] as String : null;
      final prov = _playingProv!;
      final useKey = !_fixedDub(prov) && askedKey != null && _dubIndex(prov, askedKey) >= 0 ? askedKey : _playingKey();
      party.send('fp-stage', {...base, 'stage': 'замеряю', if (useKey != null) 'key': useKey});
      // "wide": the asker has only a short piece of its own (ACDN) and looks for it in a wide line
      // of this player.
      final wide = p['wide'] == true;
      try {
        final id = player.state.track.audio.id;
        final me = (prov == Provider.alloha ? null : await _sourceOf(prov, key: useKey)) ??
            AlignSource(src.url, src.headers, audio: id == 'auto' || id == 'no' ? null : id);
        // ACDN: not the asked moment but the minute just played (see _acdnPlayedMoment); the
        // answer says where it begins and the asker looks for it there.
        var moment = at, half = Aligner.half;
        if (_playingProv == Provider.alloha && !wide) {
          final m = await _acdnMoment(near: at);
          if (p['ep'] != episode.id) return refuse('другая серия: ${episode.id}');
          if (m == null) return refuse('ACDN ещё не проиграл минуту подряд');
          (moment, half) = m;
        }
        final line = await (wide ? Aligner.search(me, moment) : Aligner.known(me, moment, half: half))
            .timeout(const Duration(seconds: 70), onTimeout: () => const <double>[]);
        Diag.log('align', 'fp-sent', {'n': line.length, 'at': moment.round(), 'asked': at.round(), 'wide': wide});
        if (!party.active) return;
        if (line.length >= 150) {
          // Where the line begins, by this app's own lengths (the asker's version may differ).
          final from = wide ? Aligner.searchFrom(moment) : Aligner.knownFrom(moment, half);
          party.send('fp', {...base, 'lineFrom': from, 'v': [for (final x in line) (x * 10).round()]});
        } else {
          refuse('звук не снялся: ${line.length} из 400 (${Aligner.lastError ?? 'без ошибки'})');
        }
      } catch (e) {
        refuse('$e');
      } finally {
        if (_fpBusy == busy) _fpBusy = null;
      }
    } else if (event == 'fit') {
      // A friend measured a pair of players: the same scenes for this device too.
      final f = Provider.values.where((x) => x.name == p['fromProv']).firstOrNull;
      final t = Provider.values.where((x) => x.name == p['toProv']).firstOrNull;
      if (f == null || t == null || p['url'] != widget.media.url || p['ep'] != episode.id) return;
      if (p['x'] is! num || p['y'] is! num || p['speed'] is! num) return;
      double n(Object? v) => v is num ? v.toDouble() : 0;
      final fit = Fit(n(p['x']), n(p['y']), n(p['speed']), n(p['r']), n(p['next']));
      Diag.log('align', 'fit-got', {'from': f.name, 'to': t.name, 'fit': '$fit'});
      _addFit(_offKey(f, t), fit);
      _addFit(_offKey(t, f), fit.inverse);
    } else if (event == 'fp-stage') {
      Diag.log('align', 'fp-stage', {'stage': '${p['stage']}', 'key': p['key']});
      final c = _fpStage['${p['prov']}|${at.round()}'];
      if (c != null && !c.isCompleted) c.complete(p['key'] is String ? p['key'] as String : null);
    } else {
      final w = _fpWait['${p['prov']}|${at.round()}${p['wide'] == true ? '|w' : ''}'];
      if (w == null || w.isCompleted) return;
      if (p['v'] is List) {
        w.complete(([for (final x in p['v'] as List) (x as num) / 10], (p['lineFrom'] is num ? (p['lineFrom'] as num).toDouble() : null)));
      } else {
        // The friend says why it couldn't (shown in this device's log).
        Diag.log('align', 'fp-refused', {'why': '${p['err']}'});
        w.complete((const <double>[], null));
      }
    }
  }

  /// The loudness line of player [from] around [at], from a friend in the room who plays it.
  /// [wide]: the long line to search in (see [Aligner.search]) instead of the 40 s around [at].
  /// With it, where the friend's line begins (null from versions that don't say).
  Future<(List<double>, double?)?> _askFriend(Provider from, double at, {bool wide = false, String? dub}) async {
    if (!party.active) return null;
    final key = '${from.name}|${at.round()}${wide ? '|w' : ''}';
    final c = _fpWait[key] = Completer<(List<double>, double?)>();
    party.send('fp-ask', {'url': widget.media.url, 'ep': episode.id, 'prov': from.name, 'at': at, if (wide) 'wide': true, if (dub != null) 'key': dub});
    try {
      // An ACDN friend may first wait to have played a minute on (see _acdnMoment).
      return await c.future.timeout(Duration(seconds: wide ? 100 : 170));
    } on TimeoutException {
      Diag.log('align', 'fp-timeout', {'prov': from.name});
      return null;
    } finally {
      _fpWait.remove(key);
    }
  }

  /// Opened link and headers of the playing option, for comparing.
  AlignSource? _playing;
  Provider? _playingProv;

  /// Set when the video moves to another player (or resumes on one other than last time): once it
  /// plays, the new one is moved to the same scene.
  (Provider, Duration)? _switchFrom;

  void _markSwitch(_Option? from, Duration? at) {
    _noteDub();
    final p = from == null || from.offline ? _dl?.provider : from.provider;
    if (p != null && at != null && at > Duration.zero) _switchFrom = (p, at);
  }

  /// A link to compare for [p]: the playing one, or the first option of that player.
  /// KINOGO's lowest quality of the dub watched, to measure by: the sound is the same in every
  /// quality, and three hidden players reading 1080p took 45 s and more (one heard nothing), the
  /// room stayed apart, and on the phone they took the line from the film itself ("связь пропала").
  AlignSource? _kinotonLow({String? key}) {
    // From the episode, not [options]: a refresh puts new sources there while the options in the
    // player keep the old ones.
    final o = options.where((x) => x.provider == Provider.kinoton && !x.offline && !x.progressive).firstOrNull;
    final src = episode.sources.where((x) => x.provider == Provider.kinoton && !x.placeholder).firstOrNull;
    if (o == null || src == null) return null;
    final ds = src.dubs;
    if (ds.isEmpty) return null;
    final named = key == null ? -1 : ds.indexWhere((x) => _dubKey(x.name) == key);
    final d = (named >= 0 ? named : current?.provider == Provider.kinoton ? current!.dub : o.dub).clamp(0, ds.length - 1);
    final vs = [...ds[d].variants]..sort((a, b) => a.height.compareTo(b.height));
    // By its list of pieces, as it is watched: the file has 20 MB of index to read first.
    final url = vs.where((v) => v.hls.contains('.m3u8')).firstOrNull?.hls ?? vs.firstOrNull?.mp4;
    return url == null ? null : AlignSource(url, Net.headers(Provider.kinoton));
  }

  Future<AlignSource?> _sourceOf(Provider p, {String? key}) async {
    if (p == Provider.kinoton) {
      // Links of a while ago are refused (see _openOption): a friend's app that never opened
      // KINOGO measured with those and heard nothing.
      if (!_kinotonFresh && !_kinotonFailedLately) {
        final o = options.where((x) => x.provider == Provider.kinoton && !x.offline).firstOrNull;
        if (o != null) {
          try {
            await StreamResolver.refresh(Provider.kinoton, o.source.embed, widget.episodes).timeout(const Duration(seconds: 15));
            _kinotonAt = DateTime.now();
          } catch (e) {
            Diag.log('kinoton', 'refresh-failed', {'error': '$e'});
            _kinotonFailedAt = DateTime.now();
          }
        }
      }
      final low = _kinotonLow(key: key);
      if (low != null) {
        return AlignSource(await (low.url.contains('.m3u8') ? KinotonLine.shared.wrapList(low.url) : KinotonLine.shared.wrap(low.url)), const {});
      }
    }
    // The torrent: straight from its stream server, marked as a reader beside the player, so the
    // player's own reading and jumps go on (it dropped them, and the film was read from the start).
    if (p == Provider.torrent) {
      final t = _torrent;
      if (t == null) return null;
      final id = _playingProv == p ? player.state.track.audio.id : 'auto';
      return AlignSource('${t.url}?side=1', const {}, audio: id == 'auto' || id == 'no' ? null : id);
    }
    // CCDN: every dub is a track of the same file; the one asked for by its number.
    final ti = p == Provider.collaps ? _dubIndex(p, key) : -1;
    final track = ti >= 0 ? '${ti + 1}' : null;
    // While another player is being opened [current] already names it but the old link still plays.
    if (_playingProv == p && _playing != null) {
      final id = player.state.track.audio.id;
      return AlignSource(_playing!.url, _playing!.headers, audio: track ?? (id == 'auto' || id == 'no' ? null : id));
    }
    // ACDN only by the links the visible player had: the proxy still keeps their pieces, so the
    // measuring reads nothing new from ACDN. Without them a friend who plays it sends the line.
    if (p == Provider.alloha) return _acdnSeen?.$1 == episode.id ? _acdnSeen!.$2 : null;
    final o = options.where((x) => x.provider == p && !x.offline && !x.progressive && !x.source.placeholder).firstOrNull;
    if (o == null || o.lazy) return null;
    return _proxied(p, o.url, Net.headers(p), audio: track);
  }

  final _fpStage = <String, Completer<String?>>{};

  /// One name for a dub across players: "Кубик в кубе (18+)", "Кубик в Кубе · WEB-DL" and "Кубик в
  /// Кубе (Проф.двухголосый)" are one; every original is "orig".
  static String _dubKey(String name) {
    final n = name.toLowerCase();
    // ACDN's "Не требуется": the film is Russian, its own sound (CCDN: "Рус. Оригинальный").
    if (RegExp(r'orig|ориг|англ|english|не требуется').hasMatch(n)) return 'orig';
    return n.split(RegExp(r'[(·]')).first.replaceAll(RegExp(r'[^a-zа-яё0-9]'), '');
  }

  List<String> _dubNames(Provider p) {
    final src = episode.sources.where((x) => x.provider == p && !x.placeholder).firstOrNull;
    if (src == null) return const [];
    return src.dubs.isNotEmpty ? [for (final d in src.dubs) d.name] : src.audioNames;
  }

  int _dubIndex(Provider p, String? key) => key == null ? -1 : _dubNames(p).indexWhere((n) => _dubKey(n) == key);

  /// The dub playing here.
  String? _playingKey() {
    final o = current;
    if (o == null) return null;
    final names = _dubNames(o.provider);
    if (o.provider == Provider.collaps && o.source.dubs.isEmpty) {
      final id = int.tryParse(player.state.track.audio.id);
      final i = (id ?? 1) - 1;
      return i >= 0 && i < names.length ? _dubKey(names[i]) : null;
    }
    return o.dub >= 0 && o.dub < names.length ? _dubKey(names[o.dub]) : null;
  }

  /// ACDN and KINOGO keep each dub in a file of its own, and the files are not cut alike (KINOGO's
  /// LostFilm was 3.4 s off its HDrezka, 9.12): measured only by the dub shown. CCDN has every dub
  /// as a track of one file: any of them is its timeline, so it takes the other one's dub.
  static bool _fixedDub(Provider p) => p != Provider.collaps;

  /// The dub a measure here goes by: the one shown here when this player keeps dubs apart, else
  /// [friend]'s (the dub a friend's ACDN or KINOGO said it plays), else the one shown here.
  String? _measureKey(Provider mine, String? friend) => _fixedDub(mine) || friend == null ? _playingKey() : friend;

  /// The last ACDN link played in this episode.
  (String, AlignSource)? _acdnSeen;

  /// The hidden player that measures goes through the app like the visible one: its own HTTPS
  /// breaks on CCDN's and ACDN's servers, and CCDN's DASH wants the headers on every piece.
  /// Straight, it heard nothing (0 seconds of sound) and the room never lined up; on the phone
  /// KINOGO's file gave "no sound file" the same way.
  Future<AlignSource> _proxied(Provider p, String url, Map<String, String> h, {String? audio}) async {
    if (p == Provider.kinoton) {
      return url.contains('.m3u8')
          ? AlignSource(url, h, audio: audio)
          : AlignSource(await KinotonLine.shared.wrap(url), const {}, audio: audio);
    }
    return AlignSource(await MediaProxy.shared.wrap(url, h, gentle: p == Provider.alloha), const {}, audio: audio);
  }

  /// Measures where [from]'s scene at [at] is in [to], remembers it both ways and returns it. With
  /// an earlier measure of the pair it looks where that one says the scene should be, at its speed.
  Future<Fit?> _measure(Provider from, Provider to, double at) async {
    final k = _offKey(from, to);
    final notBefore = _measureFailed[k];
    if (notBefore != null && DateTime.now().isBefore(notBefore)) return null;
    if (!_measuring.add(k)) return null;
    if (party.active) _alignSince ??= DateTime.now();
    final ep = episode.id;
    final near = _fitAt(k, at);
    // A guess from another episode says where to look, not at which speed.
    final before = near != null && near.r < 0 ? null : near;
    // The first measure no earlier than [Aligner.firstAt]: its fit holds back to the start too.
    if (before == null && at < Aligner.firstAt) at = Aligner.firstAt;
    final guess = near?.map(at) ?? at;
    Fit? got;
    // Both lines from the same dub where it can be (see _fixedDub): measured on each one's own, two studios'
    // voices put the scenes 1.5 s apart on screen while the sound lines agreed (9.12).
    final dub = _measureKey(to, null);
    try {
      final b = await _sourceOf(to, key: dub);
      AlignSource? a;
      // A friend's KINOGO is read by the friend: which dub (which file) it shows is known there only.
      if (from != Provider.kinoton) {
        try {
          a = await _sourceOf(from, key: dub);
        } catch (_) {}
      }
      if (b == null) {
        Diag.log('align', 'no-source', {'to': to.name});
      } else if (to == Provider.alloha) {
        // ACDN refuses the app for reading minutes of it fast: from it only the short piece around
        // the moment (mostly already kept by the proxy), the long search in the other player.
        final back = before == null ? null : [1 / before.speed];
        Fit? fit;
        if (a != null) {
          // From ACDN only the minute just played (see _acdnPlayedMoment), the other player
          // searched where it should be.
          final m = _acdnPlayedMoment();
          if (m == null) {
            Diag.log('align', 'acdn-wait', {'from': _playedFrom?.round()});
          } else {
            final other = near?.inverse.map(m.$1) ?? m.$1;
            fit = await Aligner.offset(b, a, m.$1, bAt: other, speeds: back, half: m.$2);
          }
        } else {
          // The other player doesn't open here: the friend who plays it measures (it asks for the
          // short ACDN line, cheap here, and searches its own player, fast there) and sends the
          // result ("fit"). Asking it for a wide line too made its phone decode two long pieces
          // at once, and neither came in time.
          Diag.log('align', 'friend-measures', {'from': from.name});
        }
        got = fit?.inverse;
      } else {
        final speeds = before == null ? null : [before.speed];
        if (a != null) {
          got = await Aligner.offset(a, b, at, bAt: guess, speeds: speeds);
        } else {
          // The other player doesn't open here: its line comes from a friend who plays it. Its
          // moment may differ from the one asked (ACDN sends the minute it just played): this
          // player is searched around where that one is.
          // This player is read meanwhile: the answer took some 50 s (an ACDN friend plays a
          // minute on first) and only then 25 s more went on reading KINOGO here.
          // The friend says which dub its line is of (ACDN: the one it plays); this side reads the same.
          final stage = _fpStage['${from.name}|${at.round()}'] = Completer<String?>();
          final asked = _askFriend(from, at, dub: _fixedDub(to) ? dub : null);
          final said = await stage.future.timeout(const Duration(seconds: 8), onTimeout: () => null);
          _fpStage.remove('${from.name}|${at.round()}');
          final use = _measureKey(to, said);
          final mine = (use == null ? null : await _sourceOf(to, key: use)) ?? b;
          Diag.log('align', 'dub', {'here': use, 'friend': said, 'same': use == said});
          final pre = Aligner.searchAround(mine, _fitAt(k, at)?.map(at) ?? at)
              .then<(double, List<double>)?>((x) => x, onError: (_) => null);
          final la = await asked;
          if (la == null || la.$1.isEmpty) {
            Diag.log('align', 'no-source', {'from': from.name, 'to': to.name});
          } else {
            // The middle of the friend's line: 60 s, or 40 for a first measure with ACDN.
            final aAt = la.$2 == null ? at : la.$2! + la.$1.length * 0.05;
            final aGuess = _fitAt(k, aAt)?.map(aAt) ?? aAt;
            final wide = await pre;
            final cut = wide == null ? null : Aligner.cut(wide, aGuess);
            Diag.log('align', 'read-before', {'had': cut != null, 'from': wide?.$1.round(), 'secs': (wide?.$2.length ?? 0) ~/ 10, 'need': aGuess.round()});
            final lb = cut ?? await Aligner.search(mine, aGuess);
            got = Aligner.measure(la.$1, aAt, lb, aGuess, speeds: speeds, aFrom: la.$2);
          }
        }
      }
    } catch (e) {
      Diag.log('align', 'failed', {'error': '$e'});
    } finally {
      _measuring.remove(k);
    }
    if (_playingProv != to) got = null; // the player changed while measuring
    Fit? take;
    // Sure, but seconds away from what this very viewing measured before: an ad or a cut, or a misread
    // line (23.12, 7 s). Taken when the next measure, started at once, says the same.
    final jump = got != null && before != null && _checked.contains(k) && (got.map(at) - before.map(at)).abs() > 1.5;
    if (got != null && got.clear && jump && !(_unsure[k] ?? const <Fit>[]).any(got.agrees)) {
      Diag.log('align', 'jump', {'fit': '$got', 'was': '$before'});
      final un = _unsure[k] ??= [];
      un.add(got);
      if (un.length > 4) un.removeAt(0);
      _measureFailed[k] = DateTime.now().add(const Duration(seconds: 2));
      return null;
    }
    if (got != null && got.clear) {
      take = got;
    } else if (got != null && got.likely) {
      // Unsure alone: taken when it agrees with the measure in force or an earlier unsure one (two
      // wrong places agreeing on speed and place within a second is a long shot).
      final un = _unsure[k] ??= [];
      final peer = [?before, ...un].where(got.agrees).firstOrNull;
      if (peer != null) {
        take = got;
        Diag.log('align', 'agreed', {'a': '$peer', 'b': '$got'});
      } else {
        un.add(got);
        if (un.length > 4) un.removeAt(0);
      }
    }
    if (take == null) {
      // Nothing read (a source's server slow, 20.12: CCDN's pieces didn't come in 45 s) is tried
      // again soon, as an unsure measure is: the room may be out of step meanwhile.
      _measureFailed[k] = DateTime.now().add(got == null || got.likely ? const Duration(seconds: 20) : const Duration(seconds: 40));
      _reportIfStuck();
      return null;
    }
    if (!mounted || ep != episode.id) return null;
    take = take.steadied(_fits[k] ?? const []);
    Diag.log('align', 'taken', {'fit': '$take', 'shift': (take.shiftAt(at) * 10).round() / 10, 'was': before?.toString()});
    _addFit(k, take);
    _addFit(_offKey(to, from), take.inverse);
    _unsure.remove(k);
    // The friend on the other player takes it too (the same pair the other way round).
    if (party.active) {
      _fitSent[k] = DateTime.now();
      _sendFit(from, to, take);
    }
    return take;
  }

  /// Betas in a room send their log every 4 minutes and when the player closes: what a phone did
  /// was otherwise unknown until someone pressed "send a report" (9.12: the Mac waited minutes for
  /// a phone "loading", and why could not be seen).
  DateTime _roomLogSent = DateTime.now();
  void _sendRoomLog(String why) {
    // Betas and test builds (theirs say their build, not "beta").
    if (!WatchParty.appVersion.contains('beta') && kBuild.isEmpty) return;
    _roomLogSent = DateTime.now();
    Diag.log('party', 'log-sent', {'why': why});
    FeedbackSender.send(
      kind: FeedbackKind.bug,
      message: 'Авто: журнал комнаты, $why (${Platform.operatingSystem}, ${_myProv?.title ?? '-'}, ${episode.id})',
      attachDiagnostics: true,
    ).catchError((Object e) => Diag.log('party', 'log-failed', {'error': '$e'}));
  }

  /// No measure taken 6 minutes after the first try in a room: this device's log goes out by itself.
  void _reportIfStuck() {
    final since = _alignSince;
    if (_alignReported || since == null || !party.active) return;
    if (DateTime.now().difference(since) < const Duration(minutes: 6)) return;
    _alignReported = true;
    Diag.log('align', 'stuck', {'since': since.toIso8601String()});
    FeedbackSender.send(
      kind: FeedbackKind.bug,
      message: 'Авто: комната не подогналась за 6 минут (${Platform.operatingSystem})',
      attachDiagnostics: true,
    ).catchError((Object e) => Diag.log('align', 'auto-report-failed', {'error': '$e'}));
  }

  /// After switching players at [at]: once the new one plays, move it to the same scene.
  Future<void> _alignAfterSwitch(Provider from, Duration at) async {
    final to = _myProv;
    if (to == null || to == from || party.active) return;
    final o = current;
    final fit = await _measure(from, to, at.inMilliseconds / 1000);
    if (fit == null || !mounted || current != o) return;
    // It opened at [at] as if the scenes were at the same time and has played on since.
    final pos = player.state.position.inMilliseconds / 1000;
    final off = fit.map(pos) - pos;
    if (off.abs() < 1.0) return;
    player.seek(Duration(milliseconds: (fit.map(pos).clamp(0.0, double.infinity) * 1000).round()));
    _notice('Подогнал под этот плеер: ${off > 0 ? '+' : ''}${off.round()} с');
  }

  // ---- voice: film quieter while someone speaks, pause on long talks
  double _volume = 100;

  /// The film's own volume set in the player (0-100), under the quieting while someone speaks.
  /// During a call the iPhone's buttons set the call's volume, which never goes down to zero: the
  /// film could not be made silent.
  double _filmVolume = 100;
  Timer? _volumeLog;
  void _applyVolume() {
    player.setVolume(_volume * _filmVolume / 100);
    // The microphone's film canceller told at once, not at its next tick (up to 0.2 s later).
    if (FilmTap.shared.running) _tapTick();
  }

  // ---- TV remote (Android): the touch controls have no keys, so OK, the arrows and the media keys
  // drive the player here, and a bar at the bottom shows where it is for a few seconds.

  bool _osd = false;
  Timer? _osdTimer;

  void _showOsd() {
    _osdTimer?.cancel();
    if (!_osd) setState(() => _osd = true);
    _osdTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      // On a Samsung TV the bar stays while the film is paused or a jump goes on.
      if (Tizen.on && (!player.state.playing || _jumpTo != null)) return _showOsd();
      setState(() {
        _osd = false;
        _button = null;
      });
    });
  }

  /// Back with the bar on screen only hides it.
  bool _hideBar() {
    if (!mounted || !_osd) return false;
    _osdTimer?.cancel();
    setState(() {
      _osd = false;
      _button = null;
    });
    return true;
  }

  // ---- The Samsung TV's bar (TvBar): presses of the arrows add up to one jump, made when they
  // stop; Down goes to the buttons.

  Duration? _jumpTo;
  Timer? _jumpTimer;
  int _inARow = 0, _jumpSide = 0;
  DateTime _pressedAt = DateTime(2000);

  /// The button of the bar the remote is on.
  int? _button;

  void _tvJump(int side) {
    final now = DateTime.now(), d = player.state.duration;
    // Still opening: its place isn't reached yet, and a jump counted from 0:00 would lose it.
    if (!started || d <= Duration.zero) return _showOsd();
    _inARow = side == _jumpSide && now.difference(_pressedAt) < const Duration(milliseconds: 600) ? _inARow + 1 : 0;
    _jumpSide = side;
    _pressedAt = now;
    final to = (_jumpTo ?? player.state.position) + Duration(seconds: side * tvStep(_inARow));
    // Not onto the very end: that is the next episode.
    final last = d - const Duration(seconds: 5);
    setState(() => _jumpTo = to < Duration.zero || last < Duration.zero ? Duration.zero : to > last ? last : to);
    _showOsd();
    _jumpTimer?.cancel();
    _jumpTimer = Timer(const Duration(milliseconds: 450), () async {
      final at = _jumpTo;
      if (at == null || !mounted) return;
      await player.seek(at);
      if (mounted && _jumpTo == at) setState(() => _jumpTo = null);
    });
  }

  List<TvBarButton> get _tvButtons => [
        player.state.playing
            ? TvBarButton(CupertinoIcons.pause_fill, 'Пауза', player.pause)
            : TvBarButton(CupertinoIcons.play_fill, 'Смотреть', player.play),
        TvBarButton(CupertinoIcons.gobackward, 'С начала', () => player.seek(Duration.zero)),
        if (index > 0) TvBarButton(CupertinoIcons.backward_end_fill, 'Предыдущая', () => _go(index - 1)),
        if (index + 1 < widget.episodes.length) TvBarButton(CupertinoIcons.forward_end_fill, 'Следующая', () => _go(index + 1)),
        TvBarButton(CupertinoIcons.tv, 'Плеер', () => _tvPick('Плеер', _playerChoices, 'Других плееров нет')),
        TvBarButton(CupertinoIcons.globe, 'Озвучка', () => _tvPick('Озвучка и язык', _voiceChoices, 'У этого плеера одна озвучка')),
        TvBarButton(CupertinoIcons.slider_horizontal_3, 'Качество', () => _tvPick('Качество', _qualityChoices, 'Здесь одно качество')),
        TvBarButton(CupertinoIcons.captions_bubble, 'Субтитры', () => _tvPick('Субтитры', _subtitleChoices, 'Здесь нет субтитров')),
      ];

  void _tvPick(String title, List<TvChoice> choices, String none) =>
      showTvPicker(context, title: title, choices: choices, none: none);

  /// One choice per player; the voice and the quality are kept apart from it.
  List<TvChoice> get _playerChoices => [
        // Those that don't have this film, and ACDN where it can't play, are left out: picking one
        // only stopped the film.
        for (final x in _playerRows)
          if (x == current || !x.source.missing && (x.provider != Provider.alloha || SiteClient.hasHiddenWebView)) (label: _playerLabel(x), on: x == current, pick: () => _choose(x)),
      ];

  /// The languages and voices of the player in use.
  List<TvChoice> get _voiceChoices {
    final o = current;
    if (o == null) return const [];
    final dubs = o.source.dubs;
    if (!o.offline && !o.source.placeholder && dubs.length > 1) {
      final take = switch (o.provider) {
        Provider.alloha => _acdn,
        Provider.collaps => _ccdn,
        Provider.kinoton => (int i) => _kinoton(dub: i),
        _ => null,
      };
      if (take != null) {
        return [for (final (i, d) in dubs.indexed) (label: d.name, on: i == o.dub, pick: () => take(i))];
      }
    }
    final audio = _audioTracks;
    if (audio.length < 2) return const [];
    final sel = player.state.track.audio;
    return [
      for (final (i, t) in audio.indexed)
        // A dub CCDN took away but left in the file under this name.
        if (t.id == sel.id || _audioName(t, i, audio).trim().toLowerCase() != 'delete')
          (
            label: _audioName(t, i, audio),
            on: t.id == sel.id,
            pick: () {
              player.setAudioTrack(t).then((_) => _tellWatching());
              _remember(current?.provider ?? Provider.collaps, _audioName(t, i, audio));
            },
          ),
    ];
  }

  List<TvChoice> get _qualityChoices {
    final o = current;
    if (o == null || o.offline || o.progressive || o.source.placeholder) return const [];
    if (o.provider == Provider.alloha && _acdnHeights.length > 1) {
      return [for (final h in _acdnHeights) (label: '${h}p', on: h == _acdnHeight, pick: () => _acdnQuality(h))];
    }
    if (o.provider == Provider.torrent) {
      final now = _torrent == null ? null : TorrentAuto.qualityOf[_torrent!.hash];
      final qs = TorrentAuto.qualities(widget.media, episode.season);
      if (qs.length > 1) {
        return [for (final q in qs) (label: q >= 2160 ? '4K (${q}p)' : '${q}p', on: q == now, pick: () => _torrentQuality(q))];
      }
    }
    if (o.provider == Provider.kinoton && o.dub < o.source.dubs.length) {
      // From the source itself: the options hold only the picked quality and those below it, and
      // after 480p there was no way back up.
      final all = {for (final v in o.source.dubs[o.dub].variants) v.height}.toList()..sort((a, b) => b.compareTo(a));
      if (all.length < 2) return const [];
      return [for (final h in all) (label: '${h}p', on: h == o.height, pick: () => _kinoton(height: h))];
    }
    final seen = <int>{};
    final links = [
      for (final x in options)
        if (x.provider == o.provider && !x.offline && !x.progressive && !x.source.placeholder && x.height != null && seen.add(x.height!)) x,
    ];
    if (links.length > 1) {
      return [
        for (final x in links)
          (
            label: '${x.height}p',
            on: x.height == o.height,
            pick: () => _choose(x),
          ),
      ];
    }
    final video = [..._videoTracks]..sort((a, b) => (b.h ?? 0).compareTo(a.h ?? 0));
    if (video.length < 2) return const [];
    final sel = player.state.track.video, heights = <int>{};
    return [
      (
        label: 'Авто',
        on: sel.id == 'auto',
        pick: () {
          preferredHeight = null;
          player.setVideoTrack(VideoTrack.auto());
        },
      ),
      for (final t in video)
        if (heights.add(HLS.nominalHeight(t.w ?? 0, t.h ?? 0)))
          (
            label: '${HLS.nominalHeight(t.w ?? 0, t.h ?? 0)}p',
            on: t.id == sel.id,
            pick: () {
              preferredHeight = HLS.nominalHeight(t.w ?? 0, t.h ?? 0);
              player.setVideoTrack(t);
            },
          ),
    ];
  }

  List<TvChoice> get _subtitleChoices {
    final files = _subs;
    if (files.isNotEmpty) {
      return [
        (label: 'Выкл', on: !files.any((x) => x.name == _subsName), pick: () => _showSubs(null)),
        for (final x in files) (label: x.name, on: x.name == _subsName, pick: () => _showSubs(x.name)),
      ];
    }
    final inside = player.state.tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
    if (inside.isEmpty) return const [];
    final sel = player.state.track.subtitle;
    return [
      (label: 'Выкл', on: !inside.any((t) => t.id == sel.id), pick: () => player.setSubtitleTrack(SubtitleTrack.no())),
      for (final (i, t) in inside.indexed)
        (
          label: [t.title, t.language].whereType<String>().where((x) => x.isNotEmpty).join(' · ').ifEmpty('Субтитры ${i + 1}'),
          on: t.id == sel.id,
          pick: () => player.setSubtitleTrack(t),
        ),
    ];
  }

  /// The keys that differ from Android's on a Samsung TV; null: as there.
  KeyEventResult? _tvKey(LogicalKeyboardKey k, bool again) {
    final on = _button, all = _tvButtons;
    final ok = k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter;
    if (k == LogicalKeyboardKey.arrowDown) {
      if (_osd && on == null) setState(() => _button = 0);
      _showOsd();
      return KeyEventResult.handled;
    }
    if (on != null) {
      if (k == LogicalKeyboardKey.arrowUp) {
        setState(() => _button = null);
      } else if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowRight) {
        setState(() => _button = (on + (k == LogicalKeyboardKey.arrowLeft ? -1 : 1)).clamp(0, all.length - 1));
      } else if (ok) {
        if (!again) all[on.clamp(0, all.length - 1)].press();
      } else {
        return null;
      }
      _showOsd();
      return KeyEventResult.handled;
    }
    // Up opens nothing here: it was pressed by accident, and the buttons are under Down.
    if (k == LogicalKeyboardKey.arrowUp) return KeyEventResult.handled;
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.mediaRewind) {
      _tvJump(-1);
    } else if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.mediaFastForward) {
      _tvJump(1);
    } else {
      return null;
    }
    return KeyEventResult.handled;
  }

  Widget _tvBar() => IgnorePointer(
        child: AnimatedOpacity(
          opacity: _osd ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: !_osd
              ? const SizedBox.expand()
              : StreamBuilder<Duration>(
                  stream: player.stream.position,
                  builder: (_, _) {
                    final s = player.state;
                    return TvBar(
                      title: widget.media.title,
                      subtitle: widget.episodes.length > 1 ? episode.longLabel : '',
                      position: s.position,
                      duration: s.duration,
                      buffered: s.buffer,
                      target: _jumpTo,
                      playing: s.playing,
                      buttons: _tvButtons,
                      selected: _button,
                    );
                  },
                ),
        ),
      );

  void _seekBy(int seconds) {
    final d = player.state.duration, p = player.state.position + Duration(seconds: seconds);
    player.seek(p < Duration.zero ? Duration.zero : d > Duration.zero && p > d ? d : p);
    _showOsd();
  }

  KeyEventResult _onRemote(FocusNode node, KeyEvent e) {
    if (!Tizen.remote || e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey, again = e is KeyRepeatEvent;
    if (_rating && _rateKey(k, again)) return KeyEventResult.handled;
    final tv = Tizen.on ? _tvKey(k, again) : null;
    if (tv != null) return tv;
    if (k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.space ||
        k == LogicalKeyboardKey.gameButtonA ||
        k == LogicalKeyboardKey.mediaPlayPause) {
      if (!again) player.playOrPause();
      _showOsd();
    } else if (k == LogicalKeyboardKey.mediaPlay) {
      player.play();
      _showOsd();
    } else if (k == LogicalKeyboardKey.mediaPause || k == LogicalKeyboardKey.mediaStop) {
      player.pause();
      _showOsd();
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      // Held: faster the longer it is held.
      _seekBy(again ? -30 : -10);
    } else if (k == LogicalKeyboardKey.arrowRight) {
      _seekBy(again ? 30 : 10);
    } else if (k == LogicalKeyboardKey.mediaRewind) {
      _seekBy(-30);
    } else if (k == LogicalKeyboardKey.mediaFastForward) {
      _seekBy(30);
    } else if (k == LogicalKeyboardKey.arrowUp || k == LogicalKeyboardKey.contextMenu || k == LogicalKeyboardKey.info) {
      if (!again) _settings();
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _showOsd();
    } else if (k == LogicalKeyboardKey.mediaTrackNext || k == LogicalKeyboardKey.channelUp) {
      if (!again && index + 1 < widget.episodes.length) _go(index + 1);
    } else if (k == LogicalKeyboardKey.mediaTrackPrevious || k == LogicalKeyboardKey.channelDown) {
      if (!again && index > 0) _go(index - 1);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// Title, the time and a line of how far: over the bottom while the remote is used.
  Widget _remoteBar() => IgnorePointer(
        child: AnimatedOpacity(
          opacity: _osd ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(40, 40, 40, 28),
              decoration: const BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Color(0xDD000000)]),
              ),
              child: StreamBuilder<Duration>(
                stream: player.stream.position,
                builder: (context, _) {
                  final p = player.state.position, d = player.state.duration;
                  final playing = player.state.playing;
                  return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(widget.episodes.length > 1 ? '${widget.media.title} · ${episode.longLabel}' : widget.media.title,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 10),
                    Row(children: [
                      Icon(playing ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill, color: Colors.white, size: 22),
                      const SizedBox(width: 12),
                      Text(formatTime(p.inSeconds.toDouble()), style: const TextStyle(color: Colors.white, fontSize: 14)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: d.inMilliseconds > 0 ? (p.inMilliseconds / d.inMilliseconds).clamp(0.0, 1.0) : 0,
                            minHeight: 5,
                            color: AppColors.accent,
                            backgroundColor: Colors.white24,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(formatTime(d.inSeconds.toDouble()), style: const TextStyle(color: Colors.white70, fontSize: 14)),
                    ]),
                    const SizedBox(height: 8),
                    const Text('ОК пауза · ◀ ▶ перемотка · ▲ меню плеера · Назад выход',
                        style: TextStyle(color: Colors.white54, fontSize: 12)),
                  ]);
                },
              ),
            ),
          ),
        ),
      );

  /// The picture with nothing over it (the small windows).
  Widget _plainPicture() =>
      Tizen.on ? FilmView(player) : Video(controller: controller, controls: NoVideoControls);

  // ---- Two fingers: the picture larger or smaller, freely (50% to 300%).
  double _zoom = 1;
  final _fingers = <int, Offset>{};
  double? _pinchFrom, _zoomFrom;

  double _spread() {
    final p = _fingers.values.take(2).toList();
    return (p[0] - p[1]).distance;
  }

  void _pinchDown(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch) return;
    _fingers[e.pointer] = e.position;
    if (_fingers.length == 2) {
      _pinchFrom = _spread();
      _zoomFrom = _zoom;
    }
  }

  void _pinchMove(PointerMoveEvent e) {
    if (!_fingers.containsKey(e.pointer)) return;
    _fingers[e.pointer] = e.position;
    final from = _pinchFrom;
    if (_fingers.length != 2 || from == null || from < 20) return;
    var z = (_zoomFrom! * _spread() / from).clamp(0.5, 3.0);
    // Sticks to 100% near it, so the usual size is easy to come back to.
    if ((z - 1).abs() < 0.04) z = 1;
    if (z != _zoom) setState(() => _zoom = z);
  }

  void _pinchUp(PointerEvent e) {
    if (_fingers.remove(e.pointer) == null) return;
    if (_pinchFrom != null && _fingers.length < 2) {
      _pinchFrom = null;
      _notice('Масштаб ${(_zoom * 100).round()}%');
    }
  }

  // ---- iPhone picture in picture (see Pip).
  /// The small window came up with Apple's player: this one waits silently.
  void _pipStarted() {
    if (!mounted) return;
    _hush(2000);
    player.pause();
  }

  /// Apple's player keeps pace with this one (every few seconds and on every change).
  void _pipFollow() {
    if (!Platform.isIOS || Pip.iosActive.value || !started) return;
    Pip.iosControl(position: player.state.position.inMilliseconds / 1000, playing: player.state.playing);
  }

  bool _reopenAfterPip = false;

  Future<void> _pipEnded(double position, bool playing) async {
    if (!mounted) return;
    _hush(3000);
    final at = Duration(milliseconds: (position * 1000).round());
    if (_reopenAfterPip) {
      _reopenAfterPip = false;
      await _openOption(at: at, quiet: true);
      if (!playing) await player.pause();
      return;
    }
    await player.seek(at);
    if (playing) await player.play();
  }

  void _setFit(VideoFit f) {
    Settings.shared.setVideoFit(f);
    setState(() => _zoom = 1);
    _notice('Картинка: ${f.title}');
  }

  void _volumeSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      builder: (context) => StatefulBuilder(
        builder: (context, set) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Громкость фильма', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              const Text('Голоса в звонке не меняются', style: TextStyle(color: Colors.white54, fontSize: 12)),
              Row(children: [
                IconButton(
                  tooltip: _filmVolume == 0 ? 'Включить звук' : 'Без звука',
                  icon: Icon(_filmVolume == 0 ? CupertinoIcons.speaker_slash_fill : CupertinoIcons.speaker_2_fill, color: Colors.white),
                  onPressed: () {
                    set(() => _filmVolume = _filmVolume == 0 ? 100 : 0);
                    _applyVolume();
                    if (mounted) setState(() {});
                  },
                ),
                Expanded(
                  child: Slider(
                    value: _filmVolume,
                    max: 100,
                    onChanged: (v) {
                      set(() => _filmVolume = v);
                      _applyVolume();
                      if (mounted) setState(() {});
                    },
                  ),
                ),
                SizedBox(width: 40, child: Text('${_filmVolume.round()}', style: const TextStyle(color: Colors.white70))),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
  Timer? _fade, _talkTimer;
  bool _autoPaused = false;
  DateTime _lastTalk = DateTime(2000);

  /// The film out of the microphone while the call is on (see FilmTap): told where the film is
  /// five times a second. Off with noise removal off ("the mic as it is").
  Timer? _tapTimer;

  void _tapTick() {
    final v = Voice.shared;
    if (!mounted || !v.on || !started || Settings.shared.noise == NoiseMode.off) {
      if (FilmTap.shared.running) FilmTap.shared.stop();
      return;
    }
    final s = player.state;
    FilmTap.shared.follow(_tapSource(), s.position.inMilliseconds / 1000, s.rate, s.playing && !s.buffering, s.volume);
  }

  /// What the hidden player reads: the visible one's stream and dub. The torrent beside the player
  /// (its own reading goes on); ACDN only from the pieces the proxy keeps (no new ACDN requests).
  AlignSource? _tapSource() {
    final p = _playingProv, src = _playing;
    if (p == null || src == null) return null;
    final id = player.state.track.audio.id;
    final aid = id == 'auto' || id == 'no' ? null : id;
    if (p == Provider.torrent) {
      final t = _torrent;
      return t == null ? null : AlignSource('${t.url}?side=1', const {}, audio: aid);
    }
    if (p == Provider.alloha) {
      final seen = _acdnSeen;
      return seen == null || seen.$1 != episode.id ? null : AlignSource(seen.$2.url, seen.$2.headers, audio: aid);
    }
    return AlignSource(src.url, src.headers, audio: aid);
  }

  void _onVoice() {
    final v = Voice.shared;
    // This one's own voice ducks the film too: without it the voice gate (vzor_denoise.c) let a voice
    // over the film through only now and then (20.12, c29bac2).
    final can = Settings.shared.duck && v.on;
    if (can && v.anyoneTalking) {
      _duckHold?.cancel();
      _duckHold = null;
      _duckTo(50);
    } else if (can && _fadeTarget < 100) {
      // Quiet for as long as the talk goes on: turned up between phrases, the film was loud again in the
      // first half a second of each, and that is what the others heard under the voice (23.12).
      _duckHold ??= Timer(const Duration(milliseconds: 1800), () {
        _duckHold = null;
        if (mounted && !Voice.shared.anyoneTalking) _duckTo(100);
      });
    } else {
      _duckHold?.cancel();
      _duckHold = null;
      _duckTo(100);
    }
  }

  Timer? _duckHold;

  void _duckTo(double target) {
    if (_fade != null && _fadeTarget == target) return;
    if (_fade == null && _volume == target) return;
    _fadeTarget = target;
    _fade?.cancel();
    // Down quickly so the first words are clear, back up gently.
    final step = target < _volume ? 10.0 : 3.0;
    _fade = Timer.periodic(const Duration(milliseconds: 30), (t) {
      _volume = _volume < target ? (_volume + step).clamp(0, target) : (_volume - step).clamp(target, 100);
      _applyVolume();
      if (_volume == target) {
        t.cancel();
        _fade = null;
      }
    });
  }

  double _fadeTarget = 100;

  void _talkCheck() {
    final v = Voice.shared;
    if (!mounted || !party.active || !started || !v.on) return;
    final now = DateTime.now();
    if (v.anyoneTalking) _lastTalk = now;
    final t = v.longestTalk;
    if (Settings.shared.talkPause &&
        !_autoPaused &&
        t != null &&
        t.length.inSeconds >= Settings.talkPauseSecs &&
        player.state.playing &&
        !_held) {
      _autoPaused = true;
      final mine = t.id == party.me;
      Diag.log('player', 'talk-pause', {'who': mine ? 'me' : (t.id.length > 8 ? t.id.substring(0, 8) : t.id), 'secs': t.length.inSeconds});
      party.publish(_snapshot(playing: false), action: mine ? 'говорит, пауза' : 'поставил паузу: говорит ${v.nameOf(t.id)}');
      player.pause();
      _notice('Пауза, пока говорите. Продолжу, когда все замолчат');
    } else if (_autoPaused &&
        !v.anyoneTalking &&
        now.difference(_lastTalk).inSeconds >= Settings.quietResumeSecs) {
      _autoPaused = false;
      if (!player.state.playing && party.state?.playing == false) {
        party.publish(_snapshot(playing: true), action: 'продолжил: все замолчали');
        player.play();
      }
    }
  }

  void _notice(String text) {
    if (!mounted) return;
    final id = ++_noticeId;
    setState(() => _notices.add((id, text.length > 120 ? '${text.substring(0, 120)}…' : text)));
    Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _notices.removeWhere((n) => n.$1 == id));
    });
  }

  static String _clock(double secs) {
    final t = secs.round();
    final h = t ~/ 3600, m = (t % 3600) ~/ 60, s = t % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  /// Someone else in the room played, paused, seeked or switched episodes.
  void _remote(PartyState s, String who) {
    if (!mounted) return;
    if (s.url != widget.media.url) {
      // Someone switched the film: follow them (a periodic clock tick is not a switch).
      if (who.isEmpty || _switching) return;
      _switching = true;
      Navigator.of(context).pushReplacement(
          MaterialPageRoute(fullscreenDialog: true, builder: (_) => PartyLoader(state: s)));
      return;
    }
    if (!started) {
      _pendingRemote = s;
      return;
    }
    if (s.episode != episode.id) {
      // Just switched here: a state of the episode left (a clock tick, an answer sent before ours
      // came) took the player back. Ours is said again instead, so the others follow; someone
      // switching to a third episode is still followed.
      if (DateTime.now().difference(_myEpisodeAt) < const Duration(seconds: 30) && (who.isEmpty || s.episode == _leftEpisode)) {
        Diag.log('party', 'stale-episode', {'room': s.episode, 'here': episode.id, 'who': who.isEmpty ? 'tick' : 'state'});
        if (DateTime.now().difference(_episodeSaid) > const Duration(seconds: 5)) {
          _episodeSaid = DateTime.now();
          party.publish(_snapshot(), action: 'включил ${episode.longLabel}');
        }
        return;
      }
      final i = widget.episodes.indexWhere((e) => e.id == s.episode);
      if (i >= 0) {
        _hush(4000);
        _go(i, at: Duration(milliseconds: (s.pos * 1000).round()), announce: false);
        _pendingRemote = s;
      }
      return;
    }
    _applyRemote(s, explicit: who.isNotEmpty);
  }

  /// Brings this player to the room's state. The position is moved forward by how long the message
  /// travelled (measured from clock pings), so a paused frame matches exactly and playing ones within
  /// a few hundredths of a second.
  void _applyRemote(PartyState s, {required bool explicit}) {
    // iPhone window: Apple's player plays there and follows the room instead.
    if (Pip.iosActive.value) {
      Pip.iosControl(position: s.pos + s.ran(party.ageOf(s)), playing: s.playing);
      return;
    }
    final here = player.state.position.inMilliseconds / 1000;
    final roomAt = s.pos + s.ran(party.ageOf(s));
    final target = roomAt + _shiftFrom(s.prov, roomAt);
    // The room is before where this player's version begins (the other's intro is longer: its
    // 0:00 is 13 s before ours). A negative position is counted from the end by mpv: jumped to the
    // end, said so to the room, and the others went there too (9.12). Waits at 0:00 instead and
    // starts when the room gets there.
    _startTimer?.cancel();
    if (target < 0) {
      final wait = -target / _baseRate;
      Diag.log('party', 'before-start', {'target': (target * 10).round() / 10, 'playing': s.playing});
      _hush(((wait + 3) * 1000).round());
      if (player.state.playing) player.pause();
      if (here > 0.3) player.seek(Duration.zero);
      if (s.playing && !party.waitingFor.isNotEmpty) {
        _startTimer = Timer(Duration(milliseconds: (wait * 1000).round()), () {
          if (mounted) player.play();
        });
      }
      return;
    }
    final diff = target - here;
    // The room's player may run at another speed (KINOGO 24 frames a second, ACDN and CCDN 25:
    // 4% apart): played at 1.0 here, the gap grew 0.12 s every tick and was caught up in jerks,
    // 1-2 s apart on screen. Played at the measured speed it stays.
    final fitSpeed = _speedFrom(s.prov, roomAt);
    if (fitSpeed != _baseRate) {
      _baseRate = fitSpeed;
      if (!(_rateTimer?.isActive ?? false)) _setRate(_baseRate);
    }
    if (diff.abs() > 0.3 && DateTime.now().difference(_followSaid) > const Duration(seconds: 5)) {
      _followSaid = DateTime.now();
      Diag.log('party', 'follow', {'diff': (diff * 100).round() / 100, 'rate': _baseRate, 'explicit': explicit, 'age': party.ageOf(s)});
    }
    final hold = s.playing && party.waitingFor.isNotEmpty;
    if (hold) _held = true;
    if (!s.playing) _held = false;
    if (explicit && s.playing) _autoPaused = false;
    final want = s.playing && !hold;
    if (want != player.state.playing) want ? player.play() : player.pause();
    // Another player and no fit for it here yet: its clock is not this one's. Only what someone
    // did (a pause, a jump) is followed; keeping up is left to whoever knows the fit, or both
    // chase each other.
    if (!explicit && !_canMap(s.prov)) return;
    if (!s.playing) {
      // Paused: the same frame as the one who paused.
      if (diff.abs() > 0.04) {
        _hush(4000);
        player.seek(Duration(milliseconds: (target * 1000).round()));
      }
    } else if (hold || _catchingUp) {
      // The room waits for someone (maybe this one, loading after a jump): no jumps ahead now.
      // Jumping again while the last one still loaded kept this one loading and the room waiting
      // for it, the leader paused: ACDN stood a minute at 400 s (9.12).
      if (explicit && !_catchingUp && diff.abs() > 0.35) {
        _hush(4000);
        player.seek(Duration(milliseconds: (target * 1000).round()));
      }
    } else if (diff.abs() > (explicit ? 0.35 : 1.0) &&
        (explicit || DateTime.now().difference(_resyncAt) > const Duration(seconds: 20) || diff.abs() > 6)) {
      // Everyone stops, this one jumps to the very spot, all go on together when it has loaded.
      // Aimed ahead by a guessed load time instead, the room going on or waiting by turns, it
      // landed 1 to 5 s off (9.12). Not said to the room as a jump of this one's own (the other
      // then jumped after it, back and forth, 9.12). At most every 20 s, the rest by speed below.
      _resync(target, diff);
    } else if (diff.abs() > 0.1) {
      // Small drift: catch up by playing a touch faster or slower instead of a jumpy seek.
      final speed = (diff.abs() * 0.5).clamp(0.03, diff.abs() > 1 ? 0.25 : 0.15);
      _rateTimer?.cancel();
      _setRate(_baseRate * (1 + (diff > 0 ? speed : -speed)));
      _rateTimer = Timer(Duration(milliseconds: (diff.abs() / speed * 1000).round().clamp(200, 8000)), () => _setRate(_baseRate));
    }
  }

  /// A speed near the usual one is played as it is, without mpv keeping the pitch: for that mpv cuts
  /// the sound into pieces at the usual speed and jumps between them, and the film removal, which
  /// reads the film evenly, took 0.3 dB out of the microphone instead of 4-12 (23.12: ACDN at 0.999
  /// to match CCDN). A tenth of a percent can't be heard; the 4% between KINOGO and the others
  /// makes the pitch the same as at the friend's.
  void _setRate(double rate) {
    final p = player.platform;
    if (p is NativePlayer) {
      final keep = (rate - 1).abs() > 0.05;
      if (keep != _keepsPitch) {
        _keepsPitch = keep;
        unawaited(p.setProperty('audio-pitch-correction', keep ? 'yes' : 'no'));
      }
    }
    unawaited(player.setRate(rate));
  }

  /// mpv's own default is to keep the pitch.
  bool _keepsPitch = true;

  /// The speed this player keeps while following the room (see [_applyRemote]).
  double _baseRate = 1.0;
  /// Starts this player when the room reaches where its version begins (see [_applyRemote]).
  Timer? _startTimer;
  /// When the last catch-up jump was (see [_resync]).
  /// Since when this player plays on without a jump (see [_shiftFrom]).
  DateTime _steadySince = DateTime.now();
  DateTime? _seekedAt;
  bool _seekWasLoading = false;

  /// A catch-up jump still loading (up to 10 s).
  bool get _catchingUp => _seekedAt != null && DateTime.now().difference(_seekedAt!) < const Duration(seconds: 10);

  DateTime _resyncAt = DateTime(2000);
  Timer? _resyncTimer;

  /// The room on hold (this one "loading" at once, not after the usual grace) while this player
  /// jumps to [target]; released as soon as it plays there (see [_applyRemote]).
  void _resync(double target, double diff) {
    final t0 = DateTime.now();
    _resyncAt = t0;
    _hush(4000);
    party.setLoading(true);
    player.seek(Duration(milliseconds: (target * 1000).round()));
    _seekedAt = t0;
    _seekWasLoading = false;
    Diag.log('party', 'resync', {'diff': (diff * 100).round() / 100, 'to': (target * 10).round() / 10});
    _resyncTimer?.cancel();
    _resyncTimer = Timer.periodic(const Duration(milliseconds: 250), (t) {
      final ms = DateTime.now().difference(t0).inMilliseconds;
      final ahead = player.state.position.inMilliseconds / 1000 - target;
      if (!mounted) return t.cancel();
      // Loaded there: it had to load and is done, or it plays on from there already (the position
      // says the target at once, before loading begins). Or given up after 20 s: then the usual
      // loading report goes on.
      final loaded = !buffering && ahead > -0.5 && ahead < 3 && ((_seekWasLoading && ms > 300) || ahead > 0.15);
      if (loaded || ms > 20000) {
        t.cancel();
        Diag.log('party', 'resync-done', {'took': ms / 1000, 'buffering': buffering});
        _reportLoading();
      }
    });
  }

  /// After a catch-up jump: how long it loaded (logged).
  void _seekLoaded(bool buffering) {
    final at = _seekedAt;
    if (at == null) return;
    if (buffering) {
      _seekWasLoading = true;
      return;
    }
    final took = DateTime.now().difference(at).inMilliseconds / 1000;
    if (took > 10) {
      _seekedAt = null;
      return;
    }
    if (!_seekWasLoading && took < 0.3) return; // the jump not begun yet
    _seekedAt = null;
    Diag.log('party', 'catch-up-loaded', {'took': took});
  }
  DateTime _followSaid = DateTime(2000);

  /// How fast the room's player [fromName]'s scenes go by here: the measured speed of the pair.
  double _speedFrom(String? fromName, double at) {
    final from = Provider.values.where((p) => p.name == fromName).firstOrNull, me = _myProv;
    if (from == null || me == null || from == me) return 1.0;
    final sp = _fitAt(_offKey(from, me), at)?.speed ?? 1.0;
    return sp > 0.9 && sp < 1.1 ? sp : 1.0;
  }

  // ---- download the episode being watched, then play it from the device
  bool _swapWhenPaused = false;

  DownloadItem? get _dl => DownloadCenter.shared.item(widget.media.url, episode.id);

  void _download() {
    final o = current;
    if (o == null || o.offline) return;
    final s = o.source;
    // What plays now, in every player: the button took CCDN's first voice whatever was heard.
    final audio = _audioTracks;
    final at = audio.indexWhere((t) => t.id == player.state.track.audio.id);
    final dub = s.dubs.isNotEmpty
        ? s.dubs[o.dub.clamp(0, s.dubs.length - 1)].name
        : o.provider != Provider.collaps || s.audioNames.isEmpty
            ? null
            : audio.length == s.audioNames.length
                ? _audioName(audio[at < 0 ? 0 : at], at < 0 ? 0 : at, audio)
                : s.audioNames.first;
    final playing = HLS.nominalHeight(player.state.width ?? 0, player.state.height ?? 0);
    final height = switch (o.provider) {
      Provider.alloha => _acdnHeight,
      Provider.torrent => _torrent == null ? _torrentQ : TorrentAuto.qualityOf[_torrent!.hash] ?? _torrentQ,
      Provider.collaps => o.height ?? ((player.state.width ?? 0) > 0 ? playing : null),
      _ => o.height,
    };
    DownloadCenter.shared.enqueue(widget.media, [episode], provider: o.provider, dubName: dub, height: height);
    _notice('Серия скачивается');
  }

  /// The episode finished downloading: switch to the file (now if paused, else at the next pause, so
  /// nobody in the room waits mid-scene).
  void _onDownloads() {
    if (!mounted) return;
    setState(() {});
    _toProgressive();
    final o = current;
    if (o == null || o.offline || DownloadCenter.shared.localFile(widget.media.url, episode.id) == null) return;
    if (!started || !player.state.playing) {
      _toLocal();
    } else if (!_swapWhenPaused) {
      _swapWhenPaused = true;
      _notice('Серия скачана: с ближайшей паузы видео пойдёт с устройства');
    }
  }

  /// The episode being watched started downloading the same file that plays: go on from the device
  /// right away (the downloaded part from disk, the rest from the internet), same place.
  void _toProgressive() {
    final o = current, d = _dl;
    if (o == null || o.offline || o.progressive || d == null || d.state == DownloadState.done) return;
    if (d.provider != o.provider) return;
    if (o.provider == Provider.kinoton) {
      final ds = o.source.dubs;
      final dub = ds.isEmpty ? null : ds[o.dub.clamp(0, ds.length - 1)].name;
      if (dub != d.dubName || o.height != d.height) return;
    }
    final fresh = _optionsFor(episode);
    final i = fresh.indexWhere((x) => x.progressive);
    if (i < 0) return;
    final at = _here;
    options = fresh;
    optionIndex = i;
    Diag.log('player', 'progressive', {'at': at.inSeconds});
    _notice('Серия скачивается: видео идёт с устройства, дальше из интернета');
    _openOption(at: at > Duration.zero ? at : null);
  }

  void _toLocal() {
    _swapWhenPaused = false;
    final at = _here;
    final fresh = _optionsFor(episode);
    if (fresh.isEmpty || !fresh.first.offline) return;
    options = fresh;
    optionIndex = 0;
    _openOption(at: at > Duration.zero ? at : null);
  }

  /// A source that failed at first just arrived: put it in the menu, keep playing what plays.
  void _lateSources() {
    if (!mounted) return;
    final cur = current;
    final fresh = _optionsFor(episode);
    final i = cur == null ? -1 : fresh.indexWhere((o) => o.url == cur.url);
    if (i < 0) return;
    setState(() {
      if (_inPlayer == cur) _inPlayer = fresh[i];
      options = fresh;
      optionIndex = i;
    });
  }

  void _initParty() {
    StreamResolver.late.addListener(_lateSources);
    VeonClient.probed.addListener(_lateSources);
    DownloadCenter.shared.addListener(_onDownloads);
    subs.add(player.stream.playing.listen((playing) {
      if (!playing && _swapWhenPaused && started) _toLocal();
    }));
    // Video sound starting takes the microphone away on iPhone; voice reconnects.
    subs.add(player.stream.audioParams.listen((_) => Voice.shared.recoverSoon()));
    Voice.shared.addListener(_onVoice);
    _talkTimer = Timer.periodic(const Duration(milliseconds: 250), (_) => _talkCheck());
    // Paused while loading (the room held this one for a friend loading too), the player never
    // says the load ended: both copies waited for each other for good (400 s, 9.12). Enough held
    // ahead is taken for loaded.
    _loadedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!buffering || player.state.playing) return;
      final ahead = player.state.buffer - player.state.position;
      if (ahead < const Duration(seconds: 3)) return;
      Diag.log('party', 'loaded-paused', {'ahead': ahead.inMilliseconds / 1000});
      buffering = false;
      _reportLoading();
      _seekedAt = null; // the time held is no load time for the next jump's lead
    });
    party.onRemote = _remote;
    party.onNotice = _notice;
    party.onAlign = _onAlign;
    party.addListener(_onParty);
    subs.add(player.stream.buffering.listen((b) {
      // The flag first: read before the other listener set it, the end of a load was told to the
      // room as still loading, and both copies waited for each other (a minute at 400 s, 9.12).
      buffering = b;
      _reportLoading();
      _seekLoaded(b);
    }));
    _reportLoading();
    subs.add(player.stream.playing.listen((playing) {
      // Android: leaving the app while it plays keeps the picture in a small window.
      final w = player.state.width ?? 0, h = player.state.height ?? 0;
      Pip.allow(playing, aspect: w > 0 && h > 0 ? (w / h).clamp(0.42, 2.39) : 16 / 9);
      _pipFollow();
      // Paused for Apple's player in the iPhone window: not a pause for the room.
      if (!party.active || !started || _quiet || _held || Pip.iosActive.value) return;
      // The room is already there: this change came from the room itself, nothing to tell.
      final s = party.state;
      if (s != null && s.url == widget.media.url && s.episode == episode.id && s.playing == playing) return;
      _autoPaused = false;
      _publish(playing ? 'продолжил' : 'поставил на паузу');
    }));
    _tickTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _pipFollow();
      if (party.active && started && party.leader && !_quiet && !Pip.iosActive.value) party.tick(_snapshot());
      if (party.active && DateTime.now().difference(_roomLogSent) > const Duration(minutes: 4)) _sendRoomLog('4 минуты');
      // Leading or out of the room: no one to keep pace with.
      if ((!party.active || party.leader) && _baseRate != 1.0) {
        _baseRate = 1.0;
        _rateTimer?.cancel();
        _setRate(1.0);
      }
    });
    final s = party.state;
    if (party.active && widget.party == null && s != null && s.url != widget.media.url) {
      // Opened a different film while in a room: the room follows.
      _hush(0);
      Timer(const Duration(seconds: 1), () => party.publish(_snapshot(), action: 'включил «${widget.media.title}»'));
    }
  }

  int _acdnTicks = 0;

  Future<void> _acdnWatch() async {
    if (!mounted || current?.provider != Provider.alloha || (current?.offline ?? true)) return;
    // Still starting: the quality is lowered as soon as the line is known to be too slow for it.
    if (!started) return _acdnLower();
    if (++_acdnTicks % 6 == 0) await _acdnState();
  }

  /// ACDN: where the player is and what it holds (every 3 s), to see where it stands still.
  Future<void> _acdnState() async {
    if (!mounted || !started || current?.provider != Provider.alloha) return;
    final keys = ['time-pos', 'demuxer-cache-time', 'paused-for-cache', 'core-idle', 'seeking', 'duration'];
    final m = <String, Object?>{};
    for (final k in keys) {
      m[k] = await _prop(k);
    }
    final rate = AllohaClient.meter.rate(), piece = AllohaClient.meter.piece;
    Diag.log('player', 'acdn-state', {...m, 'rate': rate?.round(), 'piece': piece?.round()});
    // Stands still for want of film though it comes: the quality is more than the line gives.
    final waits = player.state.playing && (m['paused-for-cache'] == 'yes' || m['seeking'] == 'yes');
    _acdnWaits = waits ? _acdnWaits + 1 : 0;
    if (_acdnWaits >= 2) _acdnLower();
  }

  /// ACDN: another, lower quality when the line does not keep up with the playing one.
  void _acdnLower() {
    final rate = AllohaClient.meter.rate(), piece = AllohaClient.meter.piece, now = _acdnHeight;
    if (_acdnPicked || now == null || rate == null || piece == null || rate > piece / 4 * 1.2) return;
    final h = LineMeter.fitting(_acdnHeights, now, piece / 4, rate);
    if (h == null || !mounted) return;
    _acdnWaits = 0;
    _acdnHeight = h;
    _acdnFits = (h, DateTime.now());
    _ccdnFits = ((rate * 8 * .75).round(), DateTime.now());
    Diag.log('player', 'acdn-lower', {'from': now, 'to': h, 'rate': rate.round(), 'piece': piece.round()});
    _notice('Интернет сейчас ${(rate * 8 / 1e6).toStringAsFixed(1).replaceFirst('.', ',')} Мбит/с, ${now}p не успевает: включаю ${h}p');
    final at = _placeNow > player.state.position ? _placeNow : player.state.position;
    // The old stream is let go of first: its refused pieces read as "the player doesn't answer".
    _inPlayer = null;
    unawaited(_openOption(at: at > Duration.zero ? at : null, quiet: true));
    unawaited(player.stop());
    AllohaClient.drop();
    setState(() => status = 'Включаю ${h}p…');
  }

  /// CCDN's limit for a slow line ([MediaProxy.cap]): kept for the players of this run for a while.
  static (int, DateTime)? _ccdnFits;

  /// Bits a second the line was found to carry lately, when it was too slow for a film.
  static int? get _slowLine {
    final f = _ccdnFits;
    return f != null && DateTime.now().difference(f.$2) < const Duration(minutes: 15) ? f.$1 : null;
  }
  int _ccdnTicks = 0, _ccdnWaits = 0;
  final _ccdnGot = <int>[];

  /// CCDN on a line slower than its film: a lighter picture instead of standing still. Looked at
  /// every 3 s; the speed is known only while the player waits for the film (else it reads as
  /// slowly as it plays).
  Future<void> _ccdnWatch() async {
    final o = current;
    final kinogo = o?.provider == Provider.kinoton;
    if (kinogo && _kinotonPicked) return;
    // KINOGO's file is read a while before the player gets it.
    if (!mounted || o == null || !(kinogo || o.provider == Provider.collaps) || o.offline || o.progressive || _inPlayer != o && !(kinogo && _opening)) {
      _ccdnGot.clear();
      _ccdnWaits = 0;
      return;
    }
    if (++_ccdnTicks % 6 != 0) return;
    _ccdnGot.add(MediaProxy.shared.received + KinotonLine.shared.received);
    if (_ccdnGot.length > 4) _ccdnGot.removeAt(0);
    final waits = !started || player.state.playing && (await _prop('paused-for-cache') == 'yes' || await _prop('seeking') == 'yes');
    if (!mounted || current != o) return;
    _ccdnWaits = waits ? _ccdnWaits + 1 : 0;
    if (_ccdnWaits < 4 || _ccdnGot.length < 4 || _ccdnGot.last - _ccdnGot.first < 300000 || !kinogo && MediaProxy.shared.lightest) return;
    // The best of the last 3 s stretches: between them it waits for answers.
    final rate = [for (var i = 1; i < _ccdnGot.length; i++) (_ccdnGot[i] - _ccdnGot[i - 1]) / 3].reduce((a, b) => a > b ? a : b);
    final cap = (rate * 8 * .75).round(), old = MediaProxy.shared.cap;
    // Hardly anything comes: that is no slow line but a silent server. Or fast enough for 1080p.
    if (rate < 10000 || rate > 700000 || old != null && cap > old * .85) return;
    // The line carries this quality: it only starts slowly, and opened again it would start over.
    if (!kinogo && cap >= MediaProxy.shared.heaviest) return;
    if (kinogo && (o.source.dubs.isEmpty ||
        (KinotonLine.fitting(o.source.dubs[o.dub.clamp(0, o.source.dubs.length - 1)].variants, cap)?.height ?? 1 << 20) >= (o.height ?? 0))) {
      return;
    }
    _ccdnWaits = 0;
    _ccdnGot.clear();
    if (kinogo) {
      // A lighter one only from a server that answers; else this one goes on.
      final ok = await _kinotonProbe(o, () => current != o);
      if (!mounted || current != o || !ok.any((h) => h < (o.height ?? 0))) return;
    }
    _ccdnFits = (cap, DateTime.now());
    Diag.log('player', 'line-cap', {'rate': rate.round(), 'cap': cap, 'was': old, 'started': started});
    final at = _placeNow > player.state.position ? _placeNow : player.state.position;
    unawaited(_openOption(at: at > Duration.zero ? at : null, quiet: true, lighter: true));
    _notice('Интернет сейчас ${(rate * 8 / 1e6).toStringAsFixed(1).replaceFirst('.', ',')} Мбит/с: включаю ${o.provider.title} в качестве полегче');
    setState(() => status = 'Включаю качество полегче…');
  }

  /// Seeks show up as a jump in position much bigger than the time that passed.
  void _watchSeek(Duration p) {
    final now = DateTime.now();
    final jump = (p - _lastPos).inMilliseconds.abs() - now.difference(_lastPosAt).inMilliseconds;
    if (jump > 2500 || _playedFrom == null) {
      _playedFrom = p.inMilliseconds / 1000;
      _steadySince = now;
    }
    _lastPos = p;
    _lastPosAt = now;
    final room = _roomPos();
    final fromRoom = room != null && (p.inMilliseconds / 1000 - room).abs() < 1.5;
    if (jump > 2500 && party.active && started && !_quiet && !fromRoom) {
      _publish('перемотал на ${_clock(p.inMilliseconds / 1000)}');
    }
  }
  _Option? get current => optionIndex >= 0 && optionIndex < options.length ? options[optionIndex] : null;

  @override
  void initState() {
    super.initState();
    Diag.log('player', 'screen', {'media': widget.media.title, 'room': widget.party != null});
    _latest = this;
    if (Tizen.on) PlayerHost.backTaken = _hideBar;
    FloatWindow.onToggle = () {
      final v = _latest == this ? _video.currentState : null;
      if (v == null) return FloatWindow.switchFull();
      // Whole screen since before the film: nothing for the player to leave, only the window.
      FloatWindow.whole.value > 0 && !v.isFullscreen() ? FloatWindow.leaveFull() : v.toggleFullscreen();
    };
    _tapTimer = Timer.periodic(const Duration(milliseconds: 200), (_) => _tapTick());
    if (AutoTest.on) {
      PlayerScreen._test = this;
      if (!AutoTest.voice) _filmVolume = 0; // two copies side by side: silent
      _applyVolume();
    }
    final saved = Settings.shared.choiceFor(widget.media.url);
    if (saved != null) {
      preferred = saved.provider ?? preferred;
      savedDub = saved.dub;
    }
    if (AutoTest.provider != null) preferred = AutoTest.provider;
    // Streams with several voices in one file (CCDN): switch to the remembered one when it shows up.
    subs.add(player.stream.tracks.listen((_) {
      final want = savedDub;
      // None chosen: the dub heard in the player before this one.
      final heard = want == null && current?.provider == Provider.collaps ? _heardDub : null;
      if ((want == null && heard == null) || current?.provider == Provider.kinoton || current?.provider == Provider.alloha) return;
      final audio = _audioTracks;
      final sel = player.state.track.audio;
      for (var i = 0; i < audio.length; i++) {
        final name = _audioName(audio[i], i, audio);
        if (want != null ? name == want : _dubKey(name) == heard) {
          if (audio[i].id != sel.id) player.setAudioTrack(audio[i]);
          return;
        }
      }
    }));
    // Rotation and the system bars are set by PlayerHost: full screen or the small window.
    _configureMpv();
    subs.add(player.stream.log.listen((l) {
      // No GL context for the picture (a TV box's or an emulator's graphics): sound went on over a
      // black screen. Once: the decoder's own output from now on, and the player opened again.
      if (Platform.isAndroid && !Settings.shared.plainVideo && !_voSwitched &&
          l.text.contains('initializing the selected video_out')) {
        _voSwitched = true;
        Settings.shared.setPlainVideo(true);
        Diag.log('player', 'vo-fallback', {'to': 'mediacodec_embed'});
        final again = widget;
        Future.delayed(const Duration(milliseconds: 300), () => PlayerHost.open(again));
      }
      if (l.text.contains('failed too many times, skipping')) _onPieceSkipped();
      if (l.text.contains('failed to load segment') || l.text.contains('Failed to open')) _brokeAt = DateTime.now();
      if (_mpvLogLeft <= 0) return;
      _mpvLogLeft--;
      Diag.log('mpv', l.level, {'prefix': l.prefix, 'text': l.text.trim()});
    }));
    // The volume once it settles, to tell a turned down film from a silent stream.
    subs.add(player.stream.volume.listen((v) {
      _volumeLog?.cancel();
      _volumeLog = Timer(const Duration(milliseconds: 700),
          () => Diag.log('player', 'volume', {'now': v.round(), 'film': _filmVolume.round(), 'duck': _volume.round()}));
    }));
    subs.add(player.stream.error.listen((e) {
      if (e.contains('Failed to open')) _brokeAt = DateTime.now();
      if (_inPlayer != current) {
        Diag.log('player', 'error-stale', {'from': _inPlayer?.label, 'error': e});
        return;
      }
      Diag.log('player', 'error', {'provider': current?.provider.name, 'error': e, 'started': started});
      if (!started) {
        _fallback('Источник не отвечает');
      } else {
        // Only a dropped connection may pass by itself (the player connects again). A piece
        // refused ("Failed to open", ACDN's 403) is gone: waited for, the film ran out of what it
        // held, took the hole for the end and the player closed (9.12, twice in 5 minutes).
        _recover(soft: !'$e'.contains('Failed to open') && RegExp(r'ffurl_read|tls|reconnect|Input/output').hasMatch('$e'));
      }
    }));
    subs.add(player.stream.position.listen((p) {
      if (_opening) return;
      if (p > Duration.zero) _placeNow = p;
      final step = p - _prevPos;
      _prevPos = p;
      if (step.abs() < const Duration(seconds: 2) && DateTime.now().difference(_brokeAt) > const Duration(seconds: 3)) _steadyPos = p;
      _watchSeek(p);
      _skipInsert(p);
      _offerRating(p);
      if (!started && p > Duration.zero) {
        started = true;
        final now = current;
        if (now != null && !now.offline && !now.progressive) {
          _down.remove(now.provider);
          if (now.provider != Provider.torrent) _worked = now.provider;
        }
        _hush(2000);
        _reportLoading();
        final pending = _pendingRemote ?? widget.party;
        _pendingRemote = null;
        if (pending != null && party.active && pending.episode == episode.id) {
          Timer(const Duration(milliseconds: 300), () => _applyRemote(party.state?.url == widget.media.url ? party.state! : pending, explicit: true));
        }
        startTimer?.cancel();
        Diag.log('player', 'playing', {'provider': current?.provider.name, 'label': current?.label, 'pos': p.inSeconds});
        // Releases with subtitles had them on by themselves, with no way to turn them off: off
        // until chosen in the settings.
        if (current?.provider == Provider.torrent) player.setSubtitleTrack(SubtitleTrack.no());
        _videoAsPicked();
        if (_subsName != null) unawaited(_showSubs(_subsName, quiet: true));
        Timer(const Duration(seconds: 3), () {
          if (!mounted) return;
          _tellWatching();
          _noteDub();
          final tr = _audioTracks;
          Diag.log('player', 'dubs', {
            for (final src in episode.sources)
              src.provider.name: src.dubs.isNotEmpty ? [for (final d in src.dubs) d.name] : src.audioNames,
            'track': player.state.track.audio.id,
            'tracks': [for (final (i, t) in tr.indexed) '${t.id}:${_audioName(t, i, tr)}'],
            'dub': current?.dub,
          });
        });
        _drops = 0;
        _decoderDrops = 0;
        Timer(const Duration(seconds: 2), _logVideo);
        _shown.value++;
        final mine = _myProv;
        if (mine != null && !widget.media.url.startsWith('file:')) Settings.shared.setLastPlayed(widget.media.url, mine);
        final sw = _switchFrom;
        _switchFrom = null;
        if (sw != null && mine != null && sw.$1 != mine) _alignAfterSwitch(sw.$1, sw.$2);
        if (mounted) setState(() => status = null);
      }
    }));
    subs.add(player.stream.buffering.listen((b) {
      if (mounted && b != buffering) setState(() => buffering = b);
    }));
    subs.add(player.stream.completed.listen((done) {
      if (done && started) _ended();
    }));
    subs.add(player.stream.tracks.listen((_) {
      if (mounted) setState(() {});
    }));
    saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _save());
    _framesTimer = Timer.periodic(const Duration(seconds: 15), (_) => _checkFrames());
    _acdnTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      _acdnWatch();
      _ccdnWatch();
    });
    _initParty();
    Pip.onIosEnded = _pipEnded;
    Pip.onIosStarted = _pipStarted;
    final p = widget.party;
    _openEpisode(at: p == null ? null : Duration(milliseconds: (_roomStart(p) * 1000).round()));
  }

  @override
  void dispose() {
    _osdTimer?.cancel();
    _jumpTimer?.cancel();
    // Another film may have its own by now.
    if (PlayerHost.backTaken == _hideBar) PlayerHost.backTaken = null;
    _fileBars?.dispose();
    _osdTimer?.cancel();
    Pip.allow(false);
    Pip.onIosEnded = null;
    Pip.onIosStarted = null;
    Pip.disarmIos();
    _closeTorrent();
    if (party.active) _sendRoomLog('плеер закрыт');
    _save(force: true);
    _volumeLog?.cancel();
    _shown.dispose();
    startTimer?.cancel();
    saveTimer?.cancel();
    _framesTimer?.cancel();
    _acdnTimer?.cancel();
    _recoverTimer?.cancel();
    _tickTimer?.cancel();
    _rateTimer?.cancel();
    _fade?.cancel();
    _tapTimer?.cancel();
    FilmTap.shared.stop();
    _talkTimer?.cancel();
    _loadedTimer?.cancel();
    _startTimer?.cancel();
    _resyncTimer?.cancel();
    _endTimer?.cancel();
    _rateDone?.cancel();
    Voice.shared.removeListener(_onVoice);
    _duckHold?.cancel();
    StreamResolver.late.removeListener(_lateSources);
    VeonClient.probed.removeListener(_lateSources);
    DownloadCenter.shared.removeListener(_onDownloads);
    if (party.onRemote == _remote) party.onRemote = null;
    party.removeListener(_onParty);
    _loadTimer?.cancel();
    party.setLoading(false);
    if (party.active && !_switching) party.send('closed', {});
    if (party.onNotice == _notice) party.onNotice = null;
    if (party.onAlign == _onAlign) party.onAlign = null;
    for (final s in subs) {
      s.cancel();
    }
    _leaveAcdn();
    if (Platform.isMacOS) Recognizer.shared.stop();
    // Not when another player has opened in this one's place already.
    if (_latest == this) {
      _latest = null;
      MediaProxy.shared.newTurn();
      TorrentAuto.comeBack();
    }
    player.dispose();
    super.dispose();
  }

  int _recoveries = 0;
  Timer? _recoverTimer;

  /// Network hiccups: let ffmpeg reconnect by itself instead of failing the stream.
  Future<void> _configureMpv() async {
    final p = player.platform;
    if (p is! NativePlayer) return;
    try {
      await p.setProperty('network-timeout', '25');
      await p.setProperty('stream-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5,rw_timeout=20000000');
      // CCDN's playlists list copies on a second server; ffmpeg's HLS reuses one connection and
      // fails on the other host ("Cannot reuse HTTP connection for different host").
      // prefer_x_start: a playlist's #EXT-X-START is where to begin (ACDN mid-episode, see MediaProxy.wrap).
      await p.setProperty('demuxer-lavf-o', 'http_persistent=0,prefer_x_start=1');
      await p.setProperty('demuxer-max-bytes', '${96 << 20}');
      await p.setProperty('cache', 'yes');
      await p.setProperty('cache-secs', '120');
      if (Platform.isLinux) {
        // Linux computers are often weak laptops on built-in graphics, and the picture goes to the
        // screen through Flutter. mpv's default sharp scaling (lanczos, linear light, dither) cost
        // enough there to drop frames; the simple scaling looks almost the same.
        for (final (k, v) in const [
          ('scale', 'bilinear'),
          ('dscale', 'bilinear'),
          ('cscale', 'bilinear'),
          ('dither', 'no'),
          ('correct-downscaling', 'no'),
          ('linear-downscaling', 'no'),
          ('sigmoid-upscaling', 'no'),
          ('deband', 'no'),
          ('hdr-compute-peak', 'no'),
          // When the picture is drawn without the graphics card, the fastest software scaling.
          ('sws-scaler', 'fast-bilinear'),
        ]) {
          await p.setProperty(k, v);
        }
      }
    } catch (e) {
      Diag.log('player', 'mpv-options-failed', {'error': '$e'});
    }
  }

  Future<String?> _prop(String name) async {
    final p = player.platform;
    if (p is! NativePlayer) return null;
    try {
      final v = await p.getProperty(name);
      return v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  /// What the picture is: codec, size, and whether the graphics card decodes it (for lag reports).
  Future<void> _logVideo() async {
    if (!mounted) return;
    Diag.log('player', 'video', {
      'codec': await _prop('video-format'),
      'w': await _prop('width'),
      'h': await _prop('height'),
      'fps': await _prop('container-fps'),
      'duration': await _prop('duration'),
      'hwdec': await _prop('hwdec-current'),
      'vo': await _prop('current-vo'),
      'light': _lightDecoding,
    });
  }

  /// Frames dropped in the last 15 s. When the decoder can't keep up on Linux, it is made lighter:
  /// no loop filter (a little blockier in dark scenes, much less work) and fast decoding.
  Future<void> _checkFrames() async {
    if (!mounted || !started || !player.state.playing) return;
    final drops = int.tryParse(await _prop('frame-drop-count') ?? '') ?? 0;
    final decoder = int.tryParse(await _prop('decoder-frame-drop-count') ?? '') ?? 0;
    // A new file starts its counts over.
    final dv = drops >= _drops ? drops - _drops : drops;
    final dd = decoder >= _decoderDrops ? decoder - _decoderDrops : decoder;
    _drops = drops;
    _decoderDrops = decoder;
    if (dv + dd == 0) return;
    Diag.log('player', 'frames', {
      'label': current?.label,
      'dropped': dv,
      'decoder': dd,
      'delayed': await _prop('vo-delayed-frame-count'),
      'fps': await _prop('estimated-display-fps'),
      'hwdec': await _prop('hwdec-current'),
      'cache': await _prop('demuxer-cache-duration'),
    });
    final p = player.platform;
    if (Platform.isLinux && !_lightDecoding && dd + dv > 30 && p is NativePlayer) {
      _lightDecoding = true;
      Glow.tooSlow.value = true;
      try {
        await p.setProperty('vd-lavc-skiploopfilter', 'all');
        await p.setProperty('vd-lavc-fast', 'yes');
        await p.setProperty('framedrop', 'decoder+vo');
        // The decoder takes its options when it starts: start it again (a short blink).
        await p.command(['video-reload']);
      } catch (_) {}
      Diag.log('player', 'light-decoding', {'dropped': dv, 'decoder': dd});
    }
  }

  /// The marked piece (opening titles, recap) playing now, for the "skip" button; null when none.
  (int, int)? _intro;

  /// The film's end credits: a card to mark it, once, for a film not marked yet. Not over a
  /// "to be continued" of a series, only films. [_ratePick]: the stars chosen with the remote.
  bool _rating = false, _rateClosed = false;
  int _ratePick = 0;
  Timer? _rateDone;

  void _offerRating(Duration p) {
    if (!started || !episode.isMovie || _rateClosed || widget.media.url.startsWith('file:')) return;
    final d = player.state.duration;
    if (d < const Duration(minutes: 5)) return;
    // Where the stream marks its end credits, else about where they begin.
    final marked = current?.provider == Provider.alloha ? _skips.where((s) => s.$2 >= d.inSeconds - 2 && s.$1 > d.inSeconds * .8).firstOrNull : null;
    final from = marked?.$1 ?? (d.inSeconds * .96).round();
    final now = p.inSeconds >= from && (_rating || Library.shared.stars(widget.media.url) == 0);
    if (now == _rating) return;
    if (!now) {
      // Gone back from the credits: the film goes on, nothing waits for the mark.
      _heldEnd = false;
      _rateDone?.cancel();
    }
    setState(() => _rating = now);
  }

  void _rate(int stars) {
    Library.shared.rate(widget.media, stars);
    Diag.log('player', 'rated', {'stars': stars});
    setState(() {});
    _rateDone?.cancel();
    if (stars > 0) _rateDone = Timer(const Duration(milliseconds: 1500), _closeRating);
  }

  void _closeRating() {
    if (!mounted) return;
    setState(() {
      _rating = false;
      _rateClosed = true;
    });
    if (_heldEnd) PlayerHost.close();
  }

  /// The film is over and the card still waits for a mark: the player stays for it a little.
  bool _heldEnd = false;

  /// The remote on the card: left and right choose the stars, OK gives them, down puts it away.
  bool _rateKey(LogicalKeyboardKey k, bool again) {
    if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.arrowLeft) {
      final d = k == LogicalKeyboardKey.arrowRight ? 1 : -1;
      setState(() => _ratePick = _ratePick == 0 ? (d > 0 ? 1 : 10) : (_ratePick + d).clamp(1, 10));
    } else if (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.gameButtonA) {
      if (_ratePick == 0) return false;
      if (!again) _rate(_ratePick);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _closeRating();
    } else {
      return false;
    }
    return true;
  }

  Widget _rateCard() {
    final given = Library.shared.stars(widget.media.url);
    return Material(
      color: Colors.black.withValues(alpha: .85),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 6, 12),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            const Expanded(child: Text('Как тебе фильм?', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700))),
            IconButton(
              tooltip: 'Закрыть',
              icon: const Icon(CupertinoIcons.xmark, size: 16, color: Colors.white70),
              onPressed: _closeRating,
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: StarRating(value: given > 0 ? given : _ratePick, onRate: _rate, color: Colors.white70),
          ),
          if (Orientation2.tv)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Влево и вправо: выбрать, ОК: поставить, вниз: закрыть', style: TextStyle(color: Colors.white54, fontSize: 12)),
            ),
        ]),
      ),
    );
  }

  /// Opening titles the stream marks: a "Пропустить заставку" button while they play, or a jump
  /// over them when the setting asks for it (not in a room: friends on other players would drift).
  void _skipInsert(Duration p) {
    (int, int)? now;
    if (_skips.isNotEmpty && started && current?.provider == Provider.alloha) {
      final s = p.inSeconds, dur = player.state.duration.inSeconds;
      for (final (a, b) in _skips) {
        // A mark running to the very end is the end credits: "next episode" covers those.
        if (dur > 0 && b >= dur - 2) continue;
        if (s >= a && s < b - 1) now = (a, b);
      }
    }
    if (now != _intro) setState(() => _intro = now);
    final n = now;
    if (n == null || party.active || !Settings.shared.skipInserts || _skipped.contains(n.$1)) return;
    _skipped.add(n.$1);
    _skipIntro(n, auto: true);
  }

  void _skipIntro((int, int) r, {bool auto = false}) {
    Diag.log('player', 'skip-intro', {'from': r.$1, 'to': r.$2, 'auto': auto});
    _skipped.add(r.$1);
    player.seek(Duration(seconds: r.$2));
    setState(() => _intro = null);
    if (auto) _notice('Пропускаю заставку (${r.$2 - r.$1} с)');
  }

  /// Pieces of the stream the player gave up on lately. The source's server answers 404 for them
  /// (CCDN does so through a VPN): the player skips them silently and a still banner stays on the
  /// screen for the whole episode. A few in a row: another player.
  int _piecesSkipped = 0;
  DateTime _piecesSince = DateTime(2000);

  void _onPieceSkipped() {
    final o = current;
    if (o == null || o.offline || o.progressive || !mounted) return;
    final now = DateTime.now();
    if (now.difference(_piecesSince) > const Duration(seconds: 30)) {
      _piecesSince = now;
      _piecesSkipped = 0;
    }
    if (++_piecesSkipped != 3) return;
    Diag.log('player', 'pieces-missing', {'option': o.label});
    // The next option of another player: the same player's other qualities come from the same server.
    final next = options.indexWhere((x) => x.provider != o.provider && !x.offline && !x.source.placeholder, optionIndex + 1);
    final at = _here;
    if (next < 0) {
      _notice('${o.provider.title} не отдаёт части серии (так бывает через VPN), а другого плеера нет');
      return;
    }
    _notice('${o.provider.title} не отдаёт части серии (так бывает через VPN). Включаю ${options[next].provider.title}');
    _markSwitch(o, at);
    optionIndex = next;
    _openOption(at: at > Duration.zero ? at : null);
  }

  /// A read error mid-film: reopen the same stream where it stopped, a few times, quietly.
  void _recover({bool soft = false}) {
    if (_recoverTimer?.isActive ?? false) return;
    // Apple's player is in the small window, this one waits paused: its connection dropping then
    // (the server lets an idle one go) is no matter, it opens again when the window closes.
    // Reopening at once took the window away (14.12).
    if (Pip.iosActive.value) {
      _reopenAfterPip = true;
      Diag.log('player', 'recover-after-pip');
      return;
    }
    // A dropped connection the player itself takes again ("Will reconnect"): KINOGO's server drops
    // one now and then while the hidden players read, and reopening showed "связь пропала" over a
    // film that went on. Only when it has not moved on in 5 s.
    final was = player.state.position;
    _recoverTimer = Timer(Duration(seconds: soft ? 5 : 2), () {
      if (!mounted) return;
      final went = player.state.position - was;
      if (soft && went > const Duration(seconds: 2) && went < const Duration(seconds: 10)) {
        Diag.log('player', 'error-passed', {'went': went.inMilliseconds / 1000});
        return;
      }
      final at = _here;
      if (_recoveries < 3) {
        _recoveries++;
        Diag.log('player', 'recover', {'n': _recoveries, 'at': at.inSeconds});
        _openOption(at: at > Duration.zero ? at : null, quiet: true);
      } else if (optionIndex + 1 < options.length) {
        _recoveries = 0;
        optionIndex++;
        _openOption(at: at > Duration.zero ? at : null);
      }
    });
  }

  /// What a TV is given to play: the stream's address before it is made into mpv's own list.
  String? _castUrl;
  bool _casting = false;

  Future<void> _toTv() async {
    final o = current;
    final url = _castUrl;
    if (o == null || url == null || !started) return _notice('Сначала дождись, пока видео начнётся здесь');
    final d = await pickTv(context);
    if (d == null || !mounted || current != o || _castUrl != url) return;
    _casting = true;
    final at = player.state.position, reports = AllohaClient.position;
    unawaited(player.pause());
    _notice('Включаю на «${d.name}»');
    try {
      final cast = await Cast.start(
        d,
        CastFilm(
          url: url,
          // KINOGO's plain file: sets that know no lists jump about in it freely.
          file: o.provider == Provider.kinoton && !o.offline && !o.progressive && Uri.parse(o.url).path.endsWith('.mp4')
              ? await KinotonLine.shared.wrap(o.url)
              : null,
          title: episode.isMovie ? widget.media.title : '${widget.media.title}, ${episode.longLabel}',
          poster: widget.media.poster,
          duration: player.state.duration,
        ),
        at,
      );
      if (!mounted) return await cast.stop();
      // ACDN gives pieces only near where its player is told to be.
      if (o.provider == Provider.alloha) AllohaClient.position = () => cast.position;
      final back = await Navigator.of(context).push<Duration>(MaterialPageRoute(
        builder: (_) => CastScreen(
          cast: cast,
          onPlace: (p, len) => WatchHistory.shared.record(widget.media, episode, p.inMilliseconds / 1000, len.inMilliseconds / 1000, force: true),
        ),
      ));
      if (mounted && back != null && current == o) await player.seek(back);
    } catch (e) {
      if (mounted) _notice(e is CastError ? e.text : 'Не получилось включить на телевизоре');
      if (mounted) unawaited(player.play());
    } finally {
      if (o.provider == Provider.alloha) AllohaClient.position = reports;
      _casting = false;
    }
  }

  void _save({bool force = false}) {
    if (_casting) return;
    final pos = player.state.position.inMilliseconds / 1000;
    final dur = player.state.duration.inMilliseconds / 1000;
    if (!started || pos <= 5) return;
    if (!AutoTest.on) WatchHistory.shared.record(widget.media, episode, pos, dur, force: force);
    if (dur > 0 && pos / dur > 0.92 && episode.isMovie && Library.shared.status(widget.media.url) != WatchStatus.completed) {
      Library.shared.set(widget.media, WatchStatus.completed);
    }
  }

  /// The torrent stream playing now (TorrentAuto), let go when another source or episode opens.
  ({String url, int stream, String hash})? _torrent;

  /// The torrent quality picked in the menu (null: the app's choice, about 1080p).
  int? _torrentQ;

  void _torrentQuality(int q) {
    if (error == null && q == (_torrent == null ? _torrentQ : TorrentAuto.qualityOf[_torrent!.hash])) return _same('${q}p');
    _markSwitch(current, _here);
    _torrentQ = q;
    final at = _here;
    _openOption(at: at > Duration.zero ? at : null);
  }

  /// While a torrent starts: its peers and speed over the player, every 2 s.
  void _torrentProgress(({String url, int stream, String hash}) t, _Option o) {
    Timer.periodic(const Duration(seconds: 2), (timer) {
      if (!mounted || started || current != o || _torrent != t) return timer.cancel();
      final i = Torrents.shared.streamInfo(t.stream);
      if (timer.tick % 5 == 1) {
        Diag.log('torrent', 'starting', {
          ...Torrents.shared.stateOf(t.hash),
          if (i != null) ...{'stream': i.streamState.name, 'buffer': i.bufferPieces, 'head': i.readHead, 'active': i.activePeers, 'skbs': i.downloadRate ~/ 1024},
        });
      }
      if (i == null) return;
      _notice('Загружаю начало: пиров ${i.activePeers}, ${(i.downloadRate / 1048576).toStringAsFixed(1)} МБ/с');
    });
  }

  void _closeTorrent() {
    final t = _torrent;
    _torrent = null;
    if (t != null) TorrentAuto.close(t);
  }

  /// Why a player in the menu has nothing to play here.
  static String _missingWhy(EpisodeSource s) => s.provider == Provider.torrent
      ? 'на этом устройстве пока нет'
      : s.embed.isEmpty
          ? 'нет у этого фильма'
          : 'нет этой серии';

  List<_Option> _optionsFor(Episode e) {
    final out = <_Option>[];
    final local = DownloadCenter.shared.localFile(widget.media.url, e.id);
    if (local != null) {
      out.add(_Option(
          source: EpisodeSource(provider: Provider.collaps, embed: ''), label: 'Скачанное видео', url: local.path, offline: true));
    } else {
      final d = DownloadCenter.shared.item(widget.media.url, e.id);
      final url = d == null || d.state == DownloadState.failed ? null : ProgressiveServer.shared.urlFor(d);
      if (d != null && url != null) {
        out.add(_Option(
            source: EpisodeSource(provider: d.provider, embed: d.embed),
            label: 'Скачивается: с устройства',
            url: url,
            height: d.height,
            progressive: true));
      }
    }
    for (final s in e.sources) {
      if (s.failed) {
        out.add(_Option(source: s, label: '${s.provider.title} (не загрузился, попробовать снова)', url: ''));
        continue;
      }
      if (s.missing) {
        out.add(_Option(source: s, label: '${s.provider.title} (${_missingWhy(s)})', url: ''));
        continue;
      }
      switch (s.provider) {
        case Provider.torrent:
          out.add(_Option(source: s, label: 'TORRENT', url: ''));
        case Provider.alloha:
          if (s.dubs.isEmpty) {
            out.add(_Option(source: EpisodeSource(provider: s.provider, embed: s.embed, missing: true), label: 'ACDN (нет этой серии)', url: ''));
            continue;
          }
          final named = savedDub == null || preferred != Provider.alloha ? -1 : s.dubs.indexWhere((d) => d.name == savedDub);
          final heard = named >= 0 ? named : _heardIn(s.dubs);
          final di = (heard >= 0 ? heard : preferredAcdnDub).clamp(0, s.dubs.length - 1);
          out.add(_Option(source: s, label: 'ACDN', url: '', dub: di, height: preferredHeight));
        case Provider.collaps when s.dubs.isNotEmpty:
          // The new CCDN player: a stream per dub, asked for when it plays (HdvbClient).
          final named = savedDub == null ? -1 : s.dubs.indexWhere((d) => d.name == savedDub);
          final di = (named >= 0 ? named : preferredCcdnDub).clamp(0, s.dubs.length - 1);
          out.add(_Option(source: s, label: 'CCDN', url: s.dubs[di].variants.first.hls, dub: di));
        case Provider.collaps:
          // Phones decode the H.264 HLS stream in hardware; the 1080p DASH one is VP9 and heavier.
          final dash = s.dash == null ? null : _Option(source: s, label: 'CCDN 1080p', url: s.dash!, height: 1080);
          final hls = s.hls == null ? null : _Option(source: s, label: 'CCDN 720p', url: s.hls!, height: 720);
          final want = preferredHeight;
          final hlsFirst = want == null ? Platform.isIOS || Tizen.remote : want < 1080;
          out.addAll([if (hlsFirst) ?hls, ?dash, if (!hlsFirst) ?hls]);
        case Provider.veon:
          // Several files per episode, unnamed in the catalog: each is read to show its quality and
          // length. Dead ones go, same quality and length is one entry; the best quality first.
          if (s.files.any((f) => !VeonClient.isProbed(f))) {
            // After the player's first request: VEON's server answers 500 to several at once.
            unawaited(Future.delayed(const Duration(seconds: 3), () => VeonClient.probeAll(s.files)));
          }
          final alive = s.files.where((f) => !VeonClient.isProbed(f) || VeonClient.info(f) != null).toList();
          final seen = <String>{};
          final picked = <(String, VeonFile?)>[];
          for (final f in alive.isEmpty ? s.files : alive) {
            final v = VeonClient.info(f);
            if (seen.add(v == null ? f : '${v.quality}|${(v.seconds / 60).round()}')) picked.add((f, v));
          }
          // The chosen quality or the nearest below it first, heavier ones last.
          int place(VeonFile? v) => v != null && preferredHeight != null && v.quality > preferredHeight! ? -v.quality : v?.quality ?? 0;
          picked.sort((a, b) => place(b.$2).compareTo(place(a.$2)));
          final lengths = picked.map((p) => p.$2 == null ? -1 : (p.$2!.seconds / 60).round()).toSet();
          for (final (i, (f, v)) in picked.indexed) {
            final q = v == null || v.quality == 0 ? '' : ' ${v.quality}p';
            final mins = v == null || v.seconds == 0 ? '' : ' · ${(v.seconds / 60).round()} мин';
            final label = v == null
                ? (picked.length > 1 ? 'VEON, вариант ${i + 1}' : 'VEON')
                : 'VEON$q${lengths.length > 1 ? mins : ''}';
            out.add(_Option(source: s, label: label.trim(), url: f, height: v?.quality == 0 ? null : v?.quality));
          }
        case Provider.kinoton:
          if (s.dubs.isEmpty) continue;
          final named = savedDub == null || preferred != Provider.kinoton ? -1 : s.dubs.indexWhere((d) => d.name == savedDub);
          final heard = named >= 0 ? named : _heardIn(s.dubs);
          final di = (heard >= 0 ? heard : preferredDub).clamp(0, s.dubs.length - 1);
          final vs = s.dubs[di].variants;
          final cap = preferredHeight ?? 1080;
          // The chosen quality first, then lower ones as fallbacks: the plain MP4 file (the one
          // downloads use, read by KinotonLine), HLS only where there is none.
          final first = vs.indexWhere((v) => v.height <= cap);
          for (final v in vs.skip(first < 0 ? vs.length - 1 : first)) {
            if (v.mp4 != null) {
              out.add(_Option(source: s, label: 'KINOGO ${v.height}p', url: v.mp4!, dub: di, height: v.height));
              continue;
            }
            out.add(_Option(source: s, label: 'KINOGO ${v.height}p HLS', url: v.hls, dub: di, height: v.height));
          }
      }
    }
    // Downloaded first, then the preferred player with its own fallbacks; the other player stays in
    // the menu to pick by hand.
    int rank(_Option o) => o.offline || o.progressive ? 0 : (preferred == null || o.provider == preferred ? 1 : 2);
    final order = {for (final (i, o) in out.indexed) o: i};
    out.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : order[a]!.compareTo(order[b]!);
    });
    return out;
  }

  /// ACDN no longer plays here: its player is closed and waiting downloads may use ACDN. Not
  /// closed when it wasn't this player's: a download holds it then.
  void _leaveAcdn() {
    MediaProxy.shared.acdnPlaylistFetch = null;
    MediaProxy.shared.acdnFetch = null;
    if (!DownloadCenter.acdnPlaying) return;
    unawaited(AllohaClient.closeWebView());
    // A microtask: no notifying while the tree is being built or torn down.
    scheduleMicrotask(DownloadCenter.shared.acdnFree);
  }

  /// Players that gave nothing a moment ago, and the one that played last: for all films, as it is the
  /// network that lets them through or not.
  static final _down = <Provider, DateTime>{};
  static Provider? _worked;
  static bool _isDown(_Option o) {
    final t = _down[o.provider];
    return !o.offline && !o.progressive && t != null && DateTime.now().difference(t) < const Duration(minutes: 5);
  }

  /// The options from [from] on in the order worth trying: the player that worked, others, silent ones.
  void _bestFirst(int from) {
    int rank(_Option o) => o.offline || o.progressive
        ? 0
        : o.source.placeholder
            ? 3
            : _isDown(o)
                ? 4
                : o.provider == _worked
                    ? 1
                    : 2;
    final rest = options.sublist(from);
    final order = {for (final (i, o) in rest.indexed) o: i};
    rest.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : order[a]!.compareTo(order[b]!);
    });
    options = [...options.take(from), ...rest];
  }

  void _openEpisode({Duration? at}) {
    options = _optionsFor(episode);
    optionIndex = 0;
    if (options.isNotEmpty && _isDown(options.first)) {
      final skipped = options.first.provider;
      _bestFirst(0);
      if (options.first.provider != skipped) {
        Diag.log('player', 'skip-silent', {'player': skipped.title, 'to': options.first.label});
        _notice('${skipped.title} только что не отвечал, включаю ${options.first.provider.title}');
      }
    }
    final resume = WatchHistory.shared.resume(widget.media.url, episode.id);
    if (!widget.media.url.startsWith('file:')) Library.shared.startedWatching(widget.media);
    // The saved place is in the timeline of the player it was watched with; another one gets moved.
    final last = Settings.shared.lastPlayed(widget.media.url);
    if (at == null && resume != null && last != null) _switchFrom = (last, Duration(milliseconds: (resume * 1000).round()));
    _openOption(at: at ?? (resume == null ? null : Duration(milliseconds: (resume * 1000).round())));
  }

  /// The option list was made before the dub now heard was known: made again when the player about
  /// to open has that dub and would open with another.
  void _keepDub() {
    final o = current;
    if (o == null || o.offline || o.progressive || o.source.placeholder) return;
    if (o.provider != Provider.kinoton && o.provider != Provider.alloha) return;
    if (savedDub != null && preferred == o.provider) return;
    final want = _heardIn(o.source.dubs);
    if (want < 0 || want == o.dub) return;
    final fresh = _optionsFor(episode);
    var i = fresh.indexWhere((x) => x.provider == o.provider && !x.offline && !x.progressive && x.label == o.label);
    if (i < 0) i = fresh.indexWhere((x) => x.provider == o.provider && !x.offline && !x.progressive && !x.source.placeholder);
    if (i < 0) return;
    options = fresh;
    optionIndex = i;
    Diag.log('player', 'same-dub', {'option': o.label, 'dub': o.source.dubs[want].name});
  }

  int _openings = 0;

  /// The dub's qualities whose servers answered (see [KinotonLine.reachable]).
  (String?, Set<int>, DateTime)? _kinotonReach;

  Future<Set<int>> _kinotonProbe(_Option o, bool Function() gone) async {
    final dub = o.source.dubs[o.dub.clamp(0, o.source.dubs.length - 1)];
    final ok = await KinotonLine.shared.reachable(dub.variants, token: dub.key, gone: gone);
    if (ok.isNotEmpty) _kinotonReach = (dub.key, ok, DateTime.now());
    return ok;
  }

  /// The list of pieces KINOGO's film is watched by (see [KinotonLine.openList]); on a line known
  /// to be slow moves to the quality it keeps up with first.
  String? _kinotonLight() {
    final o = current, fit = _ccdnFits;
    if (o == null || o.provider != Provider.kinoton || o.offline || o.progressive || o.source.dubs.isEmpty) return null;
    final slow = !_kinotonPicked && fit != null && DateTime.now().difference(fit.$2) < const Duration(minutes: 15);
    final dub = o.source.dubs[o.dub.clamp(0, o.source.dubs.length - 1)];
    final known = _kinotonReach;
    final ok = known != null && known.$1 == dub.key && DateTime.now().difference(known.$3) < const Duration(minutes: 5) ? known.$2 : null;
    final all = [for (final x in dub.variants) if (ok == null || ok.contains(x.height)) x]..sort((a, b) => b.height.compareTo(a.height));
    if (all.isEmpty) return null;
    var v = all.where((x) => x.height == o.height).firstOrNull ??
        (ok == null ? null : all.where((x) => x.height < (o.height ?? 0)).firstOrNull ?? all.last);
    final fits = slow ? KinotonLine.fitting(all, fit.$1) : null;
    if (fits != null && fits.height < (v?.height ?? 1 << 20)) v = fits;
    if (v == null) return null;
    final i = options.indexWhere((x) => x.provider == Provider.kinoton && !x.offline && !x.progressive && x.height == v!.height);
    if (i >= 0) optionIndex = i;
    return v.hls.contains('.m3u8') ? v.hls : null;
  }

  Future<void> _openOption({Duration? at, bool quiet = false, bool lighter = false, bool sameLinks = false}) async {
    if (!quiet) _keepDub();
    final go = ++_openings;
    final light = _kinotonLight();
    final o = current;
    if (o?.provider != Provider.torrent) _closeTorrent();
    _jumpTimer?.cancel();
    _jumpTo = null;
    _placeNow = at ?? Duration.zero;
    started = false;
    _opening = true;
    _shown.value++;
    // The old file stops at once: it would go on under the new player's name while the new one loads.
    // What was still coming for it stops too, or on a slow line nothing is left for the new one; its
    // refused pieces are not the new one's errors.
    if (_inPlayer != null) {
      _inPlayer = null;
      unawaited(player.stop());
      AllohaClient.drop();
    }
    // What the line gave the stream before says nothing of this one: ACDN was lowered on it over and
    // over while it was opening, four openings in 2 s (27.12).
    AllohaClient.meter.reset();
    MediaProxy.shared.newTurn(same: lighter);
    final fit = _ccdnFits;
    MediaProxy.shared
      ..cap = fit != null && DateTime.now().difference(fit.$2) < const Duration(minutes: 15) ? fit.$1 : null
      ..fromStart = (at ?? Duration.zero) < const Duration(seconds: 15)
      ..heaviest = 0
      ..lightest = false;
    if (o != null && o.provider != Provider.torrent) TorrentAuto.stepAside();
    _hush(3000);
    _reportLoading();
    if (!quiet) _recoveries = 0;
    startTimer?.cancel();
    if (o == null) {
      setState(() {
        error = 'Ни один плеер сейчас не отдаёт видео';
        status = null;
      });
      return;
    }
    setState(() {
      error = null;
      status = quiet ? 'Связь пропала, подключаюсь снова…' : 'Загружаю ${o.label}…';
    });
    Diag.log('player', 'open', {'media': widget.media.title, 'episode': episode.id, 'option': o.label, 'at': at?.inSeconds});
    var url = o.url;
    Map<String, String>? acdnHeaders;
    if (HdvbClient.isRef(url)) {
      final ep = episode;
      try {
        url = await HdvbClient.resolve(url).timeout(const Duration(seconds: 20));
      } catch (e) {
        Diag.log('player', 'resolve-failed', {'option': o.label, 'error': '$e'});
        _down[o.provider] = DateTime.now();
        if (mounted && current == o) {
          _notice('CCDN сейчас не отдаёт видео, включаю другой плеер');
          _fallback('CCDN не отдаёт ссылку на видео');
        }
        return;
      }
      if (!mounted || ep != episode || current != o) return;
    }
    // KINOGO: links taken a while ago (or from another connection) are refused (404): fresh ones
    // first, the same quality and kind then opened.
    if (o.provider == Provider.kinoton && !o.offline && !o.progressive && !_kinotonFresh && !_kinotonFailedLately) {
      final ep = episode;
      try {
        final n = await StreamResolver.refresh(Provider.kinoton, o.source.embed, widget.episodes)
            .timeout(const Duration(seconds: 15));
        _kinotonAt = DateTime.now();
        Diag.log('kinoton', 'refreshed', {'episodes': n});
      } catch (e) {
        Diag.log('kinoton', 'refresh-failed', {'error': '$e'});
        // Not again at once: the option is opened with the links it has (and falls back if they
        // fail). Asked again right away, a refused connection made a loop of 50 opens a second.
        _kinotonFailedAt = DateTime.now();
      }
      if (!mounted || ep != episode || current != o) return;
      options = _optionsFor(ep);
      final i = options.indexWhere((x) => x.label == o.label);
      optionIndex = i < 0 ? 0 : i;
      return _openOption(at: at, quiet: quiet);
    }
    if (o.lazy) {
      final ep = episode;
      if (o.source.missing) {
        Diag.log('player', 'missing', {'option': o.label, 'episode': ep.id});
        if (mounted && current == o) {
          final why = switch (_missingWhy(o.source)) {
            'на этом устройстве пока нет' => 'TORRENT на этом устройстве пока не работает',
            'нет у этого фильма' => 'У этого фильма на сайте нет ${o.provider.title}',
            _ => 'В ${o.provider.title} этой серии нет',
          };
          _notice('$why, включаю другой плеер');
          _fallback('${o.provider.title}: ${_missingWhy(o.source)}');
        }
        return;
      }
      try {
        if (o.source.failed) {
          // Load this player again; if it comes, open its first option in place of this one.
          await StreamResolver.retry(o.provider, o.source.embed, widget.episodes);
          if (!mounted || ep != episode || current != o) return;
          options = _optionsFor(ep);
          var i = options.indexWhere((x) => x.provider == o.provider && !x.source.placeholder);
          // Loaded, without this episode: said so (and another player goes on).
          if (i < 0) i = options.indexWhere((x) => x.provider == o.provider && x.source.missing);
          if (i < 0) throw SiteError.noStream;
          optionIndex = i;
          return await _openOption(at: at, quiet: quiet);
        }
        if (o.provider == Provider.torrent) {
          // The release of this title and the file of this episode, found by the app.
          _closeTorrent();
          // What it's doing, said as it goes (peers may take half a minute).
          void say() {
            if (mounted && current == o && !started) _notice(TorrentAuto.status.value);
          }
          TorrentAuto.status.addListener(say);
          final ({String url, int stream, String hash}) t;
          try {
            t = await TorrentAuto.open(widget.media, ep.season, ep.number, quality: _torrentQ ?? (preferredHeight == 1080 ? null : preferredHeight), line: _slowLine,
                gone: () => !mounted || ep != episode || current != o);
          } finally {
            TorrentAuto.status.removeListener(say);
          }
          if (!mounted || ep != episode || current != o) {
            TorrentAuto.close(t);
            return;
          }
          _torrent = t;
          url = t.url;
          final got = TorrentAuto.qualityOf[t.hash];
          if (_torrentQ != null && got != null && got > 0 && got != _torrentQ) {
            _notice('${_torrentQ! >= 2160 ? '4K' : '${_torrentQ}p'} не отвечает (нет раздающих), включил ${got >= 2160 ? '4K' : '${got}p'}');
          }
        } else {
        // ACDN: the link for this dub and quality, from its player. A download on it gives way now.
        DownloadCenter.acdnPlaying = true;
        final saved = preferred == Provider.alloha && o.source.dubs.length == 1 ? savedDub : null;
        bool gone() => !mounted || ep != episode || current != o || go != _openings;
        var links = await AllohaClient.resolve(o.source.embed, ep, o.source.dubs[o.dub],
            fresh: !quiet, held: sameLinks, saved: saved);
        if (gone()) return;
        final fits = _acdnFits;
        var cap = preferredHeight ?? 1080;
        if (!_acdnPicked && fits != null && DateTime.now().difference(fits.$2) < const Duration(minutes: 15)) {
          cap = min(cap, fits.$1);
        }
        AllohaClient.meter.reset();
        var hs = links.keys.toList()..sort((a, b) => b.compareTo(a));
        var h = hs.firstWhere((h) => h <= cap, orElse: () => hs.last);
        AllohaClient.height = '$h';
        try {
          (url, acdnHeaders) = await AllohaClient.working(links[h]!, o.source.embed);
        } catch (e) {
          if (gone()) return;
          if (!AllohaClient.wasHeld) rethrow;
          // The links at hand are no longer taken: new ones, once.
          Diag.log('alloha', 'held-refused', {'error': '$e'});
          links = await AllohaClient.resolve(o.source.embed, ep, o.source.dubs[o.dub], fresh: true, saved: saved);
          if (gone()) return;
          hs = links.keys.toList()..sort((a, b) => b.compareTo(a));
          h = hs.firstWhere((h) => h <= cap, orElse: () => hs.last);
          AllohaClient.height = '$h';
          (url, acdnHeaders) = await AllohaClient.working(links[h]!, o.source.embed);
        }
        if (gone()) return;
        _acdnHeights = hs;
        _acdnHeight = h;
        _skips = AllohaClient.skipRanges;
        _skipped.clear();
        final named = AllohaClient.dubsHeard(o.source.dubs, o.dub);
        if (named != null) {
          Diag.log('alloha', 'dubs-heard', {'page': [for (final d in o.source.dubs) d.name], 'stream': [for (final d in named) d.name]});
          o.source.dubs
            ..clear()
            ..addAll(named);
        }
        }
      } catch (e) {
        Diag.log('player', 'resolve-failed', {'option': o.label, 'error': '$e'});
        if (mounted && current == o && go == _openings) {
          // The torrent says what went wrong itself (no release, no peers, the search not answering).
          final why = o.provider == Provider.torrent ? '$e'.replaceFirst('Exception: ', '') : null;
          _notice(why != null
              ? 'TORRENT: $why. Включаю другой плеер'
              : e == SiteError.refused || e == SiteError.blocked
                  ? '${o.provider.title} отклонил запрос; возможно, мешает VPN. Включаю другой плеер'
                  : '${o.provider.title} сейчас не отдаёт видео, включаю другой плеер');
          _fallback(why != null ? 'TORRENT: $why' : '${o.provider.title} не отдаёт ссылку на видео');
        }
        return;
      }
    }
    if (light != null) url = light;
    // KINOGO's file over connections that are held on to: opened once it has begun to come.
    final line = o.provider == Provider.kinoton && !o.offline && !o.progressive;
    if (line) {
      final ep = episode;
      final dubs = o.source.dubs;
      final slow = Timer(const Duration(seconds: 4), () {
        if (mounted && current == o && ep == episode && !started) {
          setState(() => status = 'KINOGO отвечает не сразу, пробую достучаться…');
        }
      });
      try {
        final open = light != null ? KinotonLine.shared.openList : KinotonLine.shared.open;
        url = await open(url,
            token: dubs.isEmpty ? null : dubs[o.dub.clamp(0, dubs.length - 1)].key,
            height: o.height,
            gone: () => !mounted || ep != episode || current != o || go != _openings);
      } catch (e) {
        if (!mounted || ep != episode || current != o || go != _openings) return;
        Diag.log('player', 'resolve-failed', {'option': o.label, 'error': '$e'});
        if (e is KinotonAway && light != null) {
          // Another quality lies on another server.
          _notice('Сервер ${o.label} не отдаёт видео через этот VPN, ищу другой сервер KINOGO');
          bool gone() => !mounted || ep != episode || current != o || go != _openings;
          final had = _kinotonReach;
          final ok = await _kinotonProbe(o, gone);
          if (gone()) return;
          // Told apart already, and still this one: nothing more to try.
          if (ok.isEmpty || ok.contains(o.height) && had != null && had.$2.contains(o.height)) return _passKinoton(o);
          _kinotonAt = DateTime.now(); // the links are fine: not taken again
          unawaited(_openOption(at: at));
        } else if (e is TimeoutException || e is IOException || e is KinotonAway) {
          _passKinoton(o);
        } else {
          _fallback('KINOGO не отдаёт видео');
        }
        return;
      } finally {
        slow.cancel();
      }
      if (!mounted || ep != episode || current != o || go != _openings) return;
    }
    _castUrl = url;
    _mpvLogLeft = 25;
    if (o.provider != Provider.alloha) _skips = const [];
    // Long enough for a slow start: on mobile internet one in ten working starts takes 15-20 s.
    // A source that is plainly dead fails sooner through the player's error.
    // A torrent fetches its first pieces from peers first: more time, and what it's doing is shown.
    final torrent = o.provider == Provider.torrent ? _torrent : null;
    _startLimit(o, torrent != null ? 90 : line ? 50 : 20);
    if (torrent != null) _torrentProgress(torrent, o);
    // Not ACDN: its session is let go, for the downloads (KINOGO and files kept it).
    if (o.provider != Provider.alloha || o.offline || o.progressive) _leaveAcdn();
    var headers = line ? const <String, String>{} : acdnHeaders ?? Net.headers(o.provider);
    // CCDN, VEON and ACDN through the app: the player's own HTTPS hangs on CCDN's and ACDN's
    // servers (ACDN's drop connections mid-piece, the player reconnects to the wrong place and
    // waits minutes when one gets stuck), VEON's answers 500 now and then (see MediaProxy).
    // Not KINOGO: it has a server of its own (KinotonLine).
    if (!o.offline && !o.progressive && !line) {
      // ACDN begins where the playlist says, not by the player's jump (see MediaProxy.wrap).
      if (o.provider == Provider.alloha) {
        url = await MediaProxy.shared.wrap(url, headers, gentle: true);
        // Route ACDN playlist (.m3u8) requests through the live WebView so they use the same
        // network path as the ACDN iframe (avoids 403 when Dart's HttpClient differs).
        MediaProxy.shared.acdnPlaylistFetch = AllohaClient.fetchPlaylistViaWebView;
        MediaProxy.shared.gentleExtra = () => AllohaClient.live;
        MediaProxy.shared.acdnFetch = AllohaClient.fetchPiece;
        MediaProxy.shared.acdnRoomy = () => AllohaClient.roomy;
        MediaProxy.shared.acdnDrop = AllohaClient.drop;
        AllohaClient.position = () => player.state.position;
        AllohaClient.startReports();
        AllohaClient.meter.reset(); // the last stream's late pieces are not this quality's
        DownloadCenter.acdnPlaying = true;
        _castUrl = url;
        // Its pieces one by one (MediaProxy.edl): jumps then stay in the same file.
        url = await MediaProxy.shared.edl(url, Directory.systemTemp.path) ?? url;
      } else {
        _castUrl = url = await MediaProxy.shared.wrap(url, headers);
      }
      // The first requests of this start go to the log with their timings (where the start's time goes).
      MediaProxy.shared.trace(o.label);
      headers = const {};
      if (!mounted || current != o) return;
    }
    // A downloaded file has its player's timeline and is the easiest thing to measure.
    _playing = o.offline ? AlignSource(url, const {}) : AlignSource(url, headers);
    _playingProv = o.offline ? _dl?.provider : o.provider;
    if (_playingProv == Provider.alloha && !o.offline) _acdnSeen = (episode.id, _playing!);
    _inPlayer = o;
    try {
      // ACDN: no more ahead than a browser's player keeps; it refuses the app for reading faster
    // than the film plays (the seconds limit alone didn't hold: 23 pieces in 23 s). Bytes too.
    final np = player.platform;
    if (np is NativePlayer) {
      final gentle = o.provider == Provider.alloha && !o.offline;
      for (final (k, v) in [
        ('cache-secs', gentle ? '20' : '120'),
        ('demuxer-readahead-secs', gentle ? '20' : '1'),
        ('demuxer-max-bytes', gentle ? '${12 << 20}' : '${96 << 20}'),
      ]) {
        try {
          await np.setProperty(k, v);
        } catch (_) {}
      }
    }
    Pip.armIos(url, o.offline ? const {} : headers, (at?.inMilliseconds ?? 0) / 1000, false);
    await player.open(o.offline ? Media(url, start: at) : Media(url, httpHeaders: headers, start: at));
    if (Platform.isMacOS) {
      Recognizer.shared.watch(() {
        final s = player.state;
        return (src: mounted ? _tapSource() : null, moment: s.position.inMilliseconds / 1000, playing: s.playing && !s.buffering);
      });
    }
    } finally {
      if (current == o) _opening = false;
    }
  }

  /// When KINOGO's links were last taken (see [_openOption]).
  DateTime? _kinotonAt;
  bool get _kinotonFresh => _kinotonAt != null && DateTime.now().difference(_kinotonAt!) < const Duration(minutes: 10);

  /// When taking KINOGO's links last failed: not tried again for 30 s (see [_openOption]).
  DateTime? _kinotonFailedAt;
  bool get _kinotonFailedLately =>
      _kinotonFailedAt != null && DateTime.now().difference(_kinotonFailedAt!) < const Duration(seconds: 30);

  /// KINOGO's video server out of reach (some VPN nodes hardly get to it): all its options are
  /// passed over at once. Each waited its own 20 s before, up to eight of them (25.12).
  void _passKinoton(_Option o) {
    if (!mounted || started || current != o) return;
    var last = optionIndex;
    while (last + 1 < options.length && options[last + 1].provider == Provider.kinoton) {
      last++;
    }
    _down[Provider.kinoton] = DateTime.now();
    Diag.log('player', 'kinoton-silent', {'passed': last - optionIndex + 1});
    _kinotonAt = DateTime.now(); // the links are fine: not taken again
    // If a download is in progress, play from it straight away.
    final prog = options.indexWhere((x) => x.progressive);
    if (prog >= 0) {
      _notice('KINOGO не отвечает: играю из скачивания');
      optionIndex = prog;
      _openOption();
      return;
    }
    _notice('Видеосервер KINOGO не отвечает; возможно, до него не достаёт VPN');
    optionIndex = last;
    _fallback('Видеосервер KINOGO не отвечает', passed: 'KINOGO');
  }

  /// Gives [o] [seconds] to start; longer (75 s in all) while its film is coming, only slowly.
  void _startLimit(_Option o, int seconds) {
    startTimer?.cancel();
    final began = DateTime.now();
    int have() => MediaProxy.shared.received + KinotonLine.shared.received + AllohaClient.meter.total;
    final total0 = have();
    final kinogo = o.provider == Provider.kinoton && !o.offline && !o.progressive;
    var asked = false;
    var had = total0;
    void wait(int s) => startTimer = Timer(Duration(seconds: s), () {
          // A Samsung TV opens nothing while another app is in front (see TizenPlayer).
          if (Tizen.on && WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) return wait(s);
          final now = have(), came = now - had;
          had = now;
          if (o.provider != Provider.torrent && came > 60000 && DateTime.now().difference(began).inSeconds < 75) {
            Diag.log('player', 'slow-start', {'option': o.label, 'kb': came >> 10});
            if (mounted && !started) setState(() => status = 'Интернет медленный, видео идёт понемногу…');
            return wait(10);
          }
          if (kinogo && now == total0) return _passKinoton(o);
          if (kinogo && !asked) {
            asked = true;
            return wait(seconds - 15);
          }
          // Not a byte: its lower qualities would be as silent.
          if (now == total0 && o.provider != Provider.torrent && !o.offline && !o.progressive) _down[o.provider] = DateTime.now();
          _fallback('Источник слишком долго не отвечает');
        });
    // KINOGO that sent nothing in 15 s sends nothing later either.
    wait(kinogo ? 15 : seconds);
  }

  /// [passed]: the player given up on as a whole, not only its option.
  void _fallback(String why, {String? passed}) {
    if (started || !mounted) return;
    // KINOGO refused links of a minute ago: taken again once, the same option then.
    final o = current;
    if (o != null && o.provider == Provider.kinoton && !o.offline && _kinotonAt != null &&
        DateTime.now().difference(_kinotonAt!) > const Duration(minutes: 1)) {
      Diag.log('player', 'fallback', {'from': o.label, 'why': why, 'then': 'fresh links'});
      _kinotonAt = null;
      _openOption(at: _placeNow > Duration.zero ? _placeNow : null);
      return;
    }
    Diag.log('player', 'fallback', {'from': current?.label, 'why': why});
    // Not started: the place asked for, not the player's (that is still the last file's: after an
    // episode switch the next player opened at the old episode's minute).
    final at = _placeNow > Duration.zero ? _placeNow : null;
    if (optionIndex + 1 < options.length) {
      final from = current;
      if (at != null) _markSwitch(from, at);
      _bestFirst(optionIndex + 1);
      optionIndex++;
      final to = current;
      if (from != null && to != null && !from.offline && from.label.replaceAll(' HLS', '') != to.label.replaceAll(' HLS', '')) {
        _notice('${passed ?? from.label.replaceAll(' HLS', '')} не запускается, включаю ${to.label.replaceAll(' HLS', '')}');
      }
      _openOption(at: at);
    } else {
      startTimer?.cancel();
      setState(() {
        error = '$why. Попробуй позже или другой плеер на странице фильма.';
        status = null;
      });
    }
  }

  void _ended() {
    // A refused piece (ACDN's 403) can make the player skip all the rest at once and report the
    // end: on 11.12 a guest in a room was 15 min into an episode, a refused piece took it to "the
    // end" and it switched itself to the next episode while the room stayed. The error may come
    // a moment after the end, so this waits a little before deciding.
    _endTimer?.cancel();
    _endTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) _endedNow();
    });
  }

  void _endedNow() {
    if (DateTime.now().difference(_brokeAt) < const Duration(seconds: 12)) {
      final room = party.active && !party.leader ? _roomPos() : null;
      final at = room != null ? Duration(milliseconds: (room * 1000).round()) : _steadyPos;
      Diag.log('player', 'early-end', {'why': 'refused piece', 'at': at.inSeconds, 'room': room != null, 'option': current?.label});
      if (_recoveries < 3) {
        _recoveries++;
        _openOption(at: at > Duration.zero ? at : null, quiet: true);
      } else if (optionIndex + 1 < options.length) {
        _recoveries = 0;
        optionIndex++;
        _openOption(at: at > Duration.zero ? at : null);
      }
      return;
    }
    // "The end" far from the end: the stream broke off (a piece it could not get). Opened again
    // where it stopped instead of closing the player.
    // The last steady place counts too: at the very end of a film ACDN's player read 1:26:48 of
    // 1:41:28 (19.12, it was seeking by itself at the end), and the film started again from there.
    final dur = player.state.duration;
    final now = player.state.position;
    final pos = _steadyPos > now ? _steadyPos : now;
    if (dur > Duration.zero && pos < dur - const Duration(seconds: 30)) {
      Diag.log('player', 'early-end', {'pos': pos.inSeconds, 'duration': dur.inSeconds, 'option': current?.label});
      _recover();
      return;
    }
    _save(force: true);
    if (index + 1 < widget.episodes.length && Settings.shared.autoNext) {
      _go(index + 1, announce: !party.active || party.leader);
    } else if (_rating && !PlayerHost.miniOf(context)) {
      // The film is over, not marked yet: the card stays a while more.
      _heldEnd = true;
      _rateDone?.cancel();
      _rateDone = Timer(Duration(seconds: Library.shared.stars(widget.media.url) > 0 ? 2 : 20), _closeRating);
    } else {
      PlayerHost.close();
    }
  }

  /// When this device switched episodes itself, and from which (see [_remote]).
  DateTime _myEpisodeAt = DateTime(2000), _episodeSaid = DateTime(2000);
  String? _leftEpisode;

  void _go(int i, {Duration? at, bool announce = true}) {
    if (announce) _leftEpisode = episode.id;
    _save(force: true);
    Aligner.stopAll();
    if (announce) _myEpisodeAt = DateTime.now();
    setState(() => index = i);
    _openEpisode(at: at);
    if (announce && party.active) {
      final e = widget.episodes[i];
      party.publish(
          PartyState(url: widget.media.url, title: widget.media.title, poster: widget.media.poster, episode: e.id, pos: (at?.inMilliseconds ?? 0) / 1000, playing: true),
          action: 'включил ${e.longLabel}');
    }
  }

  void _choose(_Option o) {
    final c = current;
    if (error == null && c != null && !o.source.failed && o.provider == c.provider && o.height == c.height &&
        o.offline == c.offline && o.progressive == c.progressive) {
      if (o.height != null) preferredHeight = o.height;
      return _same(o.label);
    }
    _markSwitch(current, _here);
    preferred = o.provider;
    if (o.height != null) preferredHeight = o.height;
    if (o.provider == Provider.kinoton && current?.provider == Provider.kinoton) _kinotonPick();
    _remember(o.provider, null);
    final at = _here;
    // The menu may be older than the list: KINOGO's links taken again in between made new options,
    // the old one wasn't found (-1) and the player fell over into a white screen (14.12).
    var i = options.indexOf(o);
    if (i < 0) i = options.indexWhere((x) => x.provider == o.provider && x.url == o.url);
    if (i < 0) i = options.indexWhere((x) => x.provider == o.provider && x.height == o.height);
    if (i < 0) i = options.indexWhere((x) => x.provider == o.provider);
    if (i < 0) {
      options = [...options, o];
      i = options.length - 1;
    }
    optionIndex = i;
    _openOption(at: at > Duration.zero ? at : null);
  }

  /// Remembers the player and dub for this title.
  void _remember(Provider p, String? dub) {
    savedDub = dub;
    if (!AutoTest.on && !widget.media.url.startsWith('file:')) Settings.shared.setChoice(widget.media.url, p, dub);
  }

  /// What plays already was picked again: it was loaded anew for nothing (27.12).
  void _same(String what) => Diag.log('player', 'same-pick', {'what': what});

  void _acdnQuality(int h) {
    preferredHeight = h;
    _acdnPicked = true;
    if (h == _acdnHeight && error == null) return _same('${h}p');
    // The menu marks it at once, not when it has loaded.
    _acdnHeight = h;
    AllohaClient.drop();
    _acdn(current?.dub ?? 0, height: true);
  }

  /// [height]: only the quality changes.
  void _acdn(int dub, {bool height = false}) {
    if (!height && error == null && current?.provider == Provider.alloha && dub == current?.dub) return _same('dub $dub');
    _markSwitch(current, _here);
    preferredAcdnDub = dub;
    final ds = current?.source.dubs ?? const <Dub>[];
    _remember(Provider.alloha, dub < ds.length ? ds[dub].name : null);
    preferred = Provider.alloha;
    final at = _here;
    options = _optionsFor(episode);
    optionIndex = options.indexWhere((o) => o.provider == Provider.alloha && !o.source.placeholder).clamp(0, options.length - 1);
    _openOption(at: at > Duration.zero ? at : null, sameLinks: true);
  }

  /// The new CCDN: another dub is another stream.
  void _ccdn(int dub) {
    if (error == null && current?.provider == Provider.collaps && dub == current?.dub) return _same('dub $dub');
    _markSwitch(current, _here);
    preferredCcdnDub = dub;
    final ds = current?.source.dubs ?? const <Dub>[];
    _remember(Provider.collaps, dub < ds.length ? ds[dub].name : null);
    preferred = Provider.collaps;
    final at = _here;
    options = _optionsFor(episode);
    optionIndex = options.indexWhere((o) => o.provider == Provider.collaps && o.source.dubs.isNotEmpty).clamp(0, options.length - 1);
    _openOption(at: at > Duration.zero ? at : null);
  }

  /// KINOGO's quality was picked by hand: neither the line's speed nor what its servers answered
  /// before moves it. Every pick above 360p went back to 360p for 15 minutes (27.12).
  bool _kinotonPicked = false;
  void _kinotonPick() {
    _kinotonPicked = true;
    _kinotonReach = null;
  }

  void _kinoton({int? dub, int? height}) {
    final c = current;
    if (error == null && c?.provider == Provider.kinoton && (dub == null || dub == c!.dub) && (height == null || height == c!.height)) {
      if (height != null) {
        preferredHeight = height;
        _kinotonPicked = true;
      }
      return _same(height != null ? '${height}p' : 'dub $dub');
    }
    _markSwitch(current, _here);
    if (dub != null) {
      preferredDub = dub;
      final ds = current?.provider == Provider.kinoton ? current!.source.dubs : const <Dub>[];
      _remember(Provider.kinoton, dub < ds.length ? ds[dub].name : savedDub);
    }
    if (height != null) {
      preferredHeight = height;
      _kinotonPick();
    }
    preferred = Provider.kinoton;
    final at = _here;
    options = _optionsFor(episode);
    optionIndex = options.indexWhere((o) => o.provider == Provider.kinoton).clamp(0, options.length - 1);
    _openOption(at: at > Duration.zero ? at : null);
  }

  // ---- menus

  List<AudioTrack> get _audioTracks =>
      player.state.tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
  List<VideoTrack> get _videoTracks =>
      player.state.tracks.video.where((t) => t.id != 'auto' && t.id != 'no' && (t.h ?? 0) > 0).toList();

  /// A stream with several qualities in it (CCDN) starts with the best: down to the one chosen.
  void _videoAsPicked() {
    final want = preferredHeight, all = _videoTracks;
    if (want == null || current?.provider != Provider.collaps || all.length < 2) return;
    int h(VideoTrack t) => HLS.nominalHeight(t.w ?? 0, t.h ?? 0);
    all.sort((a, b) => h(b).compareTo(h(a)));
    if (h(all.first) <= want) return;
    player.setVideoTrack(all.firstWhere((t) => h(t) <= want, orElse: () => all.last));
  }

  /// The subtitles in files of their own that this video has (CCDN, KINOGO).
  List<Subs> get _subs {
    final o = current;
    if (o == null || o.offline || o.progressive) return const [];
    return [...o.source.subs, if (o.dub < o.source.dubs.length) ...o.source.dubs[o.dub].subs];
  }

  /// The subtitles picked, by name: on again after another quality, dub or episode opens.
  String? _subsName;

  Future<void> _showSubs(String? name, {bool quiet = false}) async {
    _subsName = name;
    final go = _openings, o = current;
    if (name == null) return player.setSubtitleTrack(SubtitleTrack.no());
    final s = _subs.where((x) => x.name == name).firstOrNull;
    if (s == null || o == null) return;
    try {
      final r = await Net.get(s.url, headers: Net.headers(o.provider), ipv4: o.provider == Provider.kinoton);
      if (r.status != 200 || !r.body.contains('-->')) throw Exception('${r.status}');
      if (!mounted || go != _openings || _subsName != name) return;
      await player.setSubtitleTrack(SubtitleTrack.data(r.body, title: name));
      Diag.log('player', 'subs', {'name': name, 'provider': o.provider.name});
    } catch (e) {
      Diag.log('player', 'subs-failed', {'name': name, 'provider': o.provider.name, 'error': '$e'});
      if (!mounted || go != _openings || _subsName != name) return;
      _subsName = null;
      _notice('Субтитры сейчас не загрузились');
    }
  }

  String _audioName(AudioTrack t, int i, List<AudioTrack> all) {
    final names = current?.source.audioNames ?? const [];
    if (names.length == all.length) {
      // CCDN numbers its voices ("rus0", "eng1", in its DASH list "ru0", "ru1"), and lists them in
      // any order: by the number, where every track has its own.
      int? n(AudioTrack t) => int.tryParse(RegExp(r'^[a-z]{2,3}(\d{1,2})$').firstMatch(t.title ?? '')?.group(1) ??
          RegExp(r'^[a-z]{2,3}(\d{1,2})$').firstMatch(t.language ?? '')?.group(1) ?? '');
      final numbers = {for (final x in all) n(x)};
      final k = n(t);
      if (k != null && k < names.length && numbers.length == all.length && !numbers.contains(null)) return names[k];
      return names[i];
    }
    return [t.title, t.language].whereType<String>().where((s) => s.isNotEmpty).join(' · ').ifEmpty('Дорожка ${i + 1}');
  }

  /// A player gets one row; its variants are listed under quality.
  List<_Option> get _playerRows {
    final o = current, rows = <_Option>[], seen = <String>{};
    for (final x in options) {
      // The downloaded file and the one still downloading are rows of their own.
      final key = x.offline ? 'download' : x.progressive ? 'progressive' : x.provider.name;
      final same = o != null && !o.offline && !o.progressive && !x.offline && !x.progressive && x.provider == o.provider;
      if (seen.add(key)) rows.add(same ? o : x);
    }
    return rows;
  }

  String _playerLabel(_Option x) => x.offline || x.progressive
      ? x.label
      : x.source.failed
          ? '${x.provider.title} (повторить)'
          : x.source.missing
              ? '${x.provider.title} (${_missingWhy(x.source)})'
              : x.provider.title;

  /// Player, voice and quality in one sheet: easier to hit than small menus over the video.
  void _settings() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 520),
      builder: (c) => StatefulBuilder(builder: (c, refresh) {
        final o = current;
        Widget title(String t) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Text(t, style: const TextStyle(color: AppColors.secondary, fontSize: 13, fontWeight: FontWeight.w600)),
            );
        final friends = party.active ? party.members.values.toList() : <PartyMember>[];
        Widget circle(PartyMember m, double size) => Tooltip(
              message: [m.name, m.player, m.dub, m.quality].where((x) => x.isNotEmpty).join(' · '),
              child: Container(
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: AppColors.card, width: 2)),
                child: Avatar(avatar: m.avatar, nick: m.name, uid: m.uid, size: size),
              ),
            );
        // The friends watching with [player] (its title): their circles by the row.
        Widget? who(String player, bool on) {
          final here = friends.where((m) => m.player == player).toList();
          if (here.isEmpty) return on ? const Icon(CupertinoIcons.checkmark, color: AppColors.accent, size: 20) : null;
          return Row(mainAxisSize: MainAxisSize.min, children: [
            for (final m in here.take(4)) Padding(padding: const EdgeInsets.only(left: 2), child: circle(m, 22)),
            if (on) const Padding(padding: EdgeInsets.only(left: 8), child: Icon(CupertinoIcons.checkmark, color: AppColors.accent, size: 20)),
          ]);
        }

        Widget item(String label, bool on, VoidCallback tap, {String? player}) => ListTile(
              dense: true,
              title: Text(label),
              trailing: player != null ? who(player, on) : on ? const Icon(CupertinoIcons.checkmark, color: AppColors.accent, size: 20) : null,
              onTap: () {
                Navigator.pop(c);
                tap();
              },
            );
        final children = <Widget>[];
        if (friends.isNotEmpty) {
          children.add(title('В КОМНАТЕ'));
          for (final m in friends) {
            final what = [m.player, m.dub, m.quality].where((x) => x.isNotEmpty).join(' · ');
            children.add(ListTile(
              dense: true,
              leading: circle(m, 34),
              title: Text(m.name),
              subtitle: Text(what.isEmpty ? 'ещё не включил видео' : what,
                  style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
              trailing: PingBars(m),
            ));
          }
        }
        final d = _dl;
        if (o != null && !o.offline) {
          children.add(ListTile(
            dense: true,
            leading: Icon(
              d?.state == DownloadState.done ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.arrow_down_circle,
              color: d?.state == DownloadState.done ? Colors.greenAccent : AppColors.accent,
            ),
            title: Text(d == null || d.state == DownloadState.failed
                ? (widget.episodes.length > 1 ? 'Скачать эту серию' : 'Скачать фильм')
                : d.state == DownloadState.done
                    ? 'Скачано'
                    : 'Скачивается: ${(d.progress * 100).round()}%'),
            subtitle: const Text('Потом видео пойдёт с устройства, без задержек в комнате',
                style: TextStyle(color: AppColors.secondary, fontSize: 12)),
            onTap: d == null || d.state == DownloadState.failed
                ? () {
                    Navigator.pop(c);
                    _download();
                  }
                : null,
          ));
        }
        if (widget.episodes.length > 1) {
          children.add(title('СЕРИЯ'));
          children.add(Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              Expanded(
                child: TextButton.icon(
                  onPressed: index > 0
                      ? () {
                          Navigator.pop(c);
                          _go(index - 1);
                        }
                      : null,
                  icon: const Icon(CupertinoIcons.backward_end_fill, size: 18),
                  label: const Text('Предыдущая'),
                ),
              ),
              Expanded(
                child: TextButton.icon(
                  onPressed: index + 1 < widget.episodes.length
                      ? () {
                          Navigator.pop(c);
                          _go(index + 1);
                        }
                      : null,
                  icon: const Icon(CupertinoIcons.forward_end_fill, size: 18),
                  label: const Text('Следующая'),
                ),
              ),
            ]),
          ));
        }
        if (options.length > 1) {
          children.add(title('ПЛЕЕР'));
          for (final x in _playerRows) {
            children.add(item(_playerLabel(x), x == o, () => _choose(x), player: x.offline || x.progressive ? null : x.provider.title));
          }
        }
        if (o != null && o.provider == Provider.alloha && !o.offline && !o.source.placeholder) {
          final dubs = o.source.dubs;
          if (dubs.length > 1) {
            children.add(title('ОЗВУЧКА'));
            for (var i = 0; i < dubs.length; i++) {
              children.add(item(dubs[i].name, i == o.dub, () => _acdn(i)));
            }
          }
          if (_acdnHeights.length > 1) {
            children.add(title('КАЧЕСТВО'));
            for (final h in _acdnHeights) {
              children.add(item('${h}p', h == _acdnHeight, () => _acdnQuality(h)));
            }
          }
        }
        if (o != null && o.provider == Provider.collaps && !o.offline && o.source.dubs.length > 1) {
          final dubs = o.source.dubs;
          children.add(title('ОЗВУЧКА'));
          for (var i = 0; i < dubs.length; i++) {
            children.add(item(dubs[i].name, i == o.dub, () => _ccdn(i)));
          }
        }
        if (o != null && o.provider == Provider.kinoton && !o.offline) {
          final dubs = o.source.dubs;
          if (dubs.length > 1) {
            children.add(title('ОЗВУЧКА'));
            for (var i = 0; i < dubs.length; i++) {
              children.add(item(dubs[i].name, i == o.dub, () => _kinoton(dub: i)));
            }
          }
          final variants = options.where((x) => x.provider == o.provider && x.height != null).toList();
          if (variants.map((x) => x.height).toSet().length > 1) {
            children.add(title('КАЧЕСТВО'));
            final seenHeights = <int>{};
            for (final x in variants) {
              if (!seenHeights.add(x.height!)) continue;
              children.add(item('${x.height}p', x.height == o.height, () => _kinoton(height: x.height)));
            }
          }
        } else {
          if (o != null && o.provider == Provider.torrent && !o.offline) {
            // The qualities the found releases come in; the one playing is marked.
            final qs = TorrentAuto.qualities(widget.media, episode.season);
            final now = _torrent == null ? null : TorrentAuto.qualityOf[_torrent!.hash];
            if (qs.length > 1) {
              children.add(title('КАЧЕСТВО'));
              for (final q in qs) {
                children.add(item(q >= 2160 ? '4K ($q p)'.replaceAll(' p', 'p') : '${q}p', q == now, () => _torrentQuality(q)));
              }
            }
          }
          final audio = _audioTracks;
          if (audio.length > 1) {
            final sel = player.state.track.audio;
            children.add(title('ОЗВУЧКА'));
            for (var i = 0; i < audio.length; i++) {
              // A dub CCDN took away but left in the file under this name.
              if (_audioName(audio[i], i, audio).trim().toLowerCase() == 'delete' && audio[i].id != sel.id) continue;
              children.add(item(_audioName(audio[i], i, audio), audio[i].id == sel.id, () {
                player.setAudioTrack(audio[i]).then((_) => _tellWatching());
                _remember(current?.provider ?? Provider.collaps, _audioName(audio[i], i, audio));
              }));
            }
          }
          // Subtitles inside the file (torrent releases carry them): off or any of them.
          if (_subs.isEmpty) {
          final subs = player.state.tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no').toList();
          if (subs.isNotEmpty) {
            final sel = player.state.track.subtitle;
            children.add(title('СУБТИТРЫ'));
            children.add(item('Выкл', sel.id == 'no' || !subs.any((t) => t.id == sel.id), () {
              player.setSubtitleTrack(SubtitleTrack.no());
              refresh(() {});
            }));
            for (var i = 0; i < subs.length; i++) {
              final t = subs[i];
              final name = [t.title, t.language].whereType<String>().where((x) => x.isNotEmpty).join(' · ').ifEmpty('Субтитры ${i + 1}');
              children.add(item(name, t.id == sel.id, () {
                player.setSubtitleTrack(t);
                refresh(() {});
              }));
            }
          }
          }
          final sourceVariants = o == null || o.offline || o.progressive
              ? <_Option>[]
              : options.where((x) => x.provider == o.provider && !x.progressive && !x.source.placeholder && x.height != null).toList();
          if (o != null && o.provider != Provider.alloha && sourceVariants.map((x) => x.height).toSet().length > 1) {
            children.add(title('КАЧЕСТВО'));
            final seenHeights = <int>{};
            for (final x in sourceVariants) {
              if (!seenHeights.add(x.height!)) continue;
              children.add(item('${x.height}p', x.height == o.height, () => _choose(x)));
            }
          }
          final video = _videoTracks;
          if (video.length > 1) {
            final sel = player.state.track.video;
            String name(VideoTrack t) => '${HLS.nominalHeight(t.w ?? 0, t.h ?? 0)}p';
            final sorted = [...video]..sort((a, b) => (b.h ?? 0).compareTo(a.h ?? 0));
            final seen = <String>{};
            children.add(title('КАЧЕСТВО'));
            children.add(item('Авто', sel.id == 'auto', () {
              preferredHeight = null;
              player.setVideoTrack(VideoTrack.auto());
            }));
            for (final t in sorted.where((t) => seen.add(name(t)))) {
              children.add(item(name(t), t.id == sel.id, () {
                preferredHeight = HLS.nominalHeight(t.w ?? 0, t.h ?? 0);
                player.setVideoTrack(t);
              }));
            }
          }
        }
        final files = _subs;
        if (files.isNotEmpty) {
          children.add(title('СУБТИТРЫ'));
          children.add(item('Выкл', _subsName == null || !files.any((x) => x.name == _subsName), () => _showSubs(null)));
          for (final x in files) {
            children.add(item(x.name, x.name == _subsName, () => _showSubs(x.name)));
          }
        }
        children.add(title('КАРТИНКА'));
        children.add(Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final f in VideoFit.values)
              ChoiceChip(
                label: Text(f.title),
                selected: f == Settings.shared.videoFit,
                onSelected: (_) {
                  _setFit(f);
                  refresh(() {});
                },
              ),
          ]),
        ));
        if (Glow.supported) {
          children.add(SwitchListTile(
            dense: true,
            title: const Text('Свечение вокруг картинки'),
            value: Settings.shared.glow,
            onChanged: (v) {
              Settings.shared.setGlow(v);
              refresh(() {});
            },
          ));
        }
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 12), children: children),
          ),
        );
      }),
    );
  }

  Widget _downloadButton(ButtonStyle? style) {
    final o = current;
    final d = _dl;
    if (o != null && o.offline || d?.state == DownloadState.done) {
      return IconButton(
        style: style,
        tooltip: 'Серия скачана',
        onPressed: null,
        icon: const Icon(CupertinoIcons.checkmark_circle_fill, color: Colors.greenAccent),
      );
    }
    if (d != null && d.state != DownloadState.failed) {
      return IconButton(
        style: style,
        tooltip: 'Скачивается: ${(d.progress * 100).round()}%',
        onPressed: null,
        icon: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
              value: d.progress > 0 ? d.progress : null, strokeWidth: 2.5, color: Colors.white, backgroundColor: Colors.white24),
        ),
      );
    }
    return IconButton(
      style: style,
      tooltip: 'Скачать эту серию',
      onPressed: _download,
      icon: const Icon(CupertinoIcons.arrow_down_circle, color: Colors.white),
    );
  }

  /// The small window over the app: the picture, play or pause, back to full screen, close.
  Widget _mini() {
    Widget round(IconData icon, VoidCallback onTap, {String? tip}) => Material(
          color: Colors.black54,
          shape: const CircleBorder(),
          child: IconButton(
            tooltip: tip,
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            onPressed: onTap,
            icon: Icon(icon, color: Colors.white),
          ),
        );
    return Material(
      color: Colors.black,
      child: Stack(children: [
        Positioned.fill(child: _plainPicture()),
        Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: PlayerHost.expand)),
        if (buffering || status != null)
          const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))),
        Positioned(top: 4, right: 4, child: round(CupertinoIcons.xmark, PlayerHost.closeAndLeave, tip: party.active ? 'Закрыть и выйти из комнаты' : 'Закрыть')),
        Positioned(
          left: 4,
          bottom: 4,
          child: StreamBuilder<bool>(
            stream: player.stream.playing,
            initialData: player.state.playing,
            builder: (_, snap) => round(
              snap.data == true ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill,
              () => snap.data == true ? player.pause() : player.play(),
            ),
          ),
        ),
        Positioned(top: 4, left: 4, child: round(CupertinoIcons.arrow_up_left_arrow_down_right, PlayerHost.expand, tip: 'Развернуть')),
      ]),
    );
  }

  /// The pointer is by the buttons (the top or the bottom of the picture): they stay longer, or they
  /// went from under it while one was being aimed at.
  bool _atButtons = false;
  void _hovered(PointerHoverEvent e) {
    final at = e.position.dy < 130 || e.position.dy > MediaQuery.sizeOf(context).height - 110;
    if (at != _atButtons) setState(() => _atButtons = at);
  }

  List<Widget> _topBar() {
    final o = current;
    // Portrait phone: no room for everything, so smaller buttons and the episode arrows go
    // (episodes are still in the player menu).
    final narrow = MediaQuery.sizeOf(context).width < 560;
    final dense = narrow
        ? IconButton.styleFrom(
            minimumSize: const Size(36, 36),
            padding: const EdgeInsets.all(6),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          )
        : null;
    return [
      if (Platform.isMacOS)
        ValueListenableBuilder<double>(
          valueListenable: FloatWindow.whole,
          builder: (_, strip, _) => strip > 0 ? const Padding(padding: EdgeInsets.only(right: 8), child: MacLights()) : const SizedBox.shrink(),
        ),
      IconButton(style: dense, tooltip: 'Свернуть', icon: const Icon(CupertinoIcons.chevron_down, color: Colors.white), onPressed: PlayerHost.minimize),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(widget.media.title,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ListenableBuilder(
            listenable: _shown,
            builder: (_, _) {
              final o = current;
              return Text([if (!episode.isMovie) episode.longLabel, if (o != null) o.offline ? 'офлайн' : o.label].join(' · '),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12));
            },
          ),
        ]),
      ),
      if (index > 0 && !narrow)
        IconButton(style: dense, 
            tooltip: 'Предыдущая серия',
            icon: const Icon(CupertinoIcons.backward_end_fill, color: Colors.white),
            onPressed: () => _go(index - 1)),
      if (index + 1 < widget.episodes.length && !narrow)
        IconButton(style: dense, 
            tooltip: 'Следующая серия',
            icon: const Icon(CupertinoIcons.forward_end_fill, color: Colors.white),
            onPressed: () => _go(index + 1)),
      if (!narrow && o != null) _downloadButton(dense),
      ListenableBuilder(
        listenable: party,
        builder: (_, _) => party.active
            ? const SizedBox.shrink()
            : IconButton(
                style: dense,
                tooltip: 'Показать на телевизоре',
                icon: const Icon(CupertinoIcons.tv, color: Colors.white),
                onPressed: _toTv,
              ),
      ),
      ListenableBuilder(
        listenable: party,
        builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
          if (party.active && Voice.available)
            ListenableBuilder(
              listenable: Voice.shared,
              builder: (context, _) {
                final v = Voice.shared;
                return IconButton(style: dense, 
                  tooltip: !v.on ? 'Включить голос' : (v.muted ? 'Включить микрофон' : 'Выключить микрофон'),
                  onPressed: v.starting ? null : (v.on ? v.toggleMute : v.start),
                  icon: v.starting
                      ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : Icon(
                          !v.on ? CupertinoIcons.mic_slash : (v.muted ? CupertinoIcons.mic_slash_fill : CupertinoIcons.mic_fill),
                          color: !v.on ? Colors.white : (v.muted ? Colors.redAccent : Colors.greenAccent),
                        ),
                );
              },
            ),
          if (party.active && Voice.shared.on)
            IconButton(
              style: dense,
              tooltip: 'Громкость фильма',
              onPressed: _volumeSheet,
              icon: Icon(_filmVolume == 0 ? CupertinoIcons.speaker_slash_fill : CupertinoIcons.speaker_2_fill, color: Colors.white),
            ),
          if (party.active)
            IconButton(style: dense, 
              tooltip: 'Чат',
              onPressed: () => party.setChatOpen(!party.chatOpen),
              icon: Badge(
                isLabelVisible: party.unread > 0,
                label: Text('${party.unread}'),
                backgroundColor: AppColors.accent,
                child: const Icon(CupertinoIcons.chat_bubble_2_fill, color: Colors.white),
              ),
            ),
          IconButton(
            style: dense,
            tooltip: 'Картинка: ${Settings.shared.videoFit.title}',
            icon: const Icon(Icons.aspect_ratio, color: Colors.white),
            onPressed: () => _setFit(VideoFit.values[(Settings.shared.videoFit.index + 1) % VideoFit.values.length]),
          ),
          IconButton(style: dense, 
            tooltip: 'Смотреть вместе',
            onPressed: () => showPartySheet(context, snapshot: _snapshot),
            icon: Badge(
              isLabelVisible: party.active,
              label: Text('${party.members.length + 1}'),
              backgroundColor: party.connected ? Colors.green : Colors.orange,
              child: Icon(party.active ? CupertinoIcons.person_2_fill : CupertinoIcons.person_2, color: Colors.white),
            ),
          ),
          if (party.active) const PingBars.room(),
        ]),
      ),
      if (Orientation2.phone)
        IconButton(style: dense, 
          tooltip: 'Повернуть',
          onPressed: () {
            final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
            Orientation2.player(landscape: portrait);
          },
          icon: const Icon(CupertinoIcons.device_phone_landscape, color: Colors.white),
        ),
      if (narrow)
        IconButton(
          style: dense,
          tooltip: 'Плеер, качество, серии',
          onPressed: _settings,
          icon: const Icon(CupertinoIcons.slider_horizontal_3, color: Colors.white),
        )
      else
        TextButton.icon(
          onPressed: _settings,
          style: TextButton.styleFrom(foregroundColor: Colors.white),
          icon: const Icon(CupertinoIcons.slider_horizontal_3),
          label: ListenableBuilder(
            listenable: _shown,
            builder: (_, _) {
              final o = current;
              return Text(o == null ? 'Плеер' : (o.offline ? 'Офлайн' : o.provider.title));
            },
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (PlayerHost.pipOf(context)) {
      return ColoredBox(color: Colors.black, child: _plainPicture());
    }
    if (PlayerHost.miniOf(context)) return _mini();
    final top = _topBar();
    // The page fills the screen itself (not the library's full screen, the only one it keeps clear
    // of the notch and the home bar): the buttons and the seek bar went under them on iPhone.
    final safe = MediaQuery.paddingOf(context);
    // The picture kept off the notch and the rounded corners (and a little more on phones), unless
    // a mode to the edges is picked; the controls then sit inside the same frame.
    final fit = Settings.shared.videoFit;
    final phone = Platform.isIOS || Platform.isAndroid;
    final boxFit = switch (fit) {
      VideoFit.cover => BoxFit.cover,
      VideoFit.stretch => BoxFit.fill,
      _ => BoxFit.contain,
    };
    final inset = switch (fit) {
      VideoFit.full || VideoFit.cover || VideoFit.stretch => EdgeInsets.zero,
      _ => phone ? safe + const EdgeInsets.all(6) : safe,
    };
    final mobile = MaterialVideoControlsThemeData(
      topButtonBar: top,
      padding: inset == EdgeInsets.zero ? safe : inset,
      // The seek line ran from edge to edge, its ends under the rounded corners: kept inside,
      // with the buttons' own margin.
      seekBarMargin: const EdgeInsets.symmetric(horizontal: 20),
      seekBarThumbColor: AppColors.accent,
      seekBarPositionColor: AppColors.accent,
      seekOnDoubleTap: true,
      bufferingIndicatorBuilder: (_) => const SizedBox.shrink(),
    );
    final desktop = MaterialDesktopVideoControlsThemeData(
      // Off: any two-finger touch or drag over the picture took 5% a step, down to silence, with
      // nothing on the screen (23.12). The volume button, its slider and the arrow keys remain.
      modifyVolumeOnScroll: false,
      topButtonBar: top,
      // The usual bar with picture in picture next to full screen.
      bottomButtonBar: [
        const MaterialDesktopSkipPreviousButton(),
        const MaterialDesktopPlayOrPauseButton(),
        const MaterialDesktopSkipNextButton(),
        const MaterialDesktopVolumeButton(),
        const MaterialDesktopPositionIndicator(),
        const Spacer(),
        if (FloatWindow.supported)
          ValueListenableBuilder<bool>(
            valueListenable: FloatWindow.on,
            builder: (_, floating, _) => MaterialDesktopCustomButton(
              icon: Icon(floating ? CupertinoIcons.arrow_up_left_square : CupertinoIcons.rectangle_on_rectangle),
              onPressed: FloatWindow.toggle,
            ),
          ),
        const MaterialDesktopFullscreenButton(),
      ],
      seekBarThumbColor: AppColors.accent,
      seekBarPositionColor: AppColors.accent,
      bufferingIndicatorBuilder: (_) => const SizedBox.shrink(),
      // The pointer goes away with the controls (3 s without moving) and comes back on a move.
      hideMouseOnControlsRemoval: true,
      controlsHoverDuration: Duration(seconds: _atButtons ? 10 : 3),
    );
    return Scaffold(
      backgroundColor: Colors.black,
      body: MaterialVideoControlsTheme(
        normal: mobile,
        fullscreen: mobile,
        child: MaterialDesktopVideoControlsTheme(
          // Clear of the Mac's window buttons, which lie over the picture. Not in full screen.
          normal: Platform.isMacOS && !FloatWindow.on.value
              ? desktop.copyWith(topButtonBarMargin: const EdgeInsets.fromLTRB(16, FloatWindow.titleHeight + 6, 16, 0))
              : desktop,
          // Below the camera notch and the menu bar that comes down there.
          fullscreen: Platform.isMacOS
              ? desktop.copyWith(topButtonBarMargin: const EdgeInsets.fromLTRB(16, FloatWindow.titleHeight + 6, 16, 0))
              : desktop,
          child: Stack(children: [
            Positioned.fill(
              child: Focus(
                autofocus: Tizen.remote,
                onKeyEvent: _onRemote,
                child: FloatDrag(
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerHover: FloatWindow.supported ? _hovered : null,
                    onPointerDown: _pinchDown,
                    onPointerMove: _pinchMove,
                    onPointerUp: _pinchUp,
                    onPointerCancel: _pinchUp,
                    child: ColoredBox(
                    color: Colors.black,
                    child: ClipRect(
                     child: Transform.scale(
                      scale: _zoom,
                      child: Padding(
                      padding: inset,
                      child: Tizen.on ? FilmView(player, fit: boxFit) : Video(
                        key: _video,
                        controller: controller,
                        onEnterFullscreen: Platform.isMacOS ? FloatWindow.enterFull : defaultEnterNativeFullscreen,
                        onExitFullscreen: Platform.isMacOS ? FloatWindow.leaveFull : defaultExitNativeFullscreen,
                        // Two fingers scale the picture, not the buttons: these are scaled back.
                        // The controls (and their dimming) over the whole screen, not only the
                        // picture kept off the edges: a dark box showed over most of it (14.12).
                        controls: (state) => Transform.scale(
                          scale: 1 / _zoom,
                          child: Stack(clipBehavior: Clip.none, children: [
                            if (_fileBars != null) ...[
                              if (_zoom == 1) Positioned.fill(child: Glow(controller: controller, fit: boxFit, bars: _fileBars)),
                              Positioned.fill(
                                child: SubtitleView(controller: controller, configuration: const SubtitleViewConfiguration()),
                              ),
                            ],
                            Positioned(
                              left: -inset.left,
                              top: -inset.top,
                              right: -inset.right,
                              bottom: -inset.bottom,
                              child: AdaptiveVideoControls(state),
                            ),
                          ]),
                        ),
                        // Computers: drawn over the glow below, which would cover those in a bar.
                        subtitleViewConfiguration: SubtitleViewConfiguration(visible: !Glow.supported),
                        fit: boxFit,
                      ),
                    ),
                    ),
                    ),
                  ),
                  ),
                ),
              ),
            ),
            if (Tizen.remote) Positioned.fill(child: Tizen.on ? _tvBar() : _remoteBar()),
            if ((status != null || buffering) && error == null)
              IgnorePointer(
                child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const CircularProgressIndicator(color: Colors.white),
                    if (status != null) ...[
                      const SizedBox(height: 12),
                      Text(status!, style: const TextStyle(color: Colors.white70)),
                    ],
                  ]),
                ),
              ),
            Positioned(
              left: 16 + safe.left,
              bottom: 90 + safe.bottom,
              child: IgnorePointer(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  for (final n in _notices)
                    Container(
                      margin: const EdgeInsets.only(top: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      constraints: const BoxConstraints(maxWidth: 360),
                      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.7), borderRadius: BorderRadius.circular(10)),
                      child: Text(n.$2, style: const TextStyle(color: Colors.white, fontSize: 13)),
                    ),
                ]),
              ),
            ),
            Positioned(
              left: 16 + safe.left,
              right: 16 + safe.right,
              bottom: 118 + safe.bottom,
              child: IgnorePointer(
                child: ListenableBuilder(
                  listenable: Listenable.merge([Recognizer.shared, SoundtrackPlayer.shared]),
                  builder: (_, _) {
                    final heard = Recognizer.shared.current;
                    final ost = SoundtrackPlayer.shared.current;
                    final line = heard?.line ?? (ost == null ? null : (ost.artist.isNotEmpty ? '${ost.artist} - ${ost.title}' : ost.title));
                    if (line == null) return const SizedBox.shrink();
                    return Align(
                      alignment: Alignment.bottomLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        constraints: const BoxConstraints(maxWidth: 420),
                        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.8), borderRadius: BorderRadius.circular(10)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(heard != null ? CupertinoIcons.waveform : CupertinoIcons.music_note, color: AppColors.accent, size: 15),
                          const SizedBox(width: 8),
                          Flexible(child: Text(line, style: const TextStyle(color: Colors.white, fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis)),
                        ]),
                      ),
                    );
                  },
                ),
              ),
            ),
            if (_intro != null)
              Positioned(
                right: 24,
                bottom: 96 + safe.bottom,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(backgroundColor: Colors.white.withValues(alpha: 0.92), foregroundColor: Colors.black),
                  onPressed: () => _skipIntro(_intro!),
                  icon: const Icon(CupertinoIcons.forward_fill, size: 18),
                  label: const Text('Пропустить заставку'),
                ),
              ),
            if (_rating)
              Positioned(
                right: 16 + safe.right,
                bottom: 96 + safe.bottom,
                width: min(360, MediaQuery.sizeOf(context).width - 32),
                child: _rateCard(),
              ),
            if (party.active && party.waitingFor.isNotEmpty && started)
              Positioned(
                top: 70 + safe.top,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(14)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent)),
                        const SizedBox(width: 10),
                        Text('Ждём: у ${party.waitingFor.map((m) => m.name).join(', ')} загружается видео',
                            style: const TextStyle(color: Colors.white)),
                      ]),
                    ),
                  ),
                ),
              ),
            if (_otherFilm != null)
              Positioned(
                top: 70 + safe.top,
                left: 0,
                right: 0,
                child: Center(
                  child: Material(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(14),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Flexible(child: Text('В комнате включили «${_otherFilm!.title}»', style: const TextStyle(color: Colors.white))),
                        TextButton(
                          onPressed: () {
                            final s = _otherFilm!;
                            Navigator.of(context).pushReplacement(
                                MaterialPageRoute(fullscreenDialog: true, builder: (_) => PartyLoader(state: s)));
                          },
                          child: const Text('Перейти'),
                        ),
                        IconButton(
                          icon: const Icon(CupertinoIcons.xmark, size: 16, color: Colors.white70),
                          onPressed: () => setState(() => _otherFilm = null),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: (MediaQuery.sizeOf(context).width * 0.42).clamp(260.0, 360.0),
              child: ListenableBuilder(
                listenable: party,
                builder: (context, _) => !party.active || !party.chatOpen
                    ? const SizedBox.shrink()
                    : PartyChat(onClose: () => party.setChatOpen(false)),
              ),
            ),
            if (error != null)
              Center(
                child: Container(
                  margin: const EdgeInsets.all(24),
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(16)),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
                    const SizedBox(height: 12),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      FilledButton(onPressed: () => _openEpisode(), child: const Text('Повторить')),
                      const SizedBox(width: 8),
                      OutlinedButton(onPressed: PlayerHost.closeAndLeave, child: const Text('Закрыть')),
                    ]),
                    TextButton(
                      onPressed: () => openFeedback(context, FeedbackKind.bug,
                          details: 'Не играет: ${widget.media.title}${episode.isMovie ? '' : ', ${episode.longLabel}'}\n${widget.media.url}\nОшибка: $error'),
                      child: const Text('Сообщить о проблеме', style: TextStyle(color: Colors.white70)),
                    ),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

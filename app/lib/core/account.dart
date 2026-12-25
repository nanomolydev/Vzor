import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diag.dart';
import 'library.dart';

/// Which Supabase project the account and sync live in: the shared Vzor one or the user's own.
class Supabase {
  static const defaultUrl = 'https://fpzaiysqbblkdtryqzle.supabase.co';
  static const defaultKey = 'sb_publishable_KTPlIsSo97VV11Dw10UggQ_YqwNTHm8';

  static String _url = defaultUrl;
  static String _key = defaultKey;

  static String get url => _url;
  static String get anonKey => _key;
  static bool get isCustom => _url != defaultUrl;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final u = prefs.getString('backend.url'), k = prefs.getString('backend.key');
    if (u != null && k != null && u.isNotEmpty && k.isNotEmpty) {
      _url = u;
      _key = k;
    }
  }

  /// Accepts "https://xyz.supabase.co", a bare project ref, or a dashboard link with the ref in it.
  static String? normalize(String input) {
    var s = input.trim();
    if (s.isEmpty) return null;
    final ref = RegExp(r'^[a-z0-9]{20}$');
    if (ref.hasMatch(s)) return 'https://$s.supabase.co';
    final dash = RegExp(r'supabase\.com/dashboard/project/([a-z0-9]{20})').firstMatch(s);
    if (dash != null) return 'https://${dash.group(1)}.supabase.co';
    if (!s.startsWith('http')) s = 'https://$s';
    final uri = Uri.tryParse(s);
    if (uri == null || uri.host.isEmpty) return null;
    return '${uri.scheme}://${uri.host}${uri.hasPort && uri.port != 443 && uri.port != 80 ? ':${uri.port}' : ''}';
  }

  /// Checks that the project answers and has the sync table; null means ready, otherwise the problem.
  static Future<String?> probe(String url, String key) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    Future<(int, String)> get(String path) async {
      final req = await client.getUrl(Uri.parse('$url$path'));
      req.headers.set('apikey', key);
      final r = await req.close().timeout(const Duration(seconds: 15));
      return (r.statusCode, await r.transform(utf8.decoder).join());
    }

    try {
      final (a, _) = await get('/auth/v1/settings');
      if (a == 401 || a == 403) return 'Ключ не подходит. Нужен publishable (anon) ключ из Settings → API Keys.';
      if (a != 200) return 'Сервер ответил $a. Проверь адрес проекта.';
      final (t, body) = await get('/rest/v1/user_data?select=user_id&limit=1');
      if (t == 404 || body.contains('42P01') || body.contains('PGRST205')) {
        return 'Таблица не создана. Выполни supabase/setup.sql в SQL Editor своего проекта.';
      }
      if (t < 200 || t >= 300) return 'Таблица user_data ответила $t: ${body.length > 120 ? body.substring(0, 120) : body}';
      return null;
    } on SocketException {
      return 'Не удаётся подключиться. Проверь адрес и интернет.';
    } on TimeoutException {
      return 'Сервер не отвечает.';
    } catch (e) {
      return 'Ошибка: $e';
    } finally {
      client.close();
    }
  }

  /// Switches servers. The session belongs to the old one, so it ends; local data stays and is
  /// uploaded to the new server after signing in there.
  static Future<void> use(String? url, String? key) async {
    final prefs = await SharedPreferences.getInstance();
    if (url == null || key == null) {
      _url = defaultUrl;
      _key = defaultKey;
      await prefs.remove('backend.url');
      await prefs.remove('backend.key');
    } else {
      _url = url;
      _key = key;
      await prefs.setString('backend.url', url);
      await prefs.setString('backend.key', key);
    }
    Diag.log('account', 'backend', {'custom': isCustom});
    Account.shared.signOut();
  }
}

class AuthSession {
  AuthSession({required this.accessToken, required this.refreshToken, required this.expiresAt, required this.userID, required this.email});
  final String accessToken, refreshToken, userID, email;
  final DateTime expiresAt;

  Map<String, dynamic> toJson() => {
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'expiresAt': expiresAt.toIso8601String(),
        'userID': userID,
        'email': email,
      };

  static AuthSession? fromJson(Object? j) {
    if (j is! Map) return null;
    try {
      return AuthSession(
        accessToken: j['accessToken'],
        refreshToken: j['refreshToken'],
        expiresAt: DateTime.parse(j['expiresAt']),
        userID: j['userID'],
        email: j['email'] ?? '',
      );
    } catch (_) {
      return null;
    }
  }
}

class AccountError implements Exception {
  AccountError(this.code, this.message);
  final int code;
  final String message;

  /// The server is overloaded or unreachable: worth waiting and retrying, not a real failure.
  bool get transient =>
      code == 429 || code >= 500 || message == 'Облако долго не отвечает' || message == 'Нет связи с облаком';

  @override
  String toString() {
    final m = message.toLowerCase();
    if (code == -1) return message;
    if (m.contains('invalid login') || m.contains('invalid_credentials')) return 'Неверная почта или пароль';
    if (m.contains('already registered') || m.contains('user_already_exists')) return 'Такой аккаунт уже есть, просто войди';
    if (m.contains('email not confirmed') || m.contains('email_not_confirmed')) {
      return 'Почта не подтверждена';
    }
    if (m.contains('password')) return 'Пароль слишком простой: нужно минимум 6 символов';
    if (m.contains('rate limit') || code == 429) return 'Слишком много попыток, подожди минуту';
    return message.isEmpty ? 'Ошибка сервера ($code)' : 'Ошибка сервера ($code): ${message.length > 120 ? message.substring(0, 120) : message}';
  }
}

/// What lives in the cloud: the same JSON shape the iOS app writes, so both apps share one account.
class SyncPayload {
  SyncPayload({required this.history, required this.progress, required this.library, required this.tombstones});
  List<WatchEntry> history;
  Map<String, EpisodeProgress> progress;
  Map<String, LibraryEntry> library;
  Map<String, double> tombstones;

  static SyncPayload local() => SyncPayload(
        history: List.of(WatchHistory.shared.entries),
        progress: Map.of(WatchHistory.shared.progress),
        // Copies, not the entries themselves: Library.set changes an entry in place, and a shared
        // object made an edit during a sync invisible to the "edited while we waited" check, so
        // the cloud's older status came back over it (status changes in Моё did not stick).
        library: {for (final e in Library.shared.entries.entries) e.key: LibraryEntry.fromJson(e.value.toJson())!},
        tombstones: Map.of(Tombstones.all),
      );

  Map<String, dynamic> toJson() => {
        'history': history.map((e) => e.toJson()).toList(),
        'progress': progress.map((k, v) => MapEntry(k, v.toJson())),
        'library': library.map((k, v) => MapEntry(k, v.toJson())),
        'tombstones': tombstones,
      };

  static SyncPayload fromJson(Map j) => SyncPayload(
        history: (j['history'] as List? ?? const []).map(WatchEntry.fromJson).whereType<WatchEntry>().toList(),
        progress: {
          for (final e in (j['progress'] as Map? ?? const {}).entries)
            if (EpisodeProgress.fromJson(e.value) case final v?) '${e.key}': v
        },
        library: {
          for (final e in (j['library'] as Map? ?? const {}).entries)
            if (LibraryEntry.fromJson(e.value) case final v?) '${e.key}': v
        },
        tombstones: {for (final e in (j['tombstones'] as Map? ?? const {}).entries) '${e.key}': (e.value as num).toDouble()},
      );

  /// [a] is this device, [b] the cloud. On a tie the cloud wins, so devices settle instead of overwriting each other.
  static SyncPayload merge(SyncPayload a, SyncPayload b) {
    final tomb = Map<String, double>.of(a.tombstones);
    b.tombstones.forEach((k, v) => tomb[k] = max(tomb[k] ?? v, v));

    final hist = <String, WatchEntry>{};
    for (final e in a.history) {
      if (ms(hist[e.id]?.updated) < ms(e.updated)) hist[e.id] = e;
    }
    for (final e in b.history) {
      if (ms(hist[e.id]?.updated) <= ms(e.updated)) hist[e.id] = e;
    }
    final history = hist.values.where((e) => tomb['h:${e.id}'] == null || ms(tomb['h:${e.id}']) < ms(e.updated)).toList()
      ..sort((x, y) => ms(x.updated) != ms(y.updated) ? y.updated.compareTo(x.updated) : x.id.compareTo(y.id));

    final progress = Map<String, EpisodeProgress>.of(a.progress);
    b.progress.forEach((k, v) {
      final mine = progress[k];
      final (newer, older) = ms(mine?.updated) <= ms(v.updated) ? (v, mine) : (mine!, v);
      // An app that doesn't count viewings yet leaves them out when it writes: kept from the other side.
      progress[k] = newer.times == null && older?.times != null ? newer.withViewings(older!) : newer;
    });
    progress.removeWhere((k, v) => tomb['p:$k'] != null && ms(tomb['p:$k']) >= ms(v.updated));

    final library = Map<String, LibraryEntry>.of(a.library);
    b.library.forEach((k, v) {
      final mine = library[k];
      final (newer, older) = ms(mine?.updated) <= ms(v.updated) ? (v, mine) : (mine!, v);
      // The same for the viewer's own mark.
      library[k] = newer.stars == null && older?.stars != null ? newer.withStars(older!.stars) : newer;
    });
    library.removeWhere((k, v) => tomb['l:$k'] != null && ms(tomb['l:$k']) >= ms(v.updated));

    final cutoff = nowRef() - 60 * 24 * 3600;
    tomb.removeWhere((k, v) => v <= cutoff);
    return SyncPayload(history: history.take(300).toList(), progress: progress, library: library, tombstones: tomb);
  }

  /// Order- and digit-insensitive form, to tell whether anything actually changed.
  String fingerprint() {
    Object? canon(Object? v) {
      if (v is Map) {
        final keys = v.keys.map((k) => '$k').toList()..sort();
        return {for (final k in keys) k: canon(v[k])};
      }
      if (v is List) return v.map(canon).toList();
      if (v is double) return (v * 1000).round();
      if (v is int) return v * 1000;
      return v;
    }

    return jsonEncode(canon(toJson()));
  }
}

class Account extends ChangeNotifier {
  Account._();
  static final shared = Account._();

  AuthSession? session;
  bool syncing = false;
  DateTime? lastSync;
  String? error;
  String? cloudSummary;

  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  Timer? _pending;
  Timer? _ticker;
  Future<void>? _running;
  bool _rerun = false;

  /// Cloud row stamp and local fingerprint at the last full sync: if neither moved, only the
  /// stamp is fetched, not the whole library (keeps the shared server light).
  String? _stamp;
  String? _syncedFingerprint;

  /// Backoff while the server is overloaded: automatic syncs wait in line, manual ones go through.
  DateTime? busyUntil;
  int _failures = 0;

  File get _sessionFile => File('${DiskStore.dir.path}/.session.json');

  Future<void> load() async {
    await Supabase.load();
    try {
      if (_sessionFile.existsSync()) session = AuthSession.fromJson(jsonDecode(_sessionFile.readAsStringSync()));
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    final t = prefs.getString('account.lastSync');
    if (t != null) lastSync = DateTime.tryParse(t);
    Library.shared.onChange = scheduleSync;
    WatchHistory.shared.onChange = scheduleSync;
  }

  void startPeriodicSync() {
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      // With Realtime up, other devices announce their changes, so polling can be rare.
      final last = lastSync;
      final every = Realtime.shared.joined ? const Duration(minutes: 3) : const Duration(seconds: 60);
      if (last != null && DateTime.now().difference(last) < every) return;
      syncNow();
    });
  }

  void stopPeriodicSync() {
    _ticker?.cancel();
    _ticker = null;
    Realtime.shared.disconnect();
  }

  Future<bool> signIn(String email, String password) =>
      _authenticate('/auth/v1/token?grant_type=password', email, password);

  /// Email waiting for its confirmation code after sign-up.
  String? pendingEmail;
  String? _pendingPassword;

  Future<bool> signUp(String email, String password) => _authenticate('/auth/v1/signup', email, password);

  /// Confirms the address with the 6-digit code from the email, then signs in.
  Future<bool> verifyCode(String code) async {
    final email = pendingEmail;
    if (email == null) return false;
    error = null;
    notifyListeners();
    try {
      final r = await _call('/auth/v1/verify', 'POST', {'type': 'email', 'email': email, 'token': code.trim()});
      final s = _parseSession(r, email);
      if (s == null) {
        // Confirmed but no session in the reply: sign in with the password we still hold.
        final pw = _pendingPassword;
        if (pw == null) throw AccountError(-1, 'Почта подтверждена, теперь войди');
        return await _authenticate('/auth/v1/token?grant_type=password', email, pw);
      }
      _signedIn(s);
      return true;
    } catch (e) {
      final m = _say(e);
      error = m.contains('expired') || m.contains('invalid') || m.contains('403') ? 'Код неверный или устарел' : m;
      notifyListeners();
      return false;
    }
  }

  Future<void> resendCode() async {
    final email = pendingEmail;
    if (email == null) return;
    try {
      await _call('/auth/v1/resend', 'POST', {'type': 'signup', 'email': email});
      error = 'Письмо отправлено ещё раз';
    } catch (e) {
      error = _say(e);
    }
    notifyListeners();
  }

  void cancelPending() {
    pendingEmail = null;
    _pendingPassword = null;
    error = null;
    notifyListeners();
  }

  void signOut() {
    _pending?.cancel();
    Realtime.shared.disconnect();
    session = null;
    try {
      _sessionFile.deleteSync();
    } catch (_) {}
    lastSync = null;
    cloudSummary = null;
    _stamp = null;
    _syncedFingerprint = null;
    busyUntil = null;
    _failures = 0;
    error = null;
    notifyListeners();
  }

  void scheduleSync() {
    if (session == null) return;
    _pending?.cancel();
    _pending = Timer(const Duration(milliseconds: 2500), syncNow);
  }

  /// Runs a sync; a call during a running one makes it repeat once more afterwards.
  Future<void> syncNow({bool force = false}) async {
    if (session == null) return;
    final wait = busyUntil;
    if (!force && wait != null && DateTime.now().isBefore(wait)) return;
    if (_running != null) {
      _rerun = true;
      return _running;
    }
    final c = Completer<void>();
    _running = c.future;
    syncing = true;
    notifyListeners();
    try {
      do {
        _rerun = false;
        await _syncOnce();
      } while (_rerun && session != null);
    } finally {
      syncing = false;
      _running = null;
      c.complete();
      notifyListeners();
    }
  }

  Future<void> _syncOnce() async {
    final s = session;
    if (s == null) return;
    try {
      final token = await _validToken();
      if (await _unchanged(token, s.userID)) {
        _ok();
        Realtime.shared.connect(s.userID, token);
        return;
      }
      for (var attempt = 1;; attempt++) {
        final remote = await _fetchRemote(token, s.userID);
        final local = SyncPayload.local();
        final merged = remote.payload == null ? local : SyncPayload.merge(local, remote.payload!);
        final changed = remote.payload == null || remote.payload!.fingerprint() != merged.fingerprint();
        if (!changed) _stamp = remote.stamp;
        if (changed) {
          final stamp = await _upload(merged, token, s.userID, remote.stamp, remote.exists);
          _stamp = stamp;
          if (stamp == null) {
            Diag.log('account', 'upload-conflict', {'attempt': attempt});
            if (attempt < 4) continue;
            throw AccountError(-1, 'Облако меняется другим устройством, попробую позже');
          }
        }
        // Edits made while we waited on the network must survive.
        final now = SyncPayload.local();
        final edited = now.fingerprint() != local.fingerprint();
        final result = edited ? SyncPayload.merge(now, merged) : merged;
        // Not run again for that by itself: a saved edit asks for its own sync (onChange), and the
        // position the player moves on in memory every 5 s made this upload the whole library
        // (118 KB) every 5 s while a video was open, and redraw the home screen each time.
        WatchHistory.shared.replace(result.history, result.progress);
        Library.shared.replace(result.library);
        Tombstones.replace(result.tombstones);
        if (changed) Realtime.shared.notifyChanged();
        Realtime.shared.connect(s.userID, token);
        _syncedFingerprint = edited ? null : result.fingerprint();
        _ok();
        final watched = result.progress.values.where((p) => p.watched).length;
        cloudSummary = 'В облаке: ${result.library.length} в «Моё», ${result.history.length} в истории, $watched просмотренных серий';
        Diag.log('account', 'synced', {
          'library': result.library.length,
          'history': result.history.length,
          'uploaded': changed,
          'remoteLibrary': remote.payload?.library.length ?? -1,
          'localLibrary': local.library.length,
          'user': s.userID.substring(0, 8),
        });
        return;
      }
    } catch (e) {
      if (e is AccountError && e.transient) {
        _failures++;
        final secs = min(600, 30 * pow(2, _failures - 1).toInt()) + Random().nextInt(15);
        busyUntil = DateTime.now().add(Duration(seconds: secs));
        error = _failures < 2
            ? '$e, повторю через $secs с'
            : 'Сервер синхронизации ${Supabase.isCustom ? '' : 'сейчас '}загружен, ты в очереди: повтор через ${(secs / 60).ceil()} мин';
      } else {
        error = _say(e);
      }
      Diag.log('account', 'sync-failed', {'error': '$e', 'failures': _failures});
    }
  }

  void _ok() {
    lastSync = DateTime.now();
    SharedPreferences.getInstance().then((p) => p.setString('account.lastSync', lastSync!.toIso8601String()));
    error = null;
    busyUntil = null;
    _failures = 0;
  }

  /// Cheap check: nothing changed here since the last full sync and the cloud row has the same stamp.
  Future<bool> _unchanged(String token, String uid) async {
    final stamp = _stamp, fp = _syncedFingerprint;
    if (stamp == null || fp == null || SyncPayload.local().fingerprint() != fp) return false;
    final r = await _raw('/rest/v1/user_data?select=updated_at&user_id=eq.$uid', 'GET', null, token);
    if (r.status < 200 || r.status >= 300) throw AccountError(r.status, r.body);
    final rows = jsonDecode(r.body);
    return rows is List && rows.isNotEmpty && (rows.first as Map)['updated_at'] == stamp;
  }

  /// A device whose clock is off (common on TV boxes) refuses every server's certificate: said in
  /// words instead of "CERTIFICATE_VERIFY_FAILED" (25.12).
  static String _say(Object e) {
    final m = '$e';
    return m.contains('certificate is not yet valid') || m.contains('certificate has expired')
        ? 'На устройстве сбиты дата и время, поэтому сервер не открывается. Поправь их в настройках устройства и попробуй ещё раз'
        : m;
  }

  Future<bool> _authenticate(String path, String email, String password) async {
    error = null;
    notifyListeners();
    try {
      final r = await _call(path, 'POST', {'email': email, 'password': password});
      final s = _parseSession(r, email);
      if (s == null) {
        pendingEmail = email;
        _pendingPassword = password;
        notifyListeners();
        return false;
      }
      _signedIn(s);
      return true;
    } catch (e) {
      final m = _say(e);
      if (m.contains('Почта не подтверждена')) {
        pendingEmail = email;
        _pendingPassword = password;
        error = null;
      } else {
        error = m;
      }
      notifyListeners();
      return false;
    }
  }

  void _signedIn(AuthSession s) {
    pendingEmail = null;
    _pendingPassword = null;
    error = null;
    _store(s);
    notifyListeners();
    syncNow();
    startPeriodicSync();
  }

  void _store(AuthSession s) {
    session = s;
    try {
      _sessionFile.writeAsStringSync(jsonEncode(s.toJson()));
    } catch (_) {}
  }

  AuthSession? _parseSession(Map<String, dynamic> j, String email) {
    final access = j['access_token'], refresh = j['refresh_token'], user = j['user'];
    if (access is! String || refresh is! String || user is! Map || user['id'] is! String) return null;
    final expires = (j['expires_in'] as num?)?.toDouble() ?? 3600;
    return AuthSession(
      accessToken: access,
      refreshToken: refresh,
      expiresAt: DateTime.now().add(Duration(seconds: (expires - 60).round())),
      userID: user['id'],
      email: user['email'] ?? email,
    );
  }

  Future<String> _validToken() async {
    final s = session;
    if (s == null) throw AccountError(-1, 'Ты не вошёл в аккаунт');
    if (s.expiresAt.isAfter(DateTime.now())) return s.accessToken;
    final j = await _call('/auth/v1/token?grant_type=refresh_token', 'POST', {'refresh_token': s.refreshToken});
    final fresh = _parseSession(j, s.email);
    if (fresh == null) {
      signOut();
      throw AccountError(-1, 'Сессия истекла, войди снова');
    }
    _store(fresh);
    return fresh.accessToken;
  }

  Future<({SyncPayload? payload, String? stamp, bool exists})> _fetchRemote(String token, String uid) async {
    final r = await _raw('/rest/v1/user_data?select=data,updated_at&user_id=eq.$uid', 'GET', null, token);
    if (r.status < 200 || r.status >= 300) throw AccountError(r.status, r.body);
    final rows = jsonDecode(r.body);
    if (rows is! List || rows.isEmpty) return (payload: null, stamp: null, exists: false);
    final row = rows.first as Map;
    final stamp = row['updated_at'] as String?;
    final data = row['data'];
    if (data is! Map || data.isEmpty) return (payload: null, stamp: stamp, exists: true);
    try {
      return (payload: SyncPayload.fromJson(data), stamp: stamp, exists: true);
    } catch (e) {
      Diag.log('account', 'remote-decode-failed', {'error': '$e'});
      throw AccountError(-1, 'Не удалось прочитать данные из облака, они не перезаписаны');
    }
  }

  /// Writes only if nobody changed the cloud copy since we read it. Returns the new stamp; null means we lost a race.
  Future<String?> _upload(SyncPayload p, String token, String uid, String? previous, bool exists) async {
    final now = DateTime.now().toUtc().toIso8601String();
    final ({int status, String body}) r;
    if (exists) {
      var path = '/rest/v1/user_data?user_id=eq.$uid';
      if (previous != null) path += '&updated_at=eq.${Uri.encodeQueryComponent(previous)}';
      r = await _raw(path, 'PATCH', {'data': p.toJson(), 'updated_at': now}, token, {'Prefer': 'return=representation'});
    } else {
      r = await _raw('/rest/v1/user_data', 'POST', [
        {'user_id': uid, 'data': p.toJson(), 'updated_at': now}
      ], token, {'Prefer': 'return=representation'});
    }
    Diag.log('account', 'upload', {'status': r.status, 'bytes': r.body.length, 'patch': exists});
    if (r.status == 409) return null;
    if (r.status < 200 || r.status >= 300) throw AccountError(r.status, r.body);
    final rows = jsonDecode(r.body);
    if (rows is! List || rows.isEmpty) return null;
    return '${(rows.first as Map)['updated_at'] ?? now}';
  }

  Future<Map<String, dynamic>> _call(String path, String method, Object? body) async {
    final r = await _raw(path, method, body, null);
    Map<String, dynamic> j = {};
    try {
      j = (jsonDecode(r.body) as Map).cast<String, dynamic>();
    } catch (_) {}
    if (r.status < 200 || r.status >= 300) {
      final msg = j['error_description'] ?? j['msg'] ?? j['message'] ?? j['error_code'] ?? j['error'];
      throw AccountError(r.status, '${msg ?? ''}');
    }
    return j;
  }

  /// The public link to this account's "Моё" (supabase/share.sql): its code and the name shown
  /// on the page, or null when there is none. Only on the shared server: the page reads that one.
  static const sharePage = 'https://nanomolydev.github.io/Vzor/u/';
  static String shareLink(String code) => '$sharePage?c=$code';

  Future<({String code, String name})?> share() async {
    final s = session;
    if (s == null) throw AccountError(-1, 'Ты не вошёл в аккаунт');
    final token = await _validToken();
    final r = await _raw('/rest/v1/shares?select=code,name&user_id=eq.${s.userID}', 'GET', null, token);
    if (r.status < 200 || r.status >= 300) throw AccountError(r.status, r.body);
    final rows = jsonDecode(r.body);
    if (rows is! List || rows.isEmpty) return null;
    final row = rows.first as Map;
    return (code: '${row['code']}', name: '${row['name'] ?? ''}');
  }

  /// Makes the link (or gives the one there is). Syncs first, so the page shows what is here now.
  Future<({String code, String name})> startSharing(String name) async {
    final s = session;
    if (s == null) throw AccountError(-1, 'Ты не вошёл в аккаунт');
    final have = await share();
    if (have != null) return have;
    await syncNow(force: true);
    final token = await _validToken();
    const abc = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rnd = Random.secure();
    for (var i = 0; i < 3; i++) {
      final code = List.generate(8, (_) => abc[rnd.nextInt(abc.length)]).join();
      final r = await _raw('/rest/v1/shares', 'POST', {'code': code, 'user_id': s.userID, 'name': name}, token,
          {'Prefer': 'return=minimal'});
      if (r.status >= 200 && r.status < 300) {
        Diag.log('account', 'share-on', {});
        return (code: code, name: name);
      }
      // Someone else's code (a clash) is tried again; anything else is the answer.
      if (r.status != 409) throw AccountError(r.status, r.body);
    }
    throw AccountError(-1, 'Не удалось создать ссылку, попробуй ещё раз');
  }

  Future<void> renameShare(String name) async {
    final s = session;
    if (s == null) return;
    final token = await _validToken();
    final r = await _raw('/rest/v1/shares?user_id=eq.${s.userID}', 'PATCH', {'name': name}, token, {'Prefer': 'return=minimal'});
    if (r.status < 200 || r.status >= 300) throw AccountError(r.status, r.body);
  }

  /// The link stops working; a new one (another code) can be made later.
  Future<void> stopSharing() async {
    final s = session;
    if (s == null) return;
    final token = await _validToken();
    final r = await _raw('/rest/v1/shares?user_id=eq.${s.userID}', 'DELETE', null, token, {'Prefer': 'return=minimal'});
    if (r.status < 200 || r.status >= 300) throw AccountError(r.status, r.body);
    Diag.log('account', 'share-off', {});
  }

  /// A request to the server for other parts of the app (profiles, comments): signed in when
  /// there is a session, as a guest otherwise. [bytes] go as they are (a picture), else [body] as JSON.
  Future<({int status, String body})> api(String path, String method,
      {Object? body, List<int>? bytes, Map<String, String> headers = const {}, bool needSession = false}) async {
    String? token;
    if (session != null) {
      token = await _validToken();
    } else if (needSession) {
      throw AccountError(-1, 'Войди в аккаунт');
    }
    return _raw(path, method, bytes ?? body, token, headers);
  }

  Future<({int status, String body})> _raw(String path, String method, Object? body, String? token,
      [Map<String, String> extra = const {}]) async {
    try {
      final req = await _http.openUrl(method, Uri.parse('${Supabase.url}$path')).timeout(const Duration(seconds: 20));
      req.headers.set('apikey', Supabase.anonKey);
      if (token != null) req.headers.set('Authorization', 'Bearer $token');
      req.headers.contentType = ContentType.json;
      extra.forEach(req.headers.set);
      if (body is List<int>) {
        req.add(body);
      } else if (body != null) {
        req.add(utf8.encode(jsonEncode(body)));
      }
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final text = await resp.transform(utf8.decoder).join();
      return (status: resp.statusCode, body: text);
    } on TimeoutException {
      throw AccountError(-1, 'Облако долго не отвечает');
    } on SocketException {
      throw AccountError(-1, 'Нет связи с облаком');
    }
  }
}

/// Supabase Realtime broadcast channel: devices of one account ping each other on changes.
class Realtime {
  Realtime._();
  static final shared = Realtime._();

  WebSocket? _ws;
  Timer? _heartbeat;
  Timer? _reconnect;
  String? _uid;
  String _topic = '';
  int _ref = 0;
  bool _joined = false;
  int _beats = 0;
  int _attempts = 0;

  bool get joined => _joined;
  String deviceID = '';

  /// Filled by the transfer server: how other devices reach this one. Returns name, host, port.
  (String, String, int, List<String>) Function()? deviceInfo;
  void Function(String device, String name, List<String> hosts, int port)? onDevice;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    deviceID = prefs.getString('sync.device') ?? '';
    if (deviceID.isEmpty) {
      final r = Random.secure();
      deviceID = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      prefs.setString('sync.device', deviceID);
    }
  }

  Future<void> connect(String uid, String token) async {
    if (_uid == uid && _ws != null) return;
    disconnect();
    _uid = uid;
    _topic = 'realtime:kinogo-sync-$uid';
    try {
      final ws = await WebSocket.connect(
          '${Supabase.url.replaceFirst('https://', 'wss://')}/realtime/v1/websocket?apikey=${Supabase.anonKey}&vsn=1.0.0');
      _ws = ws;
      _send({
        'topic': _topic,
        'event': 'phx_join',
        'join_ref': '1',
        'payload': {
          'config': {
            'broadcast': {'ack': false, 'self': false},
            'presence': {'key': ''},
            'private': false
          },
          'access_token': token,
        }
      });
      _heartbeat = Timer.periodic(const Duration(seconds: 25), (_) {
        _send({'topic': 'phoenix', 'event': 'heartbeat', 'payload': {}});
        // Peers ask on join, so a refresh every ~5 minutes is enough and saves messages.
        if (++_beats % 12 == 0) announce();
      });
      ws.listen(_handle, onDone: _lost, onError: (_) => _lost(), cancelOnError: true);
    } catch (e) {
      Diag.log('account', 'realtime-failed', {'error': '$e'});
      _lost();
    }
  }

  void disconnect() {
    _reconnect?.cancel();
    _heartbeat?.cancel();
    _heartbeat = null;
    _ws?.close();
    _ws = null;
    _uid = null;
    _joined = false;
  }

  void _lost() {
    final uid = _uid;
    // Already handled (or disconnected on purpose): a late onDone must not cancel the retry.
    if (uid == null) return;
    disconnect();
    // Back off when the server keeps refusing (connection limit on the shared project).
    _attempts++;
    final secs = min(300, 10 * pow(2, min(_attempts - 1, 5)).toInt()) + Random().nextInt(10);
    _reconnect = Timer(Duration(seconds: secs), Account.shared.syncNow);
  }

  void notifyChanged() => _broadcast('changed', {'device': deviceID});

  void announce({bool ask = false}) {
    final info = deviceInfo?.call();
    if (info == null || !_joined) return;
    _broadcast('device', {'device': deviceID, 'name': info.$1, 'host': info.$2, 'hosts': info.$4, 'port': info.$3, 'ask': ask});
  }

  void _broadcast(String event, Map<String, dynamic> payload) {
    if (_ws == null) return;
    _send({
      'topic': _topic,
      'event': 'broadcast',
      'join_ref': '1',
      'payload': {'type': 'broadcast', 'event': event, 'payload': payload}
    });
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
    switch (obj['event']) {
      case 'phx_reply':
        if (!_joined && payload['status'] == 'error') {
          Diag.log('account', 'realtime-refused', {'reason': '${payload['response']}'});
          _lost();
          return;
        }
        if (!_joined && payload['status'] == 'ok') {
          _joined = true;
          _attempts = 0;
          Diag.log('account', 'realtime-joined');
          announce(ask: true);
        }
      case 'broadcast':
        final inner = payload['payload'] is Map ? payload['payload'] as Map : const {};
        if (inner['device'] == deviceID) return;
        if (payload['event'] == 'device' && inner['device'] is String) {
          final hosts = inner['hosts'] is List
              ? [for (final h in inner['hosts'] as List) if (h is String && h.isNotEmpty) h]
              : [if ('${inner['host'] ?? ''}'.isNotEmpty) '${inner['host']}'];
          onDevice?.call(inner['device'], '${inner['name'] ?? 'Устройство'}', hosts, (inner['port'] as num?)?.toInt() ?? 0);
          if (inner['ask'] == true) announce();
        }
        if (payload['event'] == 'changed') {
          Diag.log('account', 'realtime-changed');
          Account.shared.syncNow();
        }
    }
  }
}

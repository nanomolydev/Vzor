import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account.dart';
import 'diag.dart';
import 'settings.dart';

/// What others see of you: the nick (in rooms, comments, the shared page) and a picture. One place
/// to change them, kept on this device and, when signed in, in `profiles` on the server
/// (supabase/social.sql), so every device of the account shows the same.
///
/// The picture is `''` (letters of the nick), `p:<icon>:<color>` (one of the app's pictures) or
/// `photo:<n>` (`avatars/<user id>.png` on the server; n changes with every new photo).
class Profile extends ChangeNotifier {
  Profile._();
  static final shared = Profile._();

  static const _avatarKey = 'profile.avatar', _stampKey = 'profile.stamp';
  SharedPreferences? _p;
  String avatar = '';

  /// When this device last changed the profile (ms), to tell which side is newer on sign-in.
  int _stamp = 0;
  String? _uid;

  String get nick => Settings.shared.nick;

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    avatar = _p!.getString(_avatarKey) ?? '';
    _stamp = _p!.getInt(_stampKey) ?? 0;
    Account.shared.addListener(_accountChanged);
    _accountChanged();
  }

  /// On sign-in (or another account), the newer of this device and the server wins.
  void _accountChanged() {
    final uid = Account.shared.session?.userID;
    if (uid == _uid) return;
    _uid = uid;
    if (uid != null) pull();
  }

  static String photoUrl(String uid, String avatar) =>
      '${Supabase.url}/storage/v1/object/public/avatars/$uid.png?v=${avatar.substring(6)}';

  Future<void> setNick(String v) async {
    Settings.shared.setNick(v);
    _touch();
    await push();
  }

  Future<void> setAvatar(String v) async {
    avatar = v;
    _p?.setString(_avatarKey, v);
    _touch();
    await push();
  }

  /// A square PNG (the app makes it small first) becomes the picture.
  Future<void> setPhoto(Uint8List png) async {
    final s = Account.shared.session;
    if (s == null) throw AccountError(-1, 'Чтобы поставить своё фото, войди в аккаунт');
    final r = await Account.shared.api('/storage/v1/object/avatars/${s.userID}.png', 'POST',
        bytes: png, headers: {'Content-Type': 'image/png', 'x-upsert': 'true', 'Cache-Control': 'max-age=31536000'});
    if (r.status < 200 || r.status >= 300) {
      Diag.log('profile', 'photo-failed', {'status': r.status, 'body': r.body});
      throw AccountError(r.status, 'Не удалось загрузить фото');
    }
    await setAvatar('photo:${DateTime.now().millisecondsSinceEpoch}');
  }

  void _touch() {
    _stamp = DateTime.now().millisecondsSinceEpoch;
    _p?.setInt(_stampKey, _stamp);
    notifyListeners();
  }

  Future<void> push() async {
    final s = Account.shared.session;
    if (s == null) return;
    try {
      final r = await Account.shared.api('/rest/v1/profiles?on_conflict=user_id', 'POST',
          body: [
            {
              'user_id': s.userID,
              'nick': nick,
              'avatar': avatar,
              'updated_at': DateTime.fromMillisecondsSinceEpoch(_stamp == 0 ? DateTime.now().millisecondsSinceEpoch : _stamp)
                  .toUtc()
                  .toIso8601String(),
            }
          ],
          headers: {'Prefer': 'resolution=merge-duplicates,return=minimal'});
      Diag.log('profile', 'push', {'status': r.status});
    } catch (e) {
      Diag.log('profile', 'push-failed', {'error': '$e'});
    }
  }

  Future<void> pull() async {
    final s = Account.shared.session;
    if (s == null) return;
    try {
      final r = await Account.shared.api('/rest/v1/profiles?select=nick,avatar,updated_at&user_id=eq.${s.userID}', 'GET');
      if (r.status < 200 || r.status >= 300) {
        Diag.log('profile', 'pull-failed', {'status': r.status});
        return;
      }
      final rows = jsonDecode(r.body);
      final row = rows is List && rows.isNotEmpty ? rows.first as Map : null;
      final remote = row == null ? 0 : DateTime.tryParse('${row['updated_at']}')?.millisecondsSinceEpoch ?? 0;
      if (row != null && remote > _stamp) {
        Settings.shared.setNick('${row['nick'] ?? ''}');
        avatar = '${row['avatar'] ?? ''}';
        _p?.setString(_avatarKey, avatar);
        _stamp = remote;
        _p?.setInt(_stampKey, _stamp);
        notifyListeners();
      } else if (row == null || remote < _stamp) {
        await push();
      }
    } catch (e) {
      Diag.log('profile', 'pull-failed', {'error': '$e'});
    }
  }
}

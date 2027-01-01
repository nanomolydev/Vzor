import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/diag.dart';
import '../core/models.dart' show SiteError;
import '../core/site.dart' show SiteClient;
import '../core/soundtrack.dart';
import 'widgets.dart';
import '../core/tizen.dart';

/// One line on the title's page: the album's cover, its name and how many tracks; the list opens
/// in a sheet, so the page itself stays as it was.
class SoundtrackRow extends StatelessWidget {
  const SoundtrackRow(this.ost, {super.key});
  final Soundtrack ost;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.card,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          backgroundColor: AppColors.bg,
          builder: (_) => _SoundtrackSheet(ost),
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(width: 44, height: 44, child: NetImage(ost.cover)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Музыка', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text('${_tracks(ost.tracks.length)} · ${ost.album}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
              ]),
            ),
            const Icon(CupertinoIcons.chevron_right, size: 18, color: AppColors.secondary),
          ]),
        ),
      ),
    );
  }
}

String _tracks(int n) {
  final m10 = n % 10, m100 = n % 100;
  final w = m10 == 1 && m100 != 11
      ? 'трек'
      : m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)
          ? 'трека'
          : 'треков';
  return '$n $w';
}

class _SoundtrackSheet extends StatefulWidget {
  const _SoundtrackSheet(this.ost);
  final Soundtrack ost;

  @override
  State<_SoundtrackSheet> createState() => _SoundtrackSheetState();
}

class _SoundtrackSheetState extends State<_SoundtrackSheet> {
  Player? _player;
  int? _playing;
  final _dl = <String, bool>{}; // path -> downloading
  Future<KhinsiderResult?>? _khFuture;

  /// Whole tracks (khinsider, archive.org, musify) and the download button: off for now, only the
  /// previews as before (20.12: the sources found other films' music and hung); the code stays to
  /// be finished.
  static const _full = false;

  Future<void> _toggle(int i) async {
    final t = widget.ost.tracks[i];
    if (_playing == i) {
      await _player?.stop();
      setState(() => _playing = null);
      SoundtrackPlayer.shared.set(null);
      return;
    }
    if (t.preview == null && !SiteClient.hasWebView) return;
    final p = _player ??= Tizen.player()
      ..stream.completed.listen((done) {
        if (done && mounted) {
          setState(() => _playing = null);
          SoundtrackPlayer.shared.set(null);
        }
      });
    setState(() => _playing = i);
    SoundtrackPlayer.shared.set(t);
    // Start preview immediately if available
    if (t.preview != null) await p.open(Media(t.preview!));
    // Try to upgrade to full track from khinsider in background
    if (_full) unawaited(_upgradeToFull(p, i, t));
  }

  Future<void> _upgradeToFull(Player p, int i, SoundtrackTrack t) async {
    try {
      final kh = await (_khFuture ??= KhinsiderClient.find(widget.ost.album));
      if (_playing != i || !mounted) return;
      String? url;
      if (kh != null) {
        final khTrack = KhinsiderClient.trackFor(kh.tracks, t.title);
        if (khTrack != null) url = await KhinsiderClient.trackUrl(khTrack.path);
      }
      if (url == null) {
        url = await ArchiveClient.trackUrl(t.title, t.artist);
      }
      if (url == null) {
        url = await MusifyClient.trackUrl(t.title, t.artist);
      }
      if (url == null || _playing != i || !mounted) return;
      await p.open(Media(url));
    } catch (_) {}
  }

  void _open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  @override
  void dispose() {
    _player?.dispose();
    SoundtrackPlayer.shared.set(null);
    super.dispose();
  }

  /// khinsider's album, looked for once per sheet (null: not there).
  Future<KhinsiderResult?>? _kh;

  void _say(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), action: action));
  }

  /// Where tracks are saved: Music/Vzor on Android, Downloads on Windows and Linux, the app's own
  /// folder on Mac (its sandbox has no other) and iPhone (seen in Files, "On iPhone → Vzor").
  Future<Directory> _musicDir() async {
    if (Platform.isAndroid) {
      final shared = Directory('/storage/emulated/0/Music/Vzor');
      try {
        await shared.create(recursive: true);
        final probe = File('${shared.path}/.vzor');
        await probe.writeAsString('');
        await probe.delete();
        return shared;
      } catch (_) {
        final own = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
        return Directory('${own.path}/Music');
      }
    }
    if (Platform.isWindows || Platform.isLinux) {
      final d = await getDownloadsDirectory();
      if (d != null) return Directory('${d.path}/Vzor');
    }
    final d = await getApplicationDocumentsDirectory();
    return Directory('${d.path}/Music');
  }

  Future<void> _download(int i) async {
    final t = widget.ost.tracks[i];
    final key = t.title;
    if (_dl[key] == true) return;
    setState(() => _dl[key] = true);
    try {
      final kh = await (_kh ??= KhinsiderClient.find(widget.ost.album)
          .catchError((_) => null));
      KhTrack? track;
      if (kh != null) track = KhinsiderClient.trackFor(kh.tracks, t.title);
      String? link;
      if (track != null) {
        link = await KhinsiderClient.trackUrl(track.path);
      }
      if (link == null) {
        link = await ArchiveClient.trackUrl(t.title, t.artist);
      }
      if (link == null) {
        link = await MusifyClient.trackUrl(t.title, t.artist);
      }
      if (link == null) {
        _say(
          'Трек не найден для скачивания',
          action: SnackBarAction(
            label: 'Найти',
            onPressed: () {
              final artist = t.artist.isNotEmpty ? t.artist + ' ' : '';
              final q = Uri.encodeQueryComponent(artist + t.title + ' mp3');
              launchUrl(Uri.parse('https://www.google.com/search?q=$q'), mode: LaunchMode.externalApplication);
            },
          ),
        );
        return;
      }
      final dir = await _musicDir();
      await dir.create(recursive: true);
      final name = '${t.artist.isNotEmpty ? '${t.artist} - ' : ''}${t.title}.mp3'.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
      final dest = File('${dir.path}/$name');
      final part = File('${dest.path}.part');
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
      try {
        final req = await client.getUrl(Uri.parse(link));
        req.headers.set(HttpHeaders.userAgentHeader, SiteClient.shared.userAgent);
        req.headers.set(HttpHeaders.refererHeader, 'https://downloads.khinsider.com/');
        final resp = await req.close().timeout(const Duration(seconds: 30));
        if (resp.statusCode != 200) {
          await resp.drain<void>();
          throw HttpException('status ${resp.statusCode}');
        }
        final sink = part.openWrite();
        try {
          await sink.addStream(resp.timeout(const Duration(seconds: 30)));
        } finally {
          await sink.close();
        }
        final got = await part.length();
        if (got < 20000 || (resp.contentLength > 0 && got < resp.contentLength)) throw HttpException('short file: $got bytes');
        await part.rename(dest.path);
      } finally {
        client.close(force: true);
        if (await part.exists()) await part.delete();
      }
      Diag.log('soundtrack', 'downloaded', {'track': t.title, 'kh': track?.title ?? '', 'bytes': await dest.length()});
      _say(
        'Сохранено: $name',
        action: Platform.isIOS ? null : SnackBarAction(label: 'Показать', onPressed: () => launchUrl(Uri.directory(dir.path))),
      );
    } on SiteError catch (e) {
      Diag.log('soundtrack', 'download-failed', {'track': t.title, 'error': '$e'});
      _say(identical(e, SiteError.challenge)
          ? 'khinsider просит проверку «не робот»: скачать сейчас не выйдет'
          : 'khinsider не открылся: ${e.message}');
    } catch (e) {
      Diag.log('soundtrack', 'download-failed', {'track': t.title, 'error': '$e'});
      _say(e is TimeoutException ? 'khinsider не отвечает, попробуй позже' : 'Не скачалось: $e');
    } finally {
      if (mounted) setState(() => _dl[key] = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.ost;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListView.builder(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        itemCount: o.tracks.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              child: Row(children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(width: 64, height: 64, child: NetImage(o.cover)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(o.album, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text('${_tracks(o.tracks.length)} · отрывки по 30 секунд',
                        style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                  ]),
                ),
              ]),
            );
          }
          final t = o.tracks[i - 1];
          final on = _playing == i - 1;
          final q = Uri.encodeQueryComponent('${t.artist} ${t.title}');
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            leading: IconButton(
              icon: Icon(on ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill, color: t.preview == null ? Colors.white24 : AppColors.accent),
              onPressed: t.preview == null ? null : () => _toggle(i - 1),
            ),
            title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(
                  '${t.artist}${t.seconds > 0 ? ' · ${t.seconds ~/ 60}:${(t.seconds % 60).toString().padLeft(2, '0')}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
              if (on && _player != null) _Progress(_player!),
            ]),
            onTap: t.preview == null ? null : () => _toggle(i - 1),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (_full) IconButton(
                icon: _dl[widget.ost.tracks[i - 1].title] == true
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(CupertinoIcons.arrow_down_circle, size: 20),
                tooltip: 'Скачать MP3',
                onPressed: _dl[widget.ost.tracks[i - 1].title] == true ? null : () => _download(i - 1),
              ),
              PopupMenuButton<String>(
              tooltip: 'Слушать целиком',
              icon: const Icon(CupertinoIcons.ellipsis, size: 18),
              onSelected: _open,
              itemBuilder: (_) => [
                PopupMenuItem(value: 'https://music.yandex.ru/search?text=$q', child: const Text('Яндекс Музыка')),
                PopupMenuItem(value: 'https://www.youtube.com/results?search_query=$q', child: const Text('YouTube')),
                PopupMenuItem(value: 'https://open.spotify.com/search/$q', child: const Text('Spotify')),
                if (t.link != null) PopupMenuItem(value: t.link!, child: const Text('Deezer')),
              ],
            ),
            ]),
          );
        },
      ),
    );
  }
}

/// How far the playing excerpt is, and a jump by a tap or a drag.
class _Progress extends StatelessWidget {
  const _Progress(this.player);
  final Player player;

  static String _t(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<Duration>(
      stream: player.stream.position,
      initialData: player.state.position,
      builder: (context, snap) {
        final total = player.state.duration;
        final pos = snap.data ?? Duration.zero;
        final max = total.inMilliseconds > 0 ? total.inMilliseconds.toDouble() : 1.0;
        return Row(children: [
          Text(_t(pos), style: const TextStyle(color: AppColors.secondary, fontSize: 11)),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 2,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: Slider(
                value: pos.inMilliseconds.clamp(0, max.toInt()).toDouble(),
                max: max,
                activeColor: AppColors.accent,
                onChanged: total > Duration.zero ? (v) => player.seek(Duration(milliseconds: v.round())) : null,
              ),
            ),
          ),
          Text(_t(total), style: const TextStyle(color: AppColors.secondary, fontSize: 11)),
        ]);
      },
    );
  }
}

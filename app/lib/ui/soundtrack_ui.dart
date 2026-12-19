import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/soundtrack.dart';
import 'widgets.dart';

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

  Future<void> _toggle(int i) async {
    final t = widget.ost.tracks[i];
    if (t.preview == null) return;
    if (_playing == i) {
      await _player?.stop();
      setState(() => _playing = null);
      return;
    }
    final p = _player ??= Player()
      ..stream.completed.listen((done) {
        if (done && mounted) setState(() => _playing = null);
      });
    setState(() => _playing = i);
    await p.open(Media(t.preview!));
  }

  void _open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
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
            subtitle: Text(
                '${t.artist}${t.seconds > 0 ? ' · ${t.seconds ~/ 60}:${(t.seconds % 60).toString().padLeft(2, '0')}' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
            onTap: t.preview == null ? null : () => _toggle(i - 1),
            trailing: PopupMenuButton<String>(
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
          );
        },
      ),
    );
  }
}

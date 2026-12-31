import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../core/models.dart';
import '../core/site.dart';
import 'widgets.dart' show AppColors;

/// A site player (ACDN, trailer…) opened as is, the way the website shows it.
class WebPlayerScreen extends StatelessWidget {
  const WebPlayerScreen({super.key, required this.tab, this.framed = false});
  final PlayerTab tab;

  /// In a frame of a page on the site's address, as the site shows it (ACDN plays only so).
  final bool framed;

  static bool get supported => SiteClient.hasWebView;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(tab.source == 'trailer' ? 'Трейлер' : 'Плеер ${tab.name}'),
      ),
      body: InAppWebView(
        initialUrlRequest: framed ? null : URLRequest(url: WebUri(tab.url), headers: {'Referer': '${SiteClient.base}/'}),
        initialData: !framed
            ? null
            : InAppWebViewInitialData(
                data: '<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head>'
                    '<body style="margin:0;background:#000"><iframe src="${const HtmlEscape().convert(tab.url)}" '
                    'style="border:0;position:fixed;inset:0;width:100%;height:100%" allow="autoplay; fullscreen" allowfullscreen>'
                    '</iframe></body></html>',
                baseUrl: WebUri('${SiteClient.base}/'),
                mimeType: 'text/html',
                encoding: 'utf-8',
              ),
        initialSettings: InAppWebViewSettings(
          mediaPlaybackRequiresUserGesture: false,
          allowsInlineMediaPlayback: true,
          iframeAllowFullscreen: true,
          javaScriptCanOpenWindowsAutomatically: false,
          supportMultipleWindows: false,
        ),
        // Ads in these players love to open new pages; stay on the player.
        shouldOverrideUrlLoading: (c, action) async {
          final host = action.request.url?.host ?? '';
          final start = framed ? Uri.parse(SiteClient.base).host : Uri.parse(tab.url).host;
          return action.isForMainFrame && host != start ? NavigationActionPolicy.CANCEL : NavigationActionPolicy.ALLOW;
        },
      ),
    );
  }
}

/// Shown when Cloudflare wants a human: the user passes the check, we take the page.
class VerificationScreen extends StatefulWidget {
  const VerificationScreen({super.key, required this.v});
  final Verification v;

  @override
  State<VerificationScreen> createState() => _VerificationScreenState();
}

class _VerificationScreenState extends State<VerificationScreen> {
  bool done = false;

  @override
  void dispose() {
    widget.v.finish(null);
    super.dispose();
  }

  Future<void> _check(InAppWebViewController c) async {
    for (var i = 0; i < 120 && !done && mounted; i++) {
      final page = await c.evaluateJavascript(source: 'document.documentElement.outerHTML');
      if (page is String && page.contains('dle-content')) {
        done = true;
        widget.v.finish(page);
        return;
      }
      await Future.delayed(const Duration(seconds: 1));
    }
  }

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(widget.v.url)),
      onLoadStop: (c, _) => _check(c),
    );
  }
}

/// The same check on a Samsung TV, on the whole screen: the TV's browser gets the remote's keys.
class TvVerification extends StatefulWidget {
  const TvVerification({super.key, required this.v});
  final Verification v;

  @override
  State<TvVerification> createState() => _TvVerificationState();
}

class _TvVerificationState extends State<TvVerification> {
  final _web = FocusScopeNode(debugLabel: 'check');

  /// Not left over the app for good when the check doesn't pass.
  late final Timer _giveUp;

  @override
  void initState() {
    super.initState();
    _giveUp = Timer(const Duration(minutes: 3), () => widget.v.finish(null));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _web.requestFocus();
      if (_web.focusedChild == null) _web.nextFocus();
    });
  }

  @override
  void dispose() {
    _giveUp.cancel();
    _web.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: AppColors.bg,
        child: Column(children: [
          const Padding(
            padding: EdgeInsets.all(20),
            child: Text('Сайт проверяет, что ты не робот. Обычно это проходит само за несколько секунд.\n'
                'Если просит отметку, выбери её стрелками и нажми ОК. «Назад» закроет проверку.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 16)),
          ),
          Expanded(child: FocusScope(node: _web, child: VerificationScreen(v: widget.v))),
        ]),
      );
}

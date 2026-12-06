import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../core/models.dart';
import '../core/site.dart';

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
        if (mounted) Navigator.of(context).pop();
        return;
      }
      await Future.delayed(const Duration(seconds: 1));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Проверка сайта')),
      body: Column(children: [
        const Padding(
          padding: EdgeInsets.all(12),
          child: Text('Сайт просит подтвердить, что ты не робот. Нажми на галочку, дальше всё продолжится само.'),
        ),
        Expanded(
          child: InAppWebView(
            initialUrlRequest: URLRequest(url: WebUri(widget.v.url)),
            onLoadStop: (c, _) => _check(c),
          ),
        ),
      ]),
    );
  }
}

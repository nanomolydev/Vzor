import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// Samsung TVs have no web view without a place on the screen: the site's tabs live under the app,
/// covered by it (see [TizenTabsHost], the lowest layer of VzorApp).
class TizenTabs {
  static final views = ValueNotifier<List<Widget>>(const []);

  static void open({
    required void Function(InAppWebViewController c) onCreated,
    required void Function(InAppWebViewController c, WebUri? url) onLoadStop,
    required void Function(InAppWebViewController c, WebResourceRequest req, WebResourceError err) onError,
  }) {
    views.value = [
      ...views.value,
      InAppWebView(
        key: UniqueKey(),
        initialSettings: InAppWebViewSettings(mediaPlaybackRequiresUserGesture: true),
        onWebViewCreated: onCreated,
        onLoadStop: onLoadStop,
        onReceivedError: onError,
      ),
    ];
  }
}

class TizenTabsHost extends StatelessWidget {
  const TizenTabsHost({super.key});

  @override
  Widget build(BuildContext context) => ExcludeFocus(
        child: IgnorePointer(
          child: ValueListenableBuilder<List<Widget>>(
            valueListenable: TizenTabs.views,
            builder: (_, all, _) => Stack(fit: StackFit.expand, children: all),
          ),
        ),
      );
}

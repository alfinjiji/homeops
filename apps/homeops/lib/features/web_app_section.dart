import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../src/api_client.dart';
import '../src/widgets.dart';

/// Where to open HomeOps in a browser, and how to put it on a Home Screen.
class WebAppSection extends StatefulWidget {
  final ApiClient api;
  const WebAppSection({super.key, required this.api});

  @override
  State<WebAppSection> createState() => _WebAppSectionState();
}

class _WebAppSectionState extends State<WebAppSection> {
  late final Future<(String?, String?)> _info = _load();

  /// (web app version, the server's HTTPS address when it has one).
  Future<(String?, String?)> _load() async {
    final version = await widget.api.getWebAppVersion();
    if (version == null) return (null, null);
    String? tailnet;
    try {
      tailnet = (await widget.api.getHostHealth()).remote?.tailnetUrl;
    } catch (_) {}
    return (version, tailnet);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<(String?, String?)>(
      future: _info,
      builder: (context, snap) {
        final data = snap.data;
        final version = data?.$1;
        final base = data?.$2 ?? (kIsWeb ? Uri.base.origin : widget.api.baseUrl);
        final url = '${base.replaceAll(RegExp(r'/$'), '')}/app/';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionLabel('Web app (iPhone and browsers)'),
            GroupCard(
              children: [
                if (snap.connectionState != ConnectionState.done)
                  const ListTile(title: Text('Checking the server…'))
                else if (version == null)
                  const ListTile(
                    leading: IconBadge(Icons.language),
                    title: Text('Not installed on the server yet'),
                    subtitle: Text('On the server, run: ./infra/web/fetch-web.sh'),
                  )
                else ...[
                  ListTile(
                    key: const ValueKey('web-app-link'),
                    leading: const IconBadge(Icons.language),
                    title: Text(url),
                    subtitle: Text('Version $version'),
                    trailing: IconButton(
                      tooltip: 'Copy link',
                      icon: const Icon(Icons.copy_outlined),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: url));
                        if (context.mounted) showSnack(context, 'Link copied');
                      },
                    ),
                    onTap: kIsWeb ? null : () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication),
                  ),
                  const ListTile(
                    leading: IconBadge(Icons.add_to_home_screen_outlined),
                    title: Text('Add to your Home Screen'),
                    subtitle: Text(
                      'iPhone: open the link in Safari, tap Share, then “Add to Home Screen”. Use the https address so it works away from home.',
                    ),
                  ),
                ],
              ],
            ),
          ],
        );
      },
    );
  }
}

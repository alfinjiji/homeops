import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../src/nav.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Phone "More" tab: everything that is not one of the four main tabs.
class MoreScreen extends StatelessWidget {
  final void Function(AppScreen) onGo;
  final int reminderBadge;
  const MoreScreen({super.key, required this.onGo, this.reminderBadge = 0});

  static const _items = [
    (AppScreen.utilities, 'Utilities', 'Electricity, water, broadband and waste bills'),
    (AppScreen.grocery, 'Grocery', 'Stock, expiry and barcode scanning'),
    (AppScreen.shopping, 'Shopping', 'Shared shopping list'),
    (AppScreen.reminders, 'Reminders', 'Due, upcoming and recurring'),
    (AppScreen.notes, 'Notes', 'Household notes'),
    (AppScreen.sync, 'Sync', 'Back up photos and videos to home'),
    (AppScreen.settings, 'Settings', 'Account, devices and server address'),
  ];

  @override
  Widget build(BuildContext context) {
    return PageList(
      children: [
        const PageHeader(title: 'More'),
        const SizedBox(height: 14),
        GroupCard(children: [
          for (final (screen, title, subtitle) in _items)
            if (!kIsWeb || screen != AppScreen.sync)
            ListTile(
              key: ValueKey('more-${screen.name}'),
              leading: IconBadge(screen.icon, color: kLink),
              title: Text(title),
              subtitle: Text(subtitle, style: context.caption),
              trailing: screen == AppScreen.reminders && reminderBadge > 0
                  ? StatusPill(label: '$reminderBadge due', color: context.colors.warning)
                  : const Icon(Icons.chevron_right),
              onTap: () => onGo(screen),
            ),
        ]),
      ],
    );
  }
}

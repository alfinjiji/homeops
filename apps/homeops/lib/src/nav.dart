import 'package:material_ui/material_ui.dart';

/// Top-level screens. `billDetail` is pushed from Bills/Dashboard and
/// highlights “Bills” in the navigation chrome.
enum AppScreen {
  dashboard,
  bills,
  billDetail,
  utilities,
  grocery,
  shopping,
  reminders,
  gallery,
  sync,
  server,
  notes,
  settings,
  profile,
  more,
}

/// One source of truth for how each destination is named and drawn.
extension AppScreenInfo on AppScreen {
  String get label => switch (this) {
        AppScreen.dashboard => 'Home',
        AppScreen.bills || AppScreen.billDetail => 'Bills',
        AppScreen.utilities => 'Utilities',
        AppScreen.grocery => 'Grocery',
        AppScreen.shopping => 'Shopping',
        AppScreen.reminders => 'Reminders',
        AppScreen.gallery => 'Gallery',
        AppScreen.sync => 'Sync',
        AppScreen.more => 'More',
        AppScreen.server => 'Server',
        AppScreen.notes => 'Notes',
        AppScreen.settings => 'Settings',
        AppScreen.profile => 'Profile',
      };

  IconData get icon => switch (this) {
        AppScreen.dashboard => Icons.home_outlined,
        AppScreen.bills || AppScreen.billDetail => Icons.receipt_long_outlined,
        AppScreen.utilities => Icons.bolt_outlined,
        AppScreen.grocery => Icons.kitchen_outlined,
        AppScreen.shopping => Icons.shopping_cart_outlined,
        AppScreen.reminders => Icons.notifications_outlined,
        AppScreen.gallery => Icons.photo_library_outlined,
        AppScreen.sync => Icons.cloud_sync_outlined,
        AppScreen.more => Icons.grid_view_outlined,
        AppScreen.server => Icons.dns_outlined,
        AppScreen.notes => Icons.note_alt_outlined,
        AppScreen.settings => Icons.settings_outlined,
        AppScreen.profile => Icons.person_outline,
      };
}

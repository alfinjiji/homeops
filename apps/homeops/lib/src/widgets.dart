import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'api_client.dart';
import 'theme.dart';

/// Human-readable text for any thrown error. Raw exception strings never
/// reach the UI.
String friendlyError(Object? e) {
  if (e is ApiException) return e.message;
  if (e is ApiNetworkException) {
    return 'Couldn’t reach the server. Check the VPN/server connection, then try again.';
  }
  return 'Something went wrong. Please try again.';
}

void showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Yes/no confirmation. [destructive] paints the action in the danger colour.
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String actionLabel,
  bool destructive = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: DialogBody(child: Text(message)),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel')),
        FilledButton(
          style: destructive ? dangerButtonStyle(ctx) : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(actionLabel),
        ),
      ],
    ),
  );
  return ok == true;
}

ButtonStyle dangerButtonStyle(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return ButtonStyle(
    backgroundColor: WidgetStatePropertyAll(scheme.error),
    foregroundColor: WidgetStatePropertyAll(scheme.onError),
  );
}

/// Responsive modal presentation: centered Dialog on wide/desktop windows,
/// bottom sheet on phones. [builder] builds the content widget (with its
/// own padding) for either surface.
Future<T?> showAppModal<T>(BuildContext context, WidgetBuilder builder) {
  if (context.isWide) {
    return showDialog<T>(
      context: context,
      builder: (ctx) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: builder(ctx),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: builder,
  );
}

/// Padding and scrolling for content hosted by [showAppModal].
class ModalBody extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> children;
  const ModalBody({
    super.key,
    required this.title,
    this.subtitle,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    // Bottom sheets already reserve space above for the drag handle.
    final top = context.isWide ? 24.0 : 0.0;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(24, top, 24, 24 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title,
              style:
                  const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: context.caption),
          ],
          const SizedBox(height: 20),
          ...children,
        ],
      ),
    );
  }
}

/// Consistent width for [AlertDialog] content.
class DialogBody extends StatelessWidget {
  final Widget child;
  const DialogBody({super.key, required this.child});

  @override
  Widget build(BuildContext context) => SizedBox(width: 420, child: child);
}

/// Spinner sized for use inside a button while a request is running.
class BusyIndicator extends StatelessWidget {
  const BusyIndicator({super.key});

  @override
  Widget build(BuildContext context) => const SizedBox(
      width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2));
}

/// Inline error / warning box used by forms and dialogs.
class InlineError extends StatelessWidget {
  final String message;
  const InlineError(this.message, {super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(kControlRadius),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline,
                color: scheme.onErrorContainer, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(message,
                  style: TextStyle(color: scheme.onErrorContainer)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Tappable form row that opens a picker (date, time).
class PickerField extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final VoidCallback onTap;
  const PickerField({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
    this.icon = Icons.calendar_today_outlined,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(kControlRadius),
      onTap: onTap,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: Icon(icon, size: 20),
        ),
        child: Text(value),
      ),
    );
  }
}

/// Scrolling page with a centered, width-limited column. The scroll view
/// itself spans the window, so the scrollbar and pull-to-refresh work
/// across the whole area.
class PageList extends StatelessWidget {
  final List<Widget> children;
  final double maxWidth;
  const PageList({super.key, required this.children, this.maxWidth = kPageWidth});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final gutter = constraints.maxWidth >= kWideBreakpoint ? 32.0 : 16.0;
        final side =
            math.max(gutter, (constraints.maxWidth - maxWidth) / 2);
        return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          // Extra bottom room keeps the last row clear of a floating button.
          padding: EdgeInsets.fromLTRB(side, gutter, side, 96),
          children: children,
        );
      },
    );
  }
}

/// Fixed header above a scrolling list, aligned with [PageList].
class PageHeaderBar extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  const PageHeaderBar(
      {super.key, required this.child, this.maxWidth = kPageWidth});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final gutter = constraints.maxWidth >= kWideBreakpoint ? 32.0 : 16.0;
        final side =
            math.max(gutter, (constraints.maxWidth - maxWidth) / 2);
        return Padding(
          padding: EdgeInsets.fromLTRB(side, gutter, side, 0),
          child: child,
        );
      },
    );
  }
}

class PageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  const PageHeader(
      {super.key,
      required this.title,
      this.subtitle,
      this.actions = const []});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(title,
                    style: TextStyle(
                        fontSize: context.isWide ? 26 : 22,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3)),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(subtitle!, style: context.caption),
              ],
            ],
          ),
        ),
        for (final a in actions) ...[const SizedBox(width: 8), a],
      ],
    );
  }
}

class StatusPill extends StatelessWidget {
  final String label;
  final Color color;
  const StatusPill({super.key, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: color.withValues(alpha: 0.12),
      ),
      child: Text(
        label,
        style: TextStyle(
            color: color, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// Tinted square icon used as the leading element of list rows and stats.
class IconBadge extends StatelessWidget {
  final IconData icon;
  final Color? color;
  const IconBadge(this.icon, {super.key, this.color});

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.colors.muted;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(kControlRadius),
      ),
      child: Icon(icon, size: 20, color: c),
    );
  }
}

class SectionLabel extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionLabel(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700)),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// Tiles in equal columns that fill the width, with every tile in a row the
/// same height. A short last row stretches, so no gap is left beside it.
class StatGrid extends StatelessWidget {
  final List<Widget> children;

  /// Column counts to choose from, widest first.
  final List<int> columns;
  final double minTileWidth;
  const StatGrid({
    super.key,
    required this.children,
    this.columns = const [3, 2],
    this.minTileWidth = 150,
  });

  static const _gap = 12.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final per = columns.firstWhere(
          (n) => (box.maxWidth - _gap * (n - 1)) / n >= minTileWidth,
          orElse: () => 1,
        );
        return Column(
          children: [
            for (var i = 0; i < children.length; i += per) ...[
              if (i > 0) const SizedBox(height: _gap),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var j = i; j < i + per && j < children.length; j++) ...[
                      if (j > i) const SizedBox(width: _gap),
                      Expanded(child: children[j]),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Card holding rows separated by hairline dividers.
class GroupCard extends StatelessWidget {
  final List<Widget> children;
  const GroupCard({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const Divider(),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// Centers [child] and lets it scroll when the viewport is too short (also
/// keeps pull-to-refresh working on empty and error states).
class _CenteredState extends StatelessWidget {
  final Widget child;
  const _CenteredState({required this.child});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight:
                constraints.hasBoundedHeight ? constraints.maxHeight : 0,
            minWidth: constraints.hasBoundedWidth ? constraints.maxWidth : 0,
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  /// Shown under the message, such as a command to run.
  final Widget? extra;
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.secondaryLabel,
    this.onSecondary,
    this.extra,
  });

  @override
  Widget build(BuildContext context) {
    return _CenteredState(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 32,
            backgroundColor:
                Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Icon(icon, size: 30, color: context.colors.muted),
          ),
          const SizedBox(height: 16),
          Text(title,
              style:
                  const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(message,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.colors.muted, height: 1.4)),
          if (extra != null) ...[const SizedBox(height: 16), extra!],
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 20),
            FilledButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
          if (secondaryLabel != null && onSecondary != null) ...[
            const SizedBox(height: 8),
            TextButton(onPressed: onSecondary, child: Text(secondaryLabel!)),
          ],
        ],
      ),
    );
  }
}

class ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const ErrorState({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return _CenteredState(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconBadge(Icons.cloud_off_outlined, color: context.colors.danger),
          const SizedBox(height: 16),
          const Text('Couldn’t load this page',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(message,
              textAlign: TextAlign.center,
              style: TextStyle(color: context.colors.muted, height: 1.4)),
          const SizedBox(height: 20),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}

/// Placeholder rows shown while a page loads.
class LoadingList extends StatelessWidget {
  const LoadingList({super.key});

  @override
  Widget build(BuildContext context) {
    final bar = Theme.of(context).colorScheme.surfaceContainerHighest;
    Widget block(double width) => Container(
          width: width,
          height: 10,
          decoration: BoxDecoration(
              color: bar, borderRadius: BorderRadius.circular(4)),
        );
    return Semantics(
      label: 'Loading',
      child: PageList(
        children: [
          for (var i = 0; i < 5; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      block(150),
                      const SizedBox(height: 10),
                      block(220),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Wraps a FutureBuilder with the project's standard state handling.
/// [isEmpty] decides the empty state.
class AsyncBody<T> extends StatelessWidget {
  final Future<T> future;
  final Widget Function(BuildContext context, T data) builder;
  final bool Function(T data) isEmpty;
  final Widget empty;
  final VoidCallback onRetry;

  const AsyncBody({
    super.key,
    required this.future,
    required this.builder,
    required this.isEmpty,
    required this.empty,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<T>(
      future: future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const LoadingList();
        }
        if (snap.hasError) {
          return ErrorState(
            message: friendlyError(snap.error),
            onRetry: onRetry,
          );
        }
        final data = snap.data as T;
        if (isEmpty(data)) return empty;
        return builder(context, data);
      },
    );
  }
}

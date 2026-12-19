import 'package:material_ui/material_ui.dart';

import '../../features/inventory/domain/stock_models.dart';
import '../log/app_log.dart';

void showMessage(BuildContext context, String message,
    {String? actionLabel, VoidCallback? onAction, Duration? duration}) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message, style: const TextStyle(fontSize: 16)),
      duration: duration ?? const Duration(seconds: 4),
      behavior: SnackBarBehavior.floating,
      action: actionLabel == null ? null : SnackBarAction(label: actionLabel, onPressed: onAction ?? () {}),
    ));
}

void showError(BuildContext context, String message) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  final cs = Theme.of(context).colorScheme;
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message, style: TextStyle(fontSize: 16, color: cs.onErrorContainer)),
      backgroundColor: cs.errorContainer,
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 6),
    ));
}

/// Runs a user action. Expected problems (StockException) are shown as-is;
/// anything else is logged and shown as a friendly message. Never throws.
Future<T?> guard<T>(BuildContext context, Future<T> Function() action, {String? success}) async {
  try {
    final r = await action();
    if (success != null && context.mounted) showMessage(context, success);
    return r;
  } on StockException catch (e) {
    if (context.mounted) showError(context, e.message);
  } catch (e, st) {
    AppLog.error('Action failed', e, st);
    if (context.mounted) showError(context, 'Something went wrong. The details were saved to the log.');
  }
  return null;
}

Future<bool> confirm(BuildContext context, String title, String message,
    {String ok = 'Yes', String cancel = 'No', bool destructive = false}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message, style: const TextStyle(fontSize: 16)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(cancel)),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error) : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ok),
        ),
      ],
    ),
  );
  return r ?? false;
}

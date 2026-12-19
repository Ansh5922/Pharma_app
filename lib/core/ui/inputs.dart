import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../money.dart';

/// Big − qty + control. Tapping the number lets the user type it.
class QtyStepper extends StatelessWidget {
  const QtyStepper({super.key, required this.value, required this.onChanged, this.min = 1, this.max = 99999});

  final int value;
  final ValueChanged<int> onChanged;
  final int min;
  final int max;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(border: Border.all(color: cs.outline), borderRadius: BorderRadius.circular(10)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: 'Less',
          icon: const Icon(Icons.remove),
          onPressed: value > min ? () => onChanged(value - 1) : null,
        ),
        InkWell(
          onTap: () async {
            final v = await askNumber(context, 'Quantity', initial: value);
            if (v != null && v >= min && v <= max) onChanged(v);
          },
          child: Container(
            constraints: const BoxConstraints(minWidth: 36),
            alignment: Alignment.center,
            child: Text('$value', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          ),
        ),
        IconButton(
          tooltip: 'More',
          icon: const Icon(Icons.add),
          onPressed: value < max ? () => onChanged(value + 1) : null,
        ),
      ]),
    );
  }
}

Future<int?> askNumber(BuildContext context, String title, {int? initial, String? suffix}) async {
  final c = TextEditingController(text: initial?.toString() ?? '');
  final r = await showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(suffixText: suffix),
        style: const TextStyle(fontSize: 22),
        onSubmitted: (v) => Navigator.pop(ctx, int.tryParse(v)),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, int.tryParse(c.text)), child: const Text('OK')),
      ],
    ),
  );
  return r;
}

/// Asks for a rupee amount; returns paise. An empty answer returns -1 (clear).
Future<int?> askRupees(BuildContext context, String title, {int? initialPaise, String? helper}) async {
  final c = TextEditingController(text: initialPaise == null ? '' : formatRupees(initialPaise, symbol: false).replaceAll(',', ''));
  String? error;
  return showDialog<int>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
          decoration: InputDecoration(prefixText: '₹ ', helperText: helper, errorText: error),
          style: const TextStyle(fontSize: 22),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (c.text.trim().isEmpty) return Navigator.pop(ctx, -1);
              final p = parseRupees(c.text);
              if (p == null) return setState(() => error = 'Enter an amount like 32.50');
              Navigator.pop(ctx, p);
            },
            child: const Text('OK'),
          ),
        ],
      ),
    ),
  );
}

/// Text field for money; [paise] reads the value.
class RupeeField extends StatelessWidget {
  const RupeeField({super.key, required this.controller, required this.label, this.onChanged, this.validator});

  final TextEditingController controller;
  final String label;
  final ValueChanged<String>? onChanged;
  final FormFieldValidator<String>? validator;

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
        decoration: InputDecoration(labelText: label, prefixText: '₹ '),
        onChanged: onChanged,
        validator: validator,
      );
}

/// Small coloured label ("Verify batch", "Expired").
class TagChip extends StatelessWidget {
  const TagChip(this.label, {super.key, this.color, this.icon});
  final String label;
  final Color? color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.secondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 14, color: c), const SizedBox(width: 3)],
        Text(label, style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

const kWarnColor = Color(0xFFB26A00);
const kDangerColor = Color(0xFFC62828);
const kOkColor = Color(0xFF2E7D32);

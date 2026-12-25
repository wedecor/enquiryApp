import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../../core/theme/tokens.dart';
import '../../domain/dropdown_item.dart';

/// Chip field for event-type aliases. Comma or enter adds; the chip delete removes.
class AliasChipInput extends StatefulWidget {
  const AliasChipInput({super.key, required this.aliases, required this.onChanged});

  final List<String> aliases;
  final ValueChanged<List<String>> onChanged;

  @override
  State<AliasChipInput> createState() => _AliasChipInputState();
}

class _AliasChipInputState extends State<AliasChipInput> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _commit([String? raw]) {
    final text = raw ?? _controller.text;
    final parts = text.split(',');
    var next = widget.aliases;
    for (final part in parts) {
      next = EventTypeAliases.add(next, part);
    }
    _controller.clear();
    if (next != widget.aliases) widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.aliases.isNotEmpty) ...[
          Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            children: [
              for (final alias in widget.aliases)
                InputChip(
                  label: Text(alias),
                  onDeleted: () {
                    widget.onChanged(widget.aliases.where((a) => a != alias).toList());
                  },
                ),
            ],
          ),
          const SizedBox(height: AppTokens.space2),
        ],
        TextField(
          controller: _controller,
          enabled: widget.aliases.length < EventTypeAliases.maxCount,
          decoration: const InputDecoration(
            labelText: 'Aliases',
            hintText: 'walima, mehndi — comma or enter to add',
            prefixIcon: Icon(Icons.alternate_email_rounded),
          ),
          textCapitalization: TextCapitalization.none,
          inputFormatters: [LengthLimitingTextInputFormatter(80)],
          onChanged: (value) {
            if (value.contains(',')) _commit(value);
          },
          onSubmitted: _commit,
        ),
      ],
    );
  }
}

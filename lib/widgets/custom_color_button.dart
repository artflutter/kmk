import 'package:flutter/material.dart';

import '../data/kumiko_palette.dart';

/// Opens a picker without applying intermediate edits to the project.
class CustomColorButton extends StatelessWidget {
  final Color color;
  final ValueChanged<Color> onChanged;
  final String label;
  final bool compact;

  const CustomColorButton({
    super.key,
    required this.color,
    required this.onChanged,
    required this.label,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    Future<void> pick() async {
      final picked = await showDialog<Color>(
        context: context,
        builder: (_) => _ColorPickerDialog(color: color, label: label),
      );
      if (picked != null && context.mounted) onChanged(picked);
    }

    final swatch = Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: Theme.of(context).colorScheme.outline),
      ),
      child: Icon(
        Icons.colorize,
        color: color.computeLuminance() > 0.45 ? Colors.black : Colors.white,
        size: 18,
      ),
    );
    if (compact) {
      return IconButton(
        tooltip: 'Custom $label color (${colorToHex(color)})',
        onPressed: pick,
        icon: swatch,
      );
    }
    return OutlinedButton.icon(
      onPressed: pick,
      icon: swatch,
      label: Text('Custom color ${colorToHex(color)}'),
    );
  }
}

class _ColorPickerDialog extends StatefulWidget {
  final Color color;
  final String label;

  const _ColorPickerDialog({required this.color, required this.label});

  @override
  State<_ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<_ColorPickerDialog> {
  late HSVColor _hsv;
  late Color _color;
  late final TextEditingController _hex;
  bool _validHex = true;

  @override
  void initState() {
    super.initState();
    _color = widget.color.withValues(alpha: 1);
    _hsv = HSVColor.fromColor(_color);
    _hex = TextEditingController(text: colorToHex(_color));
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _setHsv(HSVColor value) {
    setState(() {
      _hsv = value;
      _color = value.toColor();
      _hex.text = colorToHex(_color);
      _validHex = true;
    });
  }

  void _setHex(String value) {
    final clean = value.trim();
    setState(() {
      _validHex = RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(clean);
      if (_validHex) {
        _color = colorFromHex(clean);
        _hsv = HSVColor.fromColor(_color);
      }
    });
  }

  Widget _slider(
    String label,
    double value,
    double max,
    ValueChanged<double> onChanged,
  ) {
    return Row(
      children: [
        SizedBox(width: 82, child: Text(label)),
        Expanded(
          child: Semantics(
            label: label,
            child: Slider(
              value: value,
              max: max,
              label: value.round().toString(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Custom ${widget.label} color'),
      scrollable: true,
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 170,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  void select(Offset position) {
                    _setHsv(
                      _hsv
                          .withSaturation(
                            (position.dx / constraints.maxWidth).clamp(0, 1),
                          )
                          .withValue(
                            (1 - position.dy / constraints.maxHeight).clamp(
                              0,
                              1,
                            ),
                          ),
                    );
                  }

                  return GestureDetector(
                    key: const ValueKey('color-picker-area'),
                    onTapUp: (details) => select(details.localPosition),
                    // Match the surrounding scroll view's drag recognizers so
                    // vertical color gestures stay in the picker on mobile.
                    onHorizontalDragStart: (details) =>
                        select(details.localPosition),
                    onHorizontalDragUpdate: (details) =>
                        select(details.localPosition),
                    onVerticalDragStart: (details) =>
                        select(details.localPosition),
                    onVerticalDragUpdate: (details) =>
                        select(details.localPosition),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  Colors.white,
                                  HSVColor.fromAHSV(
                                    1,
                                    _hsv.hue,
                                    1,
                                    1,
                                  ).toColor(),
                                ],
                              ),
                            ),
                            child: const DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [Colors.transparent, Colors.black],
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: _hsv.saturation * constraints.maxWidth - 7,
                          top: (1 - _hsv.value) * constraints.maxHeight - 7,
                          child: IgnorePointer(
                            child: Container(
                              width: 14,
                              height: 14,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 2,
                                ),
                                boxShadow: const [BoxShadow(blurRadius: 2)],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            _slider(
              'Hue',
              _hsv.hue,
              360,
              (value) => _setHsv(_hsv.withHue(value)),
            ),
            _slider(
              'Saturation',
              _hsv.saturation * 100,
              100,
              (value) => _setHsv(_hsv.withSaturation(value / 100)),
            ),
            _slider(
              'Brightness',
              _hsv.value * 100,
              100,
              (value) => _setHsv(_hsv.withValue(value / 100)),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _hex,
              onChanged: _setHex,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Hex color',
                hintText: '#RRGGBB',
                errorText: _validHex
                    ? null
                    : 'Enter 6 hex digits, e.g. #12ABEF',
                prefixIcon: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: _color,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _validHex ? () => Navigator.pop(context, _color) : null,
          child: const Text('Use color'),
        ),
      ],
    );
  }
}

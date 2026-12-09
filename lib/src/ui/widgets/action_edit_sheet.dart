import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../tools/builtin_providers.dart';
import '../../tools/schema.dart';
import '../../tools/tool.dart';
import '../../tools/tool_run.dart';
import '../aithra_type.dart';

/// Opens the form for proposal [run]: one field per argument of its
/// tool's schema, so the user corrects "7 pm" to "8 pm" without writing
/// again. [save] checks the arguments as a call would be checked.
Future<void> showActionEditSheet(
  BuildContext context,
  ToolRun run,
  Future<String?> Function(Map<String, Object?> args) save,
) async {
  final schema = _schemaOf(run);
  if (schema == null) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _EditSheet(run: run, schema: schema, save: save),
  );
}

/// The schema of [run]'s tool, for the built-in tools; a provider's tool
/// is edited through its own app.
Map<String, Object?>? _schemaOf(ToolRun run) {
  final p = builtInProviderOf(run.name);
  if (p == null) return null;
  return p.tools.firstWhere((t) => t.name == run.name).inputSchema;
}

class _EditSheet extends StatefulWidget {
  const _EditSheet({
    required this.run,
    required this.schema,
    required this.save,
  });

  final ToolRun run;
  final Map<String, Object?> schema;
  final Future<String?> Function(Map<String, Object?> args) save;

  @override
  State<_EditSheet> createState() => _EditSheetState();
}

class _EditSheetState extends State<_EditSheet> {
  late final Map<String, Object?> _values = Map.of(
    (widget.run.arguments! as Map).cast<String, Object?>(),
  );
  final Map<String, TextEditingController> _text = {};
  String? _error;
  bool _saving = false;

  Map<String, Map<String, Object?>> get _props =>
      (widget.schema['properties']! as Map).map(
        (k, v) => MapEntry(k as String, (v as Map).cast<String, Object?>()),
      );

  List<String> get _required =>
      (widget.schema['required']! as List).cast<String>();

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _controller(String key) =>
      _text[key] ??= TextEditingController(
        text: switch (_values[key]) {
          null => '',
          final List l => l.join(', '),
          final v => '$v',
        },
      );

  /// The arguments as the fields hold them; an empty optional field is
  /// left out.
  Map<String, Object?> _collect() {
    final out = <String, Object?>{};
    for (final MapEntry(:key, value: p) in _props.entries) {
      final Object? v;
      if (_text[key] case final c?) {
        final s = c.text.trim();
        v = s.isEmpty
            ? null
            : switch (p['type']) {
                'integer' => int.tryParse(s) ?? s,
                'number' => num.tryParse(s) ?? s,
                'array' => [
                  for (final part in s.split(','))
                    if (part.trim().isNotEmpty) part.trim(),
                ],
                _ => s,
              };
      } else {
        v = _values[key];
      }
      if (v != null) out[key] = v;
    }
    return out;
  }

  Future<void> _submit() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.save(_collect());
    if (!mounted) return;
    if (error == null) {
      Navigator.pop(context);
    } else {
      setState(() {
        _saving = false;
        _error = error;
      });
    }
  }

  String _label(String key) {
    final words = key.replaceAll('_', ' ');
    return words[0].toUpperCase() + words.substring(1);
  }

  Widget _field(String key, Map<String, Object?> p) {
    final c = SuiteColors.of(context);
    final label = _required.contains(key)
        ? _label(key)
        : '${_label(key)} (optional)';
    final options = (p['enum'] as List?)?.cast<String>();
    final itemOptions = ((p['items'] as Map?)?['enum'] as List?)
        ?.cast<String>();
    if (p['type'] == 'boolean') {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label, style: AithraType.body),
        value: _values[key] == true,
        onChanged: (v) => setState(() => _values[key] = v),
      );
    }
    if (options != null) {
      return DropdownButtonFormField<String>(
        initialValue: _values[key] as String?,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final o in options) DropdownMenuItem(value: o, child: Text(o)),
        ],
        onChanged: (v) => setState(() => _values[key] = v),
      );
    }
    if (itemOptions != null) {
      final chosen = {...?(_values[key] as List?)?.cast<String>()};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: AithraType.caption.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final o in itemOptions)
                FilterChip(
                  label: Text(o),
                  selected: chosen.contains(o),
                  onSelected: (on) => setState(() {
                    on ? chosen.add(o) : chosen.remove(o);
                    _values[key] = chosen.isEmpty
                        ? null
                        : [
                            for (final x in itemOptions)
                              if (chosen.contains(x)) x,
                          ];
                  }),
                ),
            ],
          ),
        ],
      );
    }
    if (p['format'] == 'local-time') {
      final at = switch (_values[key]) {
        final String v => timeOfDay(v),
        _ => null,
      };
      return _picker(
        label,
        at == null ? '' : '${two(at.$1)}:${two(at.$2)}',
        () async {
          final time = await showTimePicker(
            context: context,
            initialTime: at == null
                ? TimeOfDay.now()
                : TimeOfDay(hour: at.$1, minute: at.$2),
          );
          if (time == null) return;
          setState(
            () => _values[key] = '${two(time.hour)}:${two(time.minute)}',
          );
        },
      );
    }
    if (p['format'] == 'local-date') {
      final at = switch (_values[key]) {
        final String v => localDate(v),
        _ => null,
      };
      return _picker(label, at == null ? '' : cardDay(at), () async {
        final start = at ?? DateTime.now();
        final day = await showDatePicker(
          context: context,
          initialDate: start,
          firstDate: DateTime(start.year - 1),
          lastDate: DateTime(start.year + 10),
        );
        if (day == null) return;
        setState(
          () => _values[key] = '${day.year}-${two(day.month)}-${two(day.day)}',
        );
      });
    }
    if (p['format'] == 'local-datetime') {
      final at = _values[key] == null
          ? null
          : DateTime.parse(_values[key]! as String);
      return InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        onTap: () async {
          final start = at ?? DateTime.now();
          final day = await showDatePicker(
            context: context,
            initialDate: start,
            firstDate: DateTime(start.year - 1),
            lastDate: DateTime(start.year + 10),
          );
          if (day == null || !mounted) return;
          final time = await showTimePicker(
            context: context,
            initialTime: TimeOfDay.fromDateTime(start),
          );
          if (time == null) return;
          setState(
            () => _values[key] =
                '${day.year}-${two(day.month)}-${two(day.day)}'
                'T${two(time.hour)}:${two(time.minute)}',
          );
        },
        child: InputDecorator(
          decoration: InputDecoration(labelText: label),
          child: Text(
            at == null ? '' : cardDayTime(at),
            style: AithraType.body.copyWith(color: c.textPrimary),
          ),
        ),
      );
    }
    final numeric = p['type'] == 'integer' || p['type'] == 'number';
    return TextField(
      controller: _controller(key),
      keyboardType: numeric
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.multiline,
      maxLines: numeric ? 1 : null,
      decoration: InputDecoration(labelText: label),
    );
  }

  /// A field that opens a platform picker on a tap.
  Widget _picker(String label, String shown, Future<void> Function() pick) {
    final c = SuiteColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
      onTap: pick,
      child: InputDecorator(
        decoration: InputDecoration(labelText: label),
        child: Text(
          shown,
          style: AithraType.body.copyWith(color: c.textPrimary),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.gutter,
        0,
        AppSpacing.gutter,
        AppSpacing.md + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.run.title,
              style: AithraType.h2.copyWith(color: c.textPrimary),
            ),
            const SizedBox(height: AppSpacing.md),
            for (final MapEntry(:key, :value) in _props.entries) ...[
              _field(key, value),
              const SizedBox(height: AppSpacing.smd),
            ],
            if (_error case final error?) ...[
              Text(
                error,
                style: AithraType.bodySmall.copyWith(color: c.negative),
              ),
              const SizedBox(height: AppSpacing.smd),
            ],
            FilledButton(
              onPressed: _saving ? null : _submit,
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}

import 'dart:collection';
import 'dart:math';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../chat/chart_spec.dart';
import '../../chat/highlight.dart';
import '../../chat/markdown.dart';
import '../../chat/visual_spec.dart';
import '../../services.dart';
import '../aithra_type.dart';
import 'chart_view.dart';
import 'math_view.dart';
import 'list_rail.dart';
import 'numbered_chip.dart';
import 'visual_card.dart';
import 'visual_view.dart';

/// Least-recently-used memo of [compute] results, so long chats reuse the
/// work for what is on screen without holding every message ever shown.
final class _Lru<V> {
  _Lru(this.capacity);

  final int capacity;
  final LinkedHashMap<String, V> _map = LinkedHashMap();

  V get(String key, V Function() compute) {
    final hit = _map.remove(key);
    if (hit != null) return _map[key] = hit;
    if (_map.length >= capacity) _map.remove(_map.keys.first);
    return _map[key] = compute();
  }
}

/// Source tags in a reply ("[lease.pdf · p.2]") that open the passage they
/// name when tapped, keyed by the tag's exact text.
class CitationScope extends InheritedWidget {
  const CitationScope({required this.open, required super.child, super.key});

  final Map<String, VoidCallback> open;

  static CitationScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CitationScope>();

  @override
  bool updateShouldNotify(CitationScope old) => !mapEquals(open, old.open);
}

/// Renders a reply's Markdown. A finished message is parsed once and its
/// blocks cached; a streaming one (with [caret]) is parsed fresh each frame
/// and never cached, since each frame's text is a one-off prefix. Within it
/// every block but the last is final text, so their inline parses still hit
/// the cache and only the growing tail is worked out anew.
///
/// When [caret] is set (the reply is still streaming) a pulsing dot follows
/// the last word. The animation is owned by the caller, so the dot keeps its
/// phase while the text around it rebuilds.
class MarkdownView extends StatefulWidget {
  const MarkdownView(this.text, {this.caret, super.key});

  final String text;
  final Animation<double>? caret;

  static final _blocks = _Lru<List<MdBlock>>(200);

  @override
  State<MarkdownView> createState() => _MarkdownViewState();
}

class _MarkdownViewState extends State<MarkdownView> {
  /// Keeps the stable part of a streaming reply parsed between frames.
  final _incremental = IncrementalMarkdown();

  /// The widgets of a streaming reply's final blocks, built once.
  final _finished = _FinishedBlocks();

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final base = AithraType.body.copyWith(color: c.textPrimary);
    final text = widget.text;
    final streaming = widget.caret != null;
    final blocks = streaming
        ? _incremental.parse(text)
        : MarkdownView._blocks.get(text, () => parseMarkdown(text));
    return _BlockColumn(
      blocks: blocks,
      base: base,
      colors: c,
      caret: widget.caret,
      finished: streaming ? _finished : null,
      finalCount: streaming ? _incremental.stableCount : 0,
    );
  }
}

/// The built widgets of a streaming reply's final blocks, so a frame
/// rebuilds only the block still growing: a widget that is the same object
/// as last frame is skipped by Flutter.
class _FinishedBlocks {
  final List<(MdBlock, ListPlace?, Widget)> _built = [];
  TextStyle? _base;
  SuiteColors? _colors;

  /// The widget of final block [i], built by [build] the first time.
  Widget at(
    int i,
    MdBlock block,
    ListPlace? place,
    TextStyle base,
    SuiteColors colors,
    Widget Function() build,
  ) {
    if (base != _base || colors != _colors) {
      _built.clear();
      _base = base;
      _colors = colors;
    }
    if (i < _built.length &&
        identical(_built[i].$1, block) &&
        _built[i].$2 == place) {
      return _built[i].$3;
    }
    _built.length = min(_built.length, i);
    final widget = build();
    if (i == _built.length) _built.add((block, place, widget));
    return widget;
  }
}

class _BlockColumn extends StatelessWidget {
  const _BlockColumn({
    required this.blocks,
    required this.base,
    required this.colors,
    this.caret,
    this.finished,
    this.finalCount = 0,
  });

  final List<MdBlock> blocks;
  final TextStyle base;
  final SuiteColors colors;
  final Animation<double>? caret;

  /// Where a streaming reply keeps the widgets of its first [finalCount]
  /// blocks, which no longer change.
  final _FinishedBlocks? finished;
  final int finalCount;

  @override
  Widget build(BuildContext context) {
    final caret = this.caret;
    final trailingCaret =
        caret != null && (blocks.isEmpty || !_inlineBlock(blocks.last));
    final step = chipSize(MediaQuery.textScalerOf(context)) + AppSpacing.smd;
    ListPlace? placeOf(int i) =>
        blocks[i] is MdListItem ? ListPlace.of(blocks, i, step: step) : null;
    Widget built(int i, ListPlace? place) => Padding(
      padding: EdgeInsets.only(top: _gapBefore(blocks, i)),
      child: _block(
        context,
        blocks[i],
        i == blocks.length - 1 ? caret : null,
        place,
        i == blocks.length - 1 ? 0 : _gapBefore(blocks, i + 1),
      ),
    );
    // A rail leads to a later block, so a finished item is built again when
    // that changes where it stands.
    Widget kept(_FinishedBlocks finished, int i) {
      final place = placeOf(i);
      return finished.at(
        i,
        blocks[i],
        place,
        base,
        colors,
        () => built(i, place),
      );
    }

    final finished = this.finished;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < blocks.length; i++)
          // The last block carries the caret, so it is built each frame.
          if (finished != null && i < finalCount && i < blocks.length - 1)
            kept(finished, i)
          else
            built(i, placeOf(i)),
        if (trailingCaret)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: _Caret(caret),
          ),
      ],
    );
  }

  static bool _inlineBlock(MdBlock b) =>
      b is MdParagraph || b is MdHeading || b is MdListItem || b is MdQuote;

  /// Headings get room above and sit close to what they introduce; list
  /// items stay tight together.
  static double _gapBefore(List<MdBlock> blocks, int i) {
    if (i == 0) return 0;
    final b = blocks[i];
    final prev = blocks[i - 1];
    if (b is MdHeading) return AppSpacing.md + 2;
    if (prev is MdHeading) return AppSpacing.xs + 2;
    if (b is MdListItem && prev is MdListItem) {
      return ListPlace.isNumbered(b) ? AppSpacing.md : AppSpacing.xs;
    }
    return AppSpacing.sm + 2;
  }

  /// A numbered item has its number in a chip, joined to the next by a
  /// rail; other items keep a bullet or a box.
  Widget _listItem(
    BuildContext context,
    MdListItem item,
    Animation<double>? caret,
    ListPlace place,
    double gapBelow,
  ) {
    final c = colors;
    final MdListItem(:text, :marker, :checked) = item;
    final numbered = ListPlace.isNumbered(item);
    final scaler = MediaQuery.textScalerOf(context);
    final chip = chipSize(scaler);
    final line = scaler.scale(base.fontSize!) * base.height!;
    final words = _InlineText(
      text,
      base: checked == true ? base.copyWith(color: c.textSecondary) : base,
      colors: c,
      caret: caret,
    );
    final row = Padding(
      padding: EdgeInsetsDirectional.only(start: place.start),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (numbered) ...[
            NumberChip(marker.substring(0, marker.length - 1), chip),
            const SizedBox(width: AppSpacing.smd),
          ] else
            SizedBox(
              width: checked != null ? 24 : 16,
              child: checked != null
                  ? Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        checked
                            ? Icons.check_box_rounded
                            : Icons.check_box_outline_blank_rounded,
                        size: 17,
                        color: checked ? c.accent : c.textTertiary,
                        semanticLabel: checked ? 'Done' : 'Not done',
                      ),
                    )
                  : Text(marker, style: base.copyWith(color: c.textTertiary)),
            ),
          Expanded(
            child: numbered
                // The first line sits level with the middle of the chip.
                ? Padding(
                    padding: EdgeInsets.only(top: max(0, (chip - line) / 2)),
                    child: words,
                  )
                : words,
          ),
        ],
      ),
    );
    if (!place.runsOn && place.through.isEmpty) return row;
    return CustomPaint(
      painter: RailPainter(
        place: place,
        chip: chip,
        gap: gapBelow,
        colour: VisualColors.of(context).hair,
        direction: Directionality.of(context),
      ),
      child: row,
    );
  }

  Widget _block(
    BuildContext context,
    MdBlock b,
    Animation<double>? caret,
    ListPlace? place,
    double gapBelow,
  ) {
    final c = colors;
    return switch (b) {
      MdHeading(:final level, :final text) => _InlineText(
        text,
        base: switch (level) {
          1 => AithraType.h1,
          2 => AithraType.h2,
          _ => AithraType.h3,
        }.copyWith(color: c.textPrimary),
        colors: c,
        caret: caret,
      ),
      MdParagraph(:final text) => _InlineText(
        text,
        base: base,
        colors: c,
        caret: caret,
      ),
      final MdListItem item => _listItem(
        context,
        item,
        caret,
        place!,
        gapBelow,
      ),
      MdQuote(:final blocks) => Container(
        padding: const EdgeInsets.only(left: AppSpacing.smd),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: c.border, width: 3)),
        ),
        child: _BlockColumn(
          blocks: blocks,
          base: base.copyWith(color: c.textSecondary),
          colors: c,
          caret: caret,
        ),
      ),
      MdRule() => Divider(color: c.hairline),
      MdCode(:final language, :final code, :final closed)
          when ChartSpec.languages.contains(language) =>
        ChartBlock(
          language: language,
          source: code,
          closed: closed || caret == null,
        ),
      MdCode(:final language, :final code, :final closed, :final title)
          when Visual.languages.contains(language) =>
        VisualBlock(
          language: language,
          source: code,
          title: title,
          closed: closed || caret == null,
        ),
      MdCode(:final language, :final code) => CodeBlock(
        language: language,
        code: code,
        streaming: caret != null,
      ),
      MdMath(:final tex) => _Equation(
        tex: tex,
        child: MathView.block(
          tex,
          base.copyWith(fontSize: (base.fontSize ?? 15) + 1),
        ),
      ),
      MdTable() => TableBlock(table: b),
    };
  }
}

/// A display equation; tapping it offers its TeX.
class _Equation extends StatelessWidget {
  const _Equation({required this.tex, required this.child});

  final String tex;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () => showModalBottomSheet<void>(
      context: context,
      builder: (sheet) {
        final c = SuiteColors.of(sheet);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.gutter,
              AppSpacing.lg,
              AppSpacing.gutter,
              AppSpacing.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Equation',
                  style: AithraType.h2.copyWith(color: c.textPrimary),
                ),
                const SizedBox(height: AppSpacing.sm),
                SelectableText(
                  tex,
                  style: AithraType.code.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: AppSpacing.lg),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    icon: const Icon(Icons.content_copy_rounded, size: 18),
                    label: const Text('Copy TeX'),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: tex));
                      Navigator.pop(sheet);
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('TeX copied')),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
    child: child,
  );
}

/// What a tap on a link offers: the address, opening it and copying it.
Future<void> showLinkSheet(BuildContext context, String url) =>
    showModalBottomSheet<void>(
      context: context,
      builder: (sheet) {
        final c = SuiteColors.of(sheet);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.gutter,
              AppSpacing.lg,
              AppSpacing.gutter,
              AppSpacing.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Link',
                  style: AithraType.h2.copyWith(color: c.textPrimary),
                ),
                const SizedBox(height: AppSpacing.sm),
                SelectableText(
                  url,
                  style: AithraType.bodySmall.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Opening it leaves Aithra and goes online.',
                  style: AithraType.caption.copyWith(color: c.textTertiary),
                ),
                const SizedBox(height: AppSpacing.lg),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.content_copy_rounded, size: 18),
                      label: const Text('Copy'),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: url));
                        Navigator.pop(sheet);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Link copied')),
                        );
                      },
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton.icon(
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: const Text('Open'),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final native = context.services.native;
                        Navigator.pop(sheet);
                        if (!await native.openUrl(url)) {
                          messenger.showSnackBar(
                            const SnackBar(
                              content: Text('No app on this phone opens it'),
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );

/// A Markdown table in a card. A ✓ a model puts after a cell marks the better
/// option of its row, which then stands out from the others. Columns share
/// the card's width and wrap; a table whose words cannot fit scrolls
/// sideways.
class TableBlock extends StatelessWidget {
  const TableBlock({required this.table, super.key});

  final MdTable table;

  static const _between = 12.0;
  static const _maxColumn = 260.0;
  static const _tick = 18.0;

  /// The card's padding and border, on both sides.
  static const _frame = 2 * (AppSpacing.md + 1);

  /// Each column's width when its widest cell is on one line, and when its
  /// longest word is, measured as plain text so the table never asks its
  /// cells for intrinsic sizes.
  (List<double>, List<double>) _measure(TextScaler scaler, TextStyle style) {
    // An icon set in a line grows with the reader's text size.
    final tick = scaler.scale(_tick);
    final natural = List.filled(table.header.length, 0.0);
    final least = List.filled(table.header.length, 0.0);
    for (final (r, row) in [table.header, ...table.rows].indexed) {
      for (final (i, cell) in row.indexed) {
        final (:text, :ticked) = splitTick(cell);
        final bold = style.copyWith(
          fontWeight: r == 0 || ticked ? FontWeight.w600 : FontWeight.w400,
        );
        final plain = plainPreview(text);
        final extra =
            (ticked ? tick : 0) +
            (i == 0 ? 0 : _between) +
            (r == 0 && i == row.length - 1 ? VisualCard.menuRoom : 0);
        final wide = min(textWidth(plain, bold, scaler), _maxColumn);
        // The last two words of a ticked cell stay together, so the tick
        // does not wrap onto a line of its own.
        final words = plain.split(' ');
        final narrow = ticked
            ? textWidth(
                words.skip(max(0, words.length - 2)).join(' '),
                bold,
                scaler,
              )
            : textWidth(plain, bold, scaler, longestWord: true);
        natural[i] = max(natural[i], wide + extra);
        least[i] = max(least[i], min(narrow, wide) + extra);
      }
    }
    return (natural, least);
  }

  /// The column widths in [available]: the natural ones spread to fill it, or
  /// shrunk towards their longest words.
  static List<double> _fit(
    List<double> natural,
    List<double> least,
    double available,
  ) {
    double sum(List<double> l) => l.fold(0.0, (a, b) => a + b);
    final wide = sum(natural), narrow = sum(least);
    if (wide <= available) {
      return [for (final w in natural) w * available / max(wide, 1)];
    }
    if (narrow >= available) return least;
    final share = (available - narrow) / (wide - narrow);
    return [
      for (var i = 0; i < natural.length; i++)
        least[i] + (natural[i] - least[i]) * share,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final colors = SuiteColors.of(context);
    final style = visualText(14, c.ink);
    final (natural, least) = _measure(MediaQuery.textScalerOf(context), style);
    TextAlign align(int i) => switch (table.align[i]) {
      MdAlign.start => TextAlign.start,
      MdAlign.center => TextAlign.center,
      MdAlign.end => TextAlign.end,
    };
    Widget cell(
      String source,
      int column, {
      required bool head,
      required bool decided,
    }) {
      final (:text, :ticked) = splitTick(source);
      final base = head
          ? style.copyWith(fontWeight: FontWeight.w600)
          : column == 0
          ? style.copyWith(color: c.dim, fontSize: 13)
          : ticked
          ? style.copyWith(fontWeight: FontWeight.w600)
          // Beside a better option, the others step back.
          : decided
          ? style.copyWith(color: c.dim)
          : style;
      return Padding(
        padding: EdgeInsetsDirectional.only(
          start: column == 0 ? 0 : _between,
          top: head ? 0 : 11,
          bottom: head ? 10 : 11,
        ),
        child: _InlineText(
          text,
          base: base,
          colors: colors,
          textAlign: align(column),
          trailing: ticked
              ? Padding(
                  padding: const EdgeInsetsDirectional.only(start: 4),
                  child: Icon(
                    Icons.check_rounded,
                    size: 14,
                    color: c.accent,
                    semanticLabel: '✓',
                  ),
                )
              : null,
        ),
      );
    }

    Widget grid(List<double> widths) => Table(
      columnWidths: {
        for (final (i, w) in widths.indexed) i: FixedColumnWidth(w),
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      border: TableBorder(horizontalInside: BorderSide(color: c.hair)),
      children: [
        TableRow(
          children: [
            for (final (i, h) in table.header.indexed)
              cell(h, i, head: true, decided: false),
          ],
        ),
        for (final row in table.rows)
          TableRow(
            children: [
              for (final (i, v) in row.indexed)
                cell(
                  v,
                  i,
                  head: false,
                  decided: row.skip(1).any((v) => splitTick(v).ticked),
                ),
            ],
          ),
      ],
    );

    return ContentDirection(
      content: [...table.header, for (final r in table.rows) ...r].join(' '),
      child: LayoutBuilder(
        builder: (context, box) {
          final available = box.maxWidth - _frame;
          final widths = _fit(natural, least, available);
          final wide = widths.fold(0.0, (a, b) => a + b);
          return VisualCard(
            width: wide <= available + 0.5 ? null : wide + _frame,
            name: 'Table',
            copyText: tableTsv(table),
            copyLabel: 'Copy table',
            copied: 'Table copied',
            child: grid(widths),
          );
        },
      ),
    );
  }
}

/// One run of inline Markdown. Inline code is drawn as a rounded chip
/// painted behind the glyphs by [_ChipParagraph], so it wraps with the text
/// and costs no extra widgets.
class _InlineText extends StatefulWidget {
  const _InlineText(
    this.text, {
    required this.base,
    required this.colors,
    this.caret,
    this.textAlign = TextAlign.start,
    this.trailing,
  });

  final String text;
  final TextStyle base;
  final SuiteColors colors;
  final Animation<double>? caret;
  final TextAlign textAlign;

  /// Set after the last word.
  final Widget? trailing;

  @override
  State<_InlineText> createState() => _InlineTextState();
}

class _InlineTextState extends State<_InlineText> {
  /// Hair spaces pad each chip so its rounded edge clears the glyphs.
  static const _pad = ' ';

  /// Inline parses of final text (finished replies, and every block of a
  /// streaming reply but the one still growing).
  static final _inlines = _Lru<List<MdSpan>>(600);

  final _math = InlineMath();

  /// Tap handlers for this paragraph's links, by address; kept across
  /// rebuilds and released with the paragraph.
  final Map<String, TapGestureRecognizer> _links = {};

  @override
  void dispose() {
    for (final r in [..._links.values, ..._cites.values]) {
      r.dispose();
    }
    super.dispose();
  }

  /// Tap handlers for source tags, by tag.
  final Map<String, TapGestureRecognizer> _cites = {};

  /// [text] with each known source tag as a tappable accent-coloured span.
  List<InlineSpan> _withCitations(
    String text,
    TextStyle style,
    Map<String, VoidCallback> open,
    Color accent,
    double fontSize,
  ) {
    final spans = <InlineSpan>[];
    var from = 0;
    while (from < text.length) {
      int? hitAt;
      String? hit;
      for (final tag in open.keys) {
        final at = text.indexOf(tag, from);
        if (at >= 0 && (hitAt == null || at < hitAt)) {
          hitAt = at;
          hit = tag;
        }
      }
      if (hit == null || hitAt == null) break;
      if (hitAt > from) {
        spans.add(TextSpan(text: text.substring(from, hitAt), style: style));
      }
      spans.add(
        TextSpan(
          text: hit,
          style: style.copyWith(
            color: accent,
            fontWeight: FontWeight.w600,
            fontSize: fontSize - 1.5,
          ),
          recognizer: (_cites[hit] ??= TapGestureRecognizer())
            ..onTap = open[hit],
        ),
      );
      from = hitAt + hit.length;
    }
    if (from < text.length) {
      spans.add(TextSpan(text: text.substring(from), style: style));
    }
    return spans;
  }

  TapGestureRecognizer _link(String url) =>
      _links[url] ??= TapGestureRecognizer()
        ..onTap = () => showLinkSheet(context, url);

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final base = widget.base;
    final runs = widget.caret == null
        ? _inlines.get(widget.text, () => parseInline(widget.text))
        : parseInline(widget.text);
    final math = _math.spansFor([
      for (final s in runs)
        if (s.style == InlineStyle.math || s.style == InlineStyle.displayMath)
          (
            tex: s.text,
            display: s.style == InlineStyle.displayMath,
            style: base,
          ),
    ]);
    var equation = 0;
    final chips = <TextRange>[];
    var offset = 0;
    final children = <InlineSpan>[];
    final linkStyle = TextStyle(
      color: c.accent,
      decoration: TextDecoration.underline,
      decorationColor: c.accent.withValues(alpha: 0.5),
    );
    const strike = TextStyle(decoration: TextDecoration.lineThrough);
    for (final s in runs) {
      if (s.style == InlineStyle.math || s.style == InlineStyle.displayMath) {
        final spans = math[equation++];
        children.addAll(spans);
        // Widget spans stand for one placeholder character each, and the
        // spans between them are single spaces.
        offset += spans.length;
        continue;
      }
      final url = s.url;
      final recognizer = url == null ? null : _link(url);
      if (s.style == InlineStyle.code) {
        final t = '$_pad${s.text}$_pad';
        chips.add(TextRange(start: offset, end: offset + t.length));
        children.add(
          TextSpan(
            text: t,
            recognizer: recognizer,
            style: AithraType.code.copyWith(
              color: url == null ? c.textPrimary : c.accent,
              fontSize: (base.fontSize ?? 15) - 2,
            ),
          ),
        );
        offset += t.length;
        continue;
      }
      var style = switch (s.style) {
        InlineStyle.plain ||
        InlineStyle.code ||
        InlineStyle.math ||
        InlineStyle.displayMath => null,
        InlineStyle.bold => const TextStyle(fontWeight: FontWeight.w600),
        InlineStyle.italic => const TextStyle(fontStyle: FontStyle.italic),
        InlineStyle.boldItalic => const TextStyle(
          fontWeight: FontWeight.w600,
          fontStyle: FontStyle.italic,
        ),
        InlineStyle.link => linkStyle,
      };
      if (s.strike) style = style?.merge(strike) ?? strike;
      final cites = CitationScope.maybeOf(context)?.open;
      if (cites != null && cites.isNotEmpty && recognizer == null) {
        children.addAll(
          _withCitations(
            s.text,
            style ?? const TextStyle(),
            cites,
            c.accent,
            base.fontSize ?? 15,
          ),
        );
      } else {
        children.add(
          TextSpan(text: s.text, style: style, recognizer: recognizer),
        );
      }
      offset += s.text.length;
    }
    if (widget.trailing case final trailing?) {
      children.add(
        WidgetSpan(alignment: PlaceholderAlignment.middle, child: trailing),
      );
    }
    final caret = widget.caret;
    if (caret != null) {
      children.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: const EdgeInsets.only(left: 4),
            child: _Caret(caret),
          ),
        ),
      );
    }
    return _ChipText(
      text: TextSpan(style: base, children: children),
      chips: chips,
      chipColor: c.surfaceAlt,
      chipBorder: c.hairline,
      textScaler: MediaQuery.textScalerOf(context),
      textAlign: widget.textAlign,
      selectionRegistrar: SelectionContainer.maybeOf(context),
      selectionColor: DefaultSelectionStyle.of(context).selectionColor,
    );
  }
}

class _ChipText extends RichText {
  _ChipText({
    required super.text,
    required this.chips,
    required this.chipColor,
    required this.chipBorder,
    required super.textScaler,
    required super.textAlign,
    required super.selectionRegistrar,
    required super.selectionColor,
  });

  final List<TextRange> chips;
  final Color chipColor;
  final Color chipBorder;

  @override
  RenderParagraph createRenderObject(BuildContext context) => _ChipParagraph(
    text,
    textDirection: Directionality.of(context),
    textScaler: textScaler,
    textAlign: textAlign,
    locale: Localizations.maybeLocaleOf(context),
    registrar: selectionRegistrar,
    selectionColor: selectionColor,
    chips: chips,
    chipColor: chipColor,
    chipBorder: chipBorder,
  );

  @override
  void updateRenderObject(BuildContext context, RenderParagraph renderObject) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _ChipParagraph)
      ..chips = chips
      ..chipColor = chipColor
      ..chipBorder = chipBorder;
  }
}

class _ChipParagraph extends RenderParagraph {
  _ChipParagraph(
    super.text, {
    required super.textDirection,
    required super.textScaler,
    required super.textAlign,
    required super.locale,
    required super.registrar,
    required super.selectionColor,
    required List<TextRange> chips,
    required Color chipColor,
    required Color chipBorder,
  }) : _chips = chips,
       _chipColor = chipColor,
       _chipBorder = chipBorder;

  List<TextRange> _chips;
  set chips(List<TextRange> v) {
    if (_listEquals(v, _chips)) return;
    _chips = v;
    markNeedsLayout();
  }

  Color _chipColor;
  set chipColor(Color v) {
    if (v == _chipColor) return;
    _chipColor = v;
    markNeedsPaint();
  }

  Color _chipBorder;
  set chipBorder(Color v) {
    if (v == _chipBorder) return;
    _chipBorder = v;
    markNeedsPaint();
  }

  /// Chip rectangles for the current layout; filled on first paint (text
  /// boxes are only readable once layout has finished) and reused after.
  List<RRect>? _rects;

  static bool _listEquals(List<TextRange> a, List<TextRange> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void performLayout() {
    super.performLayout();
    _rects = null;
  }

  List<RRect> _layoutRects() => [
    for (final r in _chips)
      for (final box in getBoxesForSelection(
        TextSelection(baseOffset: r.start, extentOffset: r.end),
      ))
        RRect.fromLTRBR(
          box.left,
          box.top + 1,
          box.right,
          box.bottom - 1,
          const Radius.circular(5),
        ),
  ];

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_chips.isNotEmpty) {
      final fill = Paint()..color = _chipColor;
      final stroke = Paint()
        ..color = _chipBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1;
      for (final r in _rects ??= _layoutRects()) {
        final shifted = r.shift(offset);
        context.canvas
          ..drawRRect(shifted, fill)
          ..drawRRect(shifted.deflate(0.5), stroke);
      }
    }
    super.paint(context, offset);
  }
}

/// The streaming indicator: a small accent dot that breathes.
class _Caret extends StatelessWidget {
  const _Caret(this.animation);

  final Animation<double> animation;

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: animation,
    child: Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: SuiteColors.of(context).accent,
        shape: BoxShape.circle,
      ),
    ),
  );
}

/// Code with a language label, copy button, light syntax colouring and
/// horizontal scrolling. Edge fades show when lines run past the card.
class CodeBlock extends StatefulWidget {
  const CodeBlock({
    required this.language,
    required this.code,
    this.streaming = false,
    super.key,
  });

  final String language;
  final String code;

  /// Whether [code] is still being written. Its highlighting then grows
  /// with it in this block and stays out of the shared cache, where every
  /// streamed prefix would push out a finished block.
  final bool streaming;

  static final _cache = _Lru<List<CodeToken>>(100);

  /// The highlighting of a finished block, shared by every block showing
  /// the same code.
  static List<CodeToken> tokens(String language, String code) =>
      _cache.get('$language\u0000$code', () => highlight(code, language));

  @override
  State<CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<CodeBlock> {
  /// Whether content lies past the left and right edges.
  final _overflow = ValueNotifier<(bool, bool)>((false, false));

  /// The highlighting of the code while it streams.
  IncrementalHighlight? _growing;

  /// While streaming, the settled lines as one text, kept while no line
  /// settles: the same widget is not built or laid out again, so a frame
  /// lays out only the line being written.
  Widget? _settledText;
  List<CodeToken>? _settledFor;
  TextStyle? _settledStyle;
  Map<TokenKind, TextStyle?>? _settledPalette;

  @override
  void didUpdateWidget(CodeBlock old) {
    super.didUpdateWidget(old);
    if (!widget.streaming) {
      _growing = null;
      _settledText = null;
      _settledFor = null;
    }
  }

  static List<InlineSpan> _spans(
    List<CodeToken> tokens,
    Map<TokenKind, TextStyle?> palette,
  ) => [for (final t in tokens) TextSpan(text: t.text, style: palette[t.kind])];

  Widget _code(TextStyle style, Map<TokenKind, TextStyle?> palette) {
    if (!widget.streaming) {
      return Text.rich(
        TextSpan(
          style: style,
          children: _spans(
            CodeBlock.tokens(widget.language, widget.code),
            palette,
          ),
        ),
        softWrap: false,
      );
    }
    final growing = _growing ??= IncrementalHighlight();
    growing.of(widget.code, widget.language);
    final settled = growing.settledLines;
    if (!identical(settled, _settledFor) ||
        style != _settledStyle ||
        !mapEquals(palette, _settledPalette)) {
      _settledFor = settled;
      _settledStyle = style;
      _settledPalette = palette;
      _settledText = settled.isEmpty
          ? null
          : Text.rich(
              TextSpan(style: style, children: _spans(settled, palette)),
              softWrap: false,
            );
    }
    final line = Text.rich(
      TextSpan(style: style, children: _spans(growing.lastLine, palette)),
      softWrap: false,
    );
    final settledText = _settledText;
    return settledText == null
        ? line
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [settledText, line],
          );
  }

  @override
  void dispose() {
    _overflow.dispose();
    super.dispose();
  }

  bool _onMetrics(ScrollMetrics m) {
    _overflow.value = (
      m.pixels > m.minScrollExtent + 0.5,
      m.pixels < m.maxScrollExtent - 0.5,
    );
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark
        ? Color.alphaBlend(const Color(0x0AFFFFFF), c.surface)
        : c.surfaceAlt;
    final palette = _palette(c, dark);
    final code = AithraType.code.copyWith(color: c.textPrimary);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(color: c.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            constraints: const BoxConstraints(minHeight: 36),
            padding: const EdgeInsets.only(left: AppSpacing.smd),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.hairline)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.language.isEmpty ? 'code' : widget.language,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AithraType.caption.copyWith(color: c.textTertiary),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Copy code',
                  iconSize: 16,
                  icon: const Icon(Icons.content_copy_rounded),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: widget.code));
                    HapticFeedback.selectionClick();
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Code copied')),
                    );
                  },
                ),
              ],
            ),
          ),
          Stack(
            children: [
              NotificationListener<ScrollMetricsNotification>(
                onNotification: (n) => _onMetrics(n.metrics),
                child: NotificationListener<ScrollNotification>(
                  onNotification: (n) =>
                      n.depth == 0 ? _onMetrics(n.metrics) : false,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.smd,
                      AppSpacing.smd,
                      AppSpacing.smd,
                      AppSpacing.smd,
                    ),
                    child: _code(code, palette),
                  ),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: ValueListenableBuilder<(bool, bool)>(
                    valueListenable: _overflow,
                    builder: (context, o, _) => Row(
                      children: [
                        _Fade(color: bg, visible: o.$1, toRight: false),
                        const Spacer(),
                        _Fade(color: bg, visible: o.$2, toRight: true),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static Map<TokenKind, TextStyle?> _palette(SuiteColors c, bool dark) => {
    TokenKind.plain: null,
    TokenKind.keyword: TextStyle(
      color: dark ? const Color(0xFFC4A7FF) : const Color(0xFF7A3FD1),
    ),
    TokenKind.string: TextStyle(
      color: dark ? const Color(0xFF9FD89A) : const Color(0xFF2F7A34),
    ),
    TokenKind.number: TextStyle(color: c.accent),
    TokenKind.comment: TextStyle(
      color: c.textTertiary,
      fontStyle: FontStyle.italic,
    ),
  };
}

class _Fade extends StatelessWidget {
  const _Fade({
    required this.color,
    required this.visible,
    required this.toRight,
  });

  final Color color;
  final bool visible;
  final bool toRight;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: visible ? 1 : 0,
    duration: AppMotion.fast,
    child: Container(
      width: 28,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: toRight ? Alignment.centerLeft : Alignment.centerRight,
          end: toRight ? Alignment.centerRight : Alignment.centerLeft,
          colors: [color.withValues(alpha: 0), color],
        ),
      ),
    ),
  );
}

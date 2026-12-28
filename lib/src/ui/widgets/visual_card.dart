import 'dart:ui' as ui;

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../services.dart';
import '../aithra_type.dart';

/// The colours of the drawings. The series colours are told apart by
/// colour-blind readers on [card]; text is drawn only in [ink] and [dim],
/// or in [onSeries] inside a filled mark.
class VisualColors {
  const VisualColors._({
    required this.card,
    required this.hair,
    required this.ink,
    required this.dim,
    required this.accent,
    required this.series,
    required this.grey,
    required this.soft,
    required this.chip,
    required this.onSeries,
  });

  static const light = VisualColors._(
    card: AppColors.white,
    hair: AppColors.gray200,
    ink: AppColors.gray900,
    dim: Color(0xFF5F6775),
    accent: Color(0xFFC2410C),
    series: [Color(0xFFC2410C), Color(0xFF2F78C4), Color(0xFF8A6A00)],
    grey: AppColors.gray300,
    soft: Color(0xFFE7A98A),
    chip: Color(0xFFFFF1E8),
    onSeries: AppColors.white,
  );

  static const dark = VisualColors._(
    card: Color(0xFF1B1C20),
    hair: Color(0xFF30333B),
    ink: Color(0xFFF3F4F6),
    dim: Color(0xFFA2A9B5),
    accent: Color(0xFFE8762F),
    series: [Color(0xFFE8762F), Color(0xFF4C8FDB), Color(0xFFA98A1F)],
    grey: Color(0xFF454A55),
    soft: Color(0xFF8A5134),
    chip: Color(0xFF3A2216),
    onSeries: AppColors.gray900,
  );

  static VisualColors of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  final Color card;
  final Color hair;
  final Color ink;
  final Color dim;
  final Color accent;
  final List<Color> series;

  /// What is left over ("Other"), and what is done.
  final Color grey;
  final Color soft;
  final Color chip;
  final Color onSeries;

  /// The colour of series [i]. Past the checked colours they repeat, and
  /// the drawing marks the repeat by something other than colour.
  Color seriesAt(int i) => series[i % series.length];
}

/// Text in a drawing, in the app's font.
TextStyle visualText(
  double size,
  Color color, {
  FontWeight weight = FontWeight.w400,
  double height = 1.45,
}) => TextStyle(
  fontFamily: AithraType.body.fontFamily,
  fontSize: size,
  fontWeight: weight,
  color: color,
  height: height,
  letterSpacing: 0,
  leadingDistribution: TextLeadingDistribution.even,
);

/// [text], such as a number with its unit, kept in left-to-right order
/// inside a line that reads the other way (a Unicode isolate).
String leftToRight(String text) => '\u2066$text\u2069';

/// The width of [text] on one line, or of its longest word, below which it
/// would break inside a word.
double textWidth(
  String text,
  TextStyle style,
  TextScaler scaler, {
  bool longestWord = false,
}) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout();
  // A paragraph's least width is that of its longest unbreakable run.
  final width = longestWord
      ? painter.minIntrinsicWidth
      : painter.maxIntrinsicWidth;
  painter.dispose();
  return width.ceilToDouble();
}

final _letter = RegExp(r'\p{L}', unicode: true);

/// The direction the content reads in, by its first letter (the Unicode
/// bidirectional algorithm's rule for a paragraph); null when it has none.
TextDirection? directionOf(String content) {
  for (final rune in content.runes) {
    if (!_letter.hasMatch(String.fromCharCode(rune))) continue;
    final rtl =
        (rune >= 0x0590 && rune <= 0x08FF) ||
        (rune >= 0xFB1D && rune <= 0xFDFF) ||
        (rune >= 0xFE70 && rune <= 0xFEFF) ||
        (rune >= 0x10800 && rune <= 0x10FFF) ||
        (rune >= 0x1E800 && rune <= 0x1EFFF);
    return rtl ? TextDirection.rtl : TextDirection.ltr;
  }
  return null;
}

/// Lays [child] out in the direction [content] reads in.
class ContentDirection extends StatelessWidget {
  const ContentDirection({
    required this.content,
    required this.child,
    super.key,
  });

  final String content;
  final Widget child;

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: directionOf(content) ?? Directionality.of(context),
    child: child,
  );
}

/// The card a drawing sits in: title, the drawing, and a menu in its top
/// corner that copies it as text or takes it as a picture. The picture is the
/// card without the menu. A drawing with no title keeps [menuRoom] clear at
/// the end of its first line.
class VisualCard extends StatefulWidget {
  const VisualCard({
    required this.name,
    required this.copyText,
    required this.child,
    this.title = '',
    this.subtitle = '',
    this.copyLabel = 'Copy text',
    this.copied = 'Copied',
    this.width,
    super.key,
  });

  static const menuRoom = 24.0;

  /// What a saved or shared picture is called.
  final String name;
  final String title;
  final String subtitle;
  final String copyText;
  final String copyLabel;
  final String copied;
  final Widget child;

  /// The card's width when its content needs more than there is; it then
  /// scrolls sideways, and a picture holds all of it.
  final double? width;

  @override
  State<VisualCard> createState() => _VisualCardState();
}

enum _Action { copy, share, save }

class _VisualCardState extends State<VisualCard> {
  final _boundary = GlobalKey();

  Future<Uint8List> _png() async {
    final boundary =
        _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  }

  Future<void> _run(_Action action) async {
    final messenger = ScaffoldMessenger.of(context);
    void say(String text) =>
        messenger.showSnackBar(SnackBar(content: Text(text)));
    switch (action) {
      case _Action.copy:
        await Clipboard.setData(ClipboardData(text: widget.copyText));
        await HapticFeedback.selectionClick();
        say(widget.copied);
      case _Action.share:
        final native = context.services.native;
        await native.shareImage(await _png(), widget.name);
      case _Action.save:
        final native = context.services.native;
        await native.saveImage(await _png(), widget.name);
        say('Saved to Pictures/Aithra');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final titled = widget.title.isNotEmpty;
    final menu = SizedBox.square(
      dimension: 32,
      child: PopupMenuButton<_Action>(
        tooltip: 'Copy, share or save',
        padding: EdgeInsets.zero,
        iconSize: 18,
        icon: Icon(Icons.more_horiz_rounded, color: c.dim),
        onSelected: _run,
        itemBuilder: (_) => [
          PopupMenuItem(value: _Action.copy, child: Text(widget.copyLabel)),
          const PopupMenuItem(value: _Action.share, child: Text('Share image')),
          const PopupMenuItem(value: _Action.save, child: Text('Save image')),
        ],
      ),
    );
    final card = RepaintBoundary(
      key: _boundary,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: c.card,
          border: Border.all(color: c.hair),
          borderRadius: BorderRadius.circular(AppSpacing.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (titled)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 28),
                child: Text(
                  widget.title,
                  style: visualText(15, c.ink, weight: FontWeight.w600),
                ),
              ),
            if (widget.subtitle.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(widget.subtitle, style: visualText(12, c.dim)),
              ),
            if (titled)
              SizedBox(height: widget.subtitle.isEmpty ? 14 : AppSpacing.smd),
            widget.child,
          ],
        ),
      ),
    );
    // A card that scrolls has no corner that stays put, so its menu goes
    // below it.
    if (widget.width case final width?) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(width: width, child: card),
          ),
          menu,
        ],
      );
    }
    return Stack(
      children: [
        card,
        PositionedDirectional(top: titled ? 11 : 6, end: 6, child: menu),
      ],
    );
  }
}

/// A key to the colours, in two columns when every name fits in one.
class Legend extends StatelessWidget {
  const Legend({required this.entries, super.key});

  final List<(Color, String)> entries;

  @override
  Widget build(BuildContext context) {
    final c = VisualColors.of(context);
    final style = visualText(13, c.ink, weight: FontWeight.w500);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        const mark = 18.0;
        final half = (box.maxWidth / 2).floorToDouble().clamp(0.0, 150.0);
        final columns = entries.every(
          (e) => mark + textWidth(e.$2, style, scaler) <= half,
        );
        return Wrap(
          spacing: columns ? 0 : AppSpacing.md,
          runSpacing: 5,
          children: [
            for (final (color, label) in entries)
              SizedBox(
                width: columns ? half : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(child: Text(label, style: style)),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

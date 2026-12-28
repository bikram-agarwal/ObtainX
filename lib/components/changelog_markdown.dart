import 'package:easy_localization/easy_localization.dart' show tr;
import 'package:flutter/gestures.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

/// GitHub-flavored Markdown alert types (`> [!NOTE]`, `> [!TIP]`, etc.).
enum GitHubAlertType {
  note,
  tip,
  important,
  warning,
  caution;

  static GitHubAlertType? tryParse(String? rawType) {
    return switch (rawType?.toLowerCase()) {
      'note' => GitHubAlertType.note,
      'tip' => GitHubAlertType.tip,
      'important' => GitHubAlertType.important,
      'warning' => GitHubAlertType.warning,
      'caution' => GitHubAlertType.caution,
      _ => null,
    };
  }
}

final RegExp _fenceOpenPattern = RegExp(r'^[ ]{0,3}(`{3,}|~{3,})');
final RegExp _inlineCodeOrSubscriptPattern = RegExp(
  r'(`+)[\s\S]*?\1|<sub(?:\s[^>]*)?>([\s\S]*?)</sub>',
  caseSensitive: false,
);
final RegExp _leadingOrTrailingNewlinesPattern = RegExp(r'^\s*\n+|\n+\s*$');
final RegExp _blankLineSeparatorPattern = RegExp(r'\n[ \t]*\n');

/// Normalizes multi-line `<sub>...</sub>` HTML blocks outside fenced and
/// inline code so CommonMark's HTML-block rule (condition 7, triggered when
/// `<sub>` appears alone on a line) does not swallow them as literal raw text.
String normalizeChangeLogSubscriptBlocks(String markdown) {
  final String normalizedLineEndings = markdown
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  if (!normalizedLineEndings.contains('<') ||
      !normalizedLineEndings.toLowerCase().contains('<sub')) {
    return normalizedLineEndings;
  }

  final List<String> lines = normalizedLineEndings.split('\n');
  final StringBuffer resultBuffer = StringBuffer();
  final StringBuffer proseBuffer = StringBuffer();
  String? activeFenceChar;
  int activeFenceLength = 0;

  void flushProseBuffer() {
    if (proseBuffer.isEmpty) return;
    resultBuffer.write(_normalizeSubscriptsInProse(proseBuffer.toString()));
    proseBuffer.clear();
  }

  for (int lineIndex = 0; lineIndex < lines.length; lineIndex++) {
    final String line = lines[lineIndex];
    final bool hasFollowingLine = lineIndex < lines.length - 1;
    if (activeFenceChar == null) {
      final Match? fenceMatch = _fenceOpenPattern.firstMatch(line);
      if (fenceMatch != null) {
        final String fenceMarker = fenceMatch.group(1)!;
        final String fenceChar = fenceMarker[0];
        final String infoString = line.substring(fenceMatch.end);
        // CommonMark: backtick fences cannot contain backticks in info string.
        if (fenceChar != '`' || !infoString.contains('`')) {
          flushProseBuffer();
          activeFenceChar = fenceChar;
          activeFenceLength = fenceMarker.length;
          resultBuffer.write(line);
          if (hasFollowingLine) resultBuffer.write('\n');
          continue;
        }
      }
      proseBuffer.write(line);
      if (hasFollowingLine) proseBuffer.write('\n');
    } else {
      resultBuffer.write(line);
      if (hasFollowingLine) resultBuffer.write('\n');
      final RegExp closingFencePattern = RegExp(
        '^[ ]{0,3}${RegExp.escape(activeFenceChar)}{$activeFenceLength,}[ \\t]*\$',
      );
      if (closingFencePattern.hasMatch(line)) {
        activeFenceChar = null;
        activeFenceLength = 0;
      }
    }
  }
  flushProseBuffer();
  return resultBuffer.toString();
}

String _normalizeSubscriptsInProse(String prose) {
  return prose.replaceAllMapped(_inlineCodeOrSubscriptPattern, (Match match) {
    // Preserve inline backtick code spans verbatim.
    if (match.group(1) != null) return match.group(0)!;
    final String innerContent = match.group(2) ?? '';
    if (!innerContent.contains('\n')) return match.group(0)!;

    final String trimmed = innerContent.replaceAll(
      _leadingOrTrailingNewlinesPattern,
      '',
    );
    if (trimmed.isEmpty) return '';
    if (!_blankLineSeparatorPattern.hasMatch(trimmed)) {
      return '<sub>$trimmed</sub>';
    }
    final List<String> paragraphs = trimmed
        .split(_blankLineSeparatorPattern)
        .map((String paragraph) => paragraph.trim())
        .where((String paragraph) => paragraph.isNotEmpty)
        .map((String paragraph) => '<sub>$paragraph</sub>')
        .toList(growable: false);
    return paragraphs.join('\n\n');
  });
}

/// Renders changelog Markdown with ObtainX's styling, `<sub>` subscript
/// support, and GitHub-style alert callouts (`[!NOTE]`, `[!TIP]`,
/// `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`).
class ChangeLogMarkdown extends StatefulWidget {
  const ChangeLogMarkdown({
    super.key,
    required this.data,
    required this.onTapLink,
    this.fitContent = false,
  });

  final String data;
  final MarkdownTapLinkCallback onTapLink;
  final bool fitContent;

  @override
  State<ChangeLogMarkdown> createState() => _ChangeLogMarkdownState();
}

class _ChangeLogMarkdownState extends State<ChangeLogMarkdown> {
  final List<TapGestureRecognizer> _subLinkRecognizers =
      <TapGestureRecognizer>[];

  @override
  void didUpdateWidget(ChangeLogMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data != oldWidget.data) {
      _disposeSubLinkRecognizers();
    }
  }

  @override
  void dispose() {
    _disposeSubLinkRecognizers();
    super.dispose();
  }

  void _disposeSubLinkRecognizers() {
    for (final TapGestureRecognizer recognizer in _subLinkRecognizers) {
      recognizer.dispose();
    }
    _subLinkRecognizers.clear();
  }

  TapGestureRecognizer _createSubLinkRecognizer(
    String text,
    String? href,
    String title,
  ) {
    final TapGestureRecognizer recognizer = TapGestureRecognizer()
      ..onTap = () {
        widget.onTapLink(text, href, title);
      };
    _subLinkRecognizers.add(recognizer);
    return recognizer;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;
    final TextTheme textTheme = theme.textTheme;
    final MarkdownStyleSheet styleSheet =
        MarkdownStyleSheet.fromMaterialUiTheme(theme).merge(
          MarkdownStyleSheet(
            a: TextStyle(
              color: colorScheme.primary,
              fontWeight: FontWeight.w500,
            ),
            // MarkdownStyleSheet.fromMaterialUiTheme sets code.backgroundColor
            // to theme.cardTheme.color, which is opaque in ObtainX's theme.
            // RenderParagraph paints selection highlights behind
            // TextStyle.backgroundColor, so an opaque code background hides
            // the selection highlight on inline code and fenced code blocks
            // (#468).
            code: const TextStyle(backgroundColor: Colors.transparent),
            blockquoteDecoration: BoxDecoration(color: theme.cardColor),
          ),
        );
    final md.ExtensionSet extensionSet = md.ExtensionSet(
      <md.BlockSyntax>[
        const _GitHubAlertBlockSyntax(),
        ...md.ExtensionSet.gitHubFlavored.blockSyntaxes,
      ],
      <md.InlineSyntax>[
        _SubscriptSyntax(),
        md.EmojiSyntax(),
        ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes,
      ],
    );
    final Map<String, MarkdownElementBuilder> builders =
        <String, MarkdownElementBuilder>{};
    builders['sub'] = _SubscriptBuilder(
      colorScheme: colorScheme,
      defaultTextStyle: textTheme.bodyMedium ?? const TextStyle(fontSize: 14),
      createLink: _createSubLinkRecognizer,
    );
    builders['github-alert'] = _GitHubAlertBuilder(
      colorScheme: colorScheme,
      textTheme: textTheme,
      styleSheet: styleSheet,
      extensionSet: extensionSet,
      builders: builders,
      onTapLink: widget.onTapLink,
    );

    return MarkdownBody(
      styleSheet: styleSheet,
      data: widget.data,
      // Single newlines are line breaks in release notes
      // (upstream #2101, ad1c208e).
      softLineBreak: true,
      fitContent: widget.fitContent,
      onTapLink: widget.onTapLink,
      extensionSet: extensionSet,
      builders: builders,
    );
  }
}

/// Parses inline HTML `<sub>...</sub>` tags while still parsing nested inline
/// Markdown (bold, italic, code, links, emoji) inside the subscript span.
class _SubscriptSyntax extends md.InlineSyntax {
  _SubscriptSyntax()
    : super(
        r'<sub(?:\s[^>]*)?>([\s\S]*?)</sub>',
        startCharacter: 0x3C, // '<'
        caseSensitive: false,
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final String innerMarkdown = match.group(1) ?? '';
    final List<md.Node> children = innerMarkdown.isEmpty
        ? <md.Node>[]
        : parser.document.parseInline(innerMarkdown);
    parser.addNode(md.Element('sub', children));
    return true;
  }
}

class _SubscriptBuilder extends MarkdownElementBuilder {
  _SubscriptBuilder({
    required this.colorScheme,
    required this.defaultTextStyle,
    required this.createLink,
  });

  final ColorScheme colorScheme;
  final TextStyle defaultTextStyle;
  final TapGestureRecognizer Function(String text, String? href, String title)
  createLink;

  static const double _subscriptScale = 0.8;
  static const double _minSubscriptFontSize = 9.0;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final TextStyle baseStyle = parentStyle ?? defaultTextStyle;
    final double baseFontSize =
        baseStyle.fontSize ?? defaultTextStyle.fontSize ?? 14.0;
    final double subscriptFontSize = (baseFontSize * _subscriptScale).clamp(
      _minSubscriptFontSize,
      baseFontSize,
    );
    final TextStyle subscriptStyle = baseStyle.copyWith(
      fontSize: subscriptFontSize,
    );

    final List<TextSpan> spans = <TextSpan>[];
    _appendSpans(
      nodes: element.children ?? const <md.Node>[],
      currentStyle: subscriptStyle,
      activeRecognizer: null,
      targetSpans: spans,
    );

    if (spans.isEmpty) {
      return const Text.rich(TextSpan(text: ''));
    }
    if (spans.length == 1) {
      return Text.rich(spans.single);
    }
    // Keep outer TextSpan style null so flutter_markdown_plus's inline merger
    // preserves each child span's own style and recognizer intact.
    return Text.rich(TextSpan(children: spans));
  }

  void _appendSpans({
    required List<md.Node> nodes,
    required TextStyle currentStyle,
    required GestureRecognizer? activeRecognizer,
    required List<TextSpan> targetSpans,
  }) {
    for (final md.Node node in nodes) {
      if (node is md.Text) {
        targetSpans.add(
          TextSpan(
            text: node.text,
            style: currentStyle,
            recognizer: activeRecognizer,
          ),
        );
        continue;
      }
      if (node is! md.Element) continue;
      final List<md.Node> childNodes = node.children ?? const <md.Node>[];
      switch (node.tag) {
        case 'br':
          targetSpans.add(
            TextSpan(
              text: '\n',
              style: currentStyle,
              recognizer: activeRecognizer,
            ),
          );
        case 'strong':
          _appendSpans(
            nodes: childNodes,
            currentStyle: currentStyle.copyWith(fontWeight: FontWeight.bold),
            activeRecognizer: activeRecognizer,
            targetSpans: targetSpans,
          );
        case 'em':
          _appendSpans(
            nodes: childNodes,
            currentStyle: currentStyle.copyWith(fontStyle: FontStyle.italic),
            activeRecognizer: activeRecognizer,
            targetSpans: targetSpans,
          );
        case 'del':
          _appendSpans(
            nodes: childNodes,
            currentStyle: currentStyle.copyWith(
              decoration: TextDecoration.lineThrough,
            ),
            activeRecognizer: activeRecognizer,
            targetSpans: targetSpans,
          );
        case 'code':
          final double currentSize = currentStyle.fontSize ?? 11.2;
          _appendSpans(
            nodes: childNodes,
            currentStyle: currentStyle.copyWith(
              fontFamily: 'monospace',
              fontSize: (currentSize * 0.92).clamp(8.5, currentSize),
              backgroundColor: Colors.transparent,
            ),
            activeRecognizer: activeRecognizer,
            targetSpans: targetSpans,
          );
        case 'a':
          final String linkText = node.textContent;
          final String? href = node.attributes['href'];
          final String title = node.attributes['title'] ?? '';
          final TapGestureRecognizer linkRecognizer = createLink(
            linkText,
            href,
            title,
          );
          _appendSpans(
            nodes: childNodes,
            currentStyle: currentStyle.copyWith(
              color: colorScheme.primary,
              fontWeight: FontWeight.w500,
            ),
            activeRecognizer: linkRecognizer,
            targetSpans: targetSpans,
          );
        case 'sub':
          final double currentSize = currentStyle.fontSize ?? 11.2;
          _appendSpans(
            nodes: childNodes,
            currentStyle: currentStyle.copyWith(
              fontSize: (currentSize * _subscriptScale).clamp(
                _minSubscriptFontSize,
                currentSize,
              ),
            ),
            activeRecognizer: activeRecognizer,
            targetSpans: targetSpans,
          );
        case 'img':
          final String altText = node.attributes['alt'] ?? '';
          if (altText.isNotEmpty) {
            targetSpans.add(
              TextSpan(
                text: altText,
                style: currentStyle,
                recognizer: activeRecognizer,
              ),
            );
          }
        default:
          _appendSpans(
            nodes: childNodes,
            currentStyle: currentStyle,
            activeRecognizer: activeRecognizer,
            targetSpans: targetSpans,
          );
      }
    }
  }
}

/// Parses GitHub Alert blockquotes (`> [!NOTE]`, `> [!TIP]`, `> [!IMPORTANT]`,
/// `> [!WARNING]`, `> [!CAUTION]`) into `github-alert` elements.
///
/// Uses strict blockquote line boundaries rather than `markdown`'s built-in
/// `AlertBlockSyntax`, whose `parseChildLines` swallows non-quoted headings
/// and lists immediately following an alert without a blank line.
class _GitHubAlertBlockSyntax extends md.BlockSyntax {
  const _GitHubAlertBlockSyntax();

  static final RegExp _headerPattern = RegExp(
    r'^[ ]{0,3}>\s*\\?\[!(note|tip|important|warning|caution)\\?\]\s*$',
    caseSensitive: false,
  );
  static final RegExp _emptyQuoteLinePattern = RegExp(r'^[ ]{0,3}>\s*$');
  static final RegExp _quoteLinePattern = RegExp(r'^[ ]{0,3}>[ \t]?(.*)$');

  @override
  RegExp get pattern => _headerPattern;

  /// Returns the line offset from `parser.current` to the `[!TYPE]` header,
  /// skipping any leading blank quote lines (`>` / `> `), or `null` if this
  /// blockquote does not open with a GitHub alert header.
  int? _findHeaderOffset(md.BlockParser parser) {
    int offset = 0;
    while (true) {
      final md.Line? line = parser.peek(offset);
      if (line == null) return null;
      if (_headerPattern.hasMatch(line.content)) return offset;
      if (_emptyQuoteLinePattern.hasMatch(line.content)) {
        offset++;
        continue;
      }
      return null;
    }
  }

  @override
  bool canParse(md.BlockParser parser) => _findHeaderOffset(parser) != null;

  @override
  md.Node parse(md.BlockParser parser) {
    final int headerOffset = _findHeaderOffset(parser)!;
    for (int step = 0; step < headerOffset; step++) {
      parser.advance();
    }
    final String alertType = _headerPattern
        .firstMatch(parser.current.content)!
        .group(1)!
        .toLowerCase();
    parser.advance();

    final List<String> bodyLines = <String>[];
    bool lastLineWasBlank = false;
    bool lastLineWasCodeFence = false;

    while (!parser.isDone) {
      final String currentContent = parser.current.content;
      final Match? quoteMatch = _quoteLinePattern.firstMatch(currentContent);
      if (quoteMatch != null) {
        final String strippedLine = quoteMatch.group(1) ?? '';
        bodyLines.add(strippedLine);
        lastLineWasBlank = strippedLine.trim().isEmpty;
        lastLineWasCodeFence = _fenceOpenPattern.hasMatch(strippedLine);
        parser.advance();
        continue;
      }

      if (!lastLineWasBlank && !lastLineWasCodeFence) {
        final md.BlockSyntax matchedSyntax = parser.blockSyntaxes.firstWhere(
          (md.BlockSyntax syntax) => syntax.canParse(parser),
        );
        if (matchedSyntax is md.ParagraphSyntax) {
          bodyLines.add(currentContent);
          lastLineWasBlank = currentContent.trim().isEmpty;
          lastLineWasCodeFence = _fenceOpenPattern.hasMatch(currentContent);
          parser.advance();
          continue;
        }
      }
      break;
    }

    int startIndex = 0;
    while (startIndex < bodyLines.length &&
        bodyLines[startIndex].trim().isEmpty) {
      startIndex++;
    }
    int endIndex = bodyLines.length;
    while (endIndex > startIndex && bodyLines[endIndex - 1].trim().isEmpty) {
      endIndex--;
    }
    final String rawBody = bodyLines.sublist(startIndex, endIndex).join('\n');

    return md.Element.empty('github-alert')
      ..attributes['type'] = alertType
      ..attributes['body'] = rawBody;
  }
}

class _GitHubAlertBuilder extends MarkdownElementBuilder {
  _GitHubAlertBuilder({
    required this.colorScheme,
    required this.textTheme,
    required this.styleSheet,
    required this.extensionSet,
    required this.builders,
    required this.onTapLink,
  });

  final ColorScheme colorScheme;
  final TextTheme textTheme;
  final MarkdownStyleSheet styleSheet;
  final md.ExtensionSet extensionSet;
  final Map<String, MarkdownElementBuilder> builders;
  final MarkdownTapLinkCallback onTapLink;

  @override
  bool isBlockElement() => true;

  ({String title, IconData icon, Color accentColor}) _resolveVisual(
    GitHubAlertType alertType,
  ) {
    final bool isDark = colorScheme.brightness == Brightness.dark;
    return switch (alertType) {
      GitHubAlertType.note => (
        title: tr('markdownAlertNote'),
        icon: Icons.info_outline_rounded,
        accentColor: isDark ? const Color(0xFF6CB6FF) : const Color(0xFF0969DA),
      ),
      GitHubAlertType.tip => (
        title: tr('markdownAlertTip'),
        icon: Icons.lightbulb_outline_rounded,
        accentColor: isDark ? const Color(0xFF56D364) : const Color(0xFF1A7F37),
      ),
      GitHubAlertType.important => (
        title: tr('markdownAlertImportant'),
        icon: Icons.feedback_outlined,
        accentColor: isDark ? const Color(0xFFB392F0) : const Color(0xFF8250DF),
      ),
      GitHubAlertType.warning => (
        title: tr('markdownAlertWarning'),
        icon: Icons.warning_amber_rounded,
        accentColor: isDark ? const Color(0xFFE3B341) : const Color(0xFF9A6700),
      ),
      GitHubAlertType.caution => (
        title: tr('markdownAlertCaution'),
        icon: Icons.report_outlined,
        accentColor: colorScheme.error,
      ),
    };
  }

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final GitHubAlertType alertType =
        GitHubAlertType.tryParse(element.attributes['type']) ??
        GitHubAlertType.note;
    final ({String title, IconData icon, Color accentColor}) visual =
        _resolveVisual(alertType);
    final bool isDark = colorScheme.brightness == Brightness.dark;
    final Color containerBackground = visual.accentColor.withValues(
      alpha: isDark ? 0.14 : 0.08,
    );
    final String rawBody = element.attributes['body'] ?? '';
    final String normalizedBody = normalizeChangeLogSubscriptBlocks(rawBody);

    return SizedBox(
      width: double.infinity,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: containerBackground,
            border: BorderDirectional(
              start: BorderSide(color: visual.accentColor, width: 4),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(visual.icon, size: 18, color: visual.accentColor),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        visual.title,
                        style: textTheme.titleSmall?.copyWith(
                          color: visual.accentColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                if (normalizedBody.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  MarkdownBody(
                    data: normalizedBody,
                    styleSheet: styleSheet,
                    softLineBreak: true,
                    fitContent: false,
                    onTapLink: onTapLink,
                    extensionSet: extensionSet,
                    builders: builders,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

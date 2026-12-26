import 'quote_selection.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

import 'transport.dart' show PrivateTransport;

final _webStart = RegExp(r'^(?:https?://|www\.)', caseSensitive: false);
final _untrusted = RegExp(
  r'[\s\\\x00-\x1f\x7f-\x9f\u200b-\u200f\u202a-\u202e\u2066-\u2069]'
  r'|%(?:0[0-9a-f]|1[0-9a-f]|7f|5c)|%(?![0-9a-f]{2})',
  caseSensitive: false,
);
final _domain = RegExp(
  r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$',
);

// Send only a canonical web URL to Android. Never dispatch an arbitrary
// scheme, inherit the gateway's credentials or interpret a path as a URL.
String? browserAddress(String raw) {
  if (raw.length > 8192 ||
      !_webStart.hasMatch(raw) ||
      _untrusted.hasMatch(raw)) {
    return null;
  }
  final bare = raw.toLowerCase().startsWith('www.');
  final value = bare ? 'https://$raw' : raw;
  final authority = value
      .substring(value.indexOf('//') + 2)
      .split(RegExp(r'[/#?]'))
      .first;
  if (authority.isEmpty ||
      authority.contains(RegExp(r'[@%]')) ||
      authority.endsWith(':')) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.host.length > 253 ||
      uri.userInfo.isNotEmpty ||
      uri.port < 1 ||
      uri.port > 65535 ||
      !uri.host.contains(':') && !_domain.hasMatch(uri.host) ||
      bare && uri.host.split('.').length < 3) {
    return null;
  }
  final result = uri.toString();
  return result.length <= 8192 ? result : null;
}

TextStyle chatLinkStyle(BuildContext context) => TextStyle(
  color: Theme.of(context).colorScheme.primary,
  decoration: TextDecoration.underline,
);

Future<void> openChatWebsite(BuildContext context, String href) async {
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
  final address = browserAddress(href);
  if (address != null) {
    try {
      final opened = await PrivateTransport.channel.invokeMethod<bool>(
        'openWebsite',
        {'url': address},
      );
      if (opened == true) return;
    } catch (_) {
      // No browser is installed, or this activity is no longer foreground.
    }
  }
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(
    SnackBar(
      content: Text(address == null ? '无法打开此网址' : '无法打开浏览器'),
      action: address == null
          ? null
          : SnackBarAction(
              label: '复制网址',
              onPressed: () async {
                try {
                  await Clipboard.setData(ClipboardData(text: address));
                } catch (_) {
                  if (context.mounted && messenger.mounted) {
                    messenger.showSnackBar(
                      const SnackBar(content: Text('无法访问剪贴板')),
                    );
                  }
                }
              },
            ),
    ),
  );
}

// The Markdown parser still owns explicit links, code, images and tables.
// Its default bare URL matcher consumes Chinese sentence endings and misses
// addresses immediately after Chinese text.
const _candidate =
    r'''(?<![a-z0-9+./:@_=%\\\[-])(?:https?://(?:\[[0-9a-f:.]+\])?|www\.)'''
    r'''[^\s<>"'`\[\]{}|，。、！？：；…（）【】《》“”‘’「」『』]+''';
String _trimLink(String text) {
  var depth = 0;
  for (var i = 0; i < text.length; i++) {
    if (text[i] == '(') depth++;
    if (text[i] == ')') {
      if (depth == 0) {
        text = text.substring(0, i);
        break;
      }
      depth--;
    }
  }
  var end = text.length;
  while (end > 0 && '?!.,:;*_~'.contains(text[end - 1])) {
    end--;
  }
  return text.substring(0, end);
}

final chatMarkdown =
    md.ExtensionSet(md.ExtensionSet.gitHubFlavored.blockSyntaxes, [
      for (final syntax in md.ExtensionSet.gitHubFlavored.inlineSyntaxes)
        if (syntax is! md.AutolinkExtensionSyntax) syntax,
      _WebSyntax(),
    ]);

class _WebSyntax extends md.InlineSyntax {
  _WebSyntax() : super(_candidate, caseSensitive: false);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final text = _trimLink(match[0]!);
    final url = browserAddress(text);
    if (url == null) {
      parser.addNode(md.Text(match[0]!));
      return true;
    }
    parser
      ..addNode(md.Element.text('a', text, {'href': url}))
      ..consume(text.length);
    return false;
  }
}

// User messages keep the exact source and offsets, including Markdown
// punctuation. A long press selects the original text instead of navigating.
class ChatSourceText extends StatefulWidget {
  const ChatSourceText(
    this.text, {
    super.key,
    required this.style,
    this.onSelectionChanged,
  });
  final String text;
  final TextStyle style;
  final SelectionChangedCallback? onSelectionChanged;

  @override
  State<ChatSourceText> createState() => _ChatSourceTextState();
}

class _ChatSourceTextState extends State<ChatSourceText> {
  static final _tokens = RegExp(
    r'(^ {0,3}(?:`{3,}|~{3,}))[^\n]*|(`+)|'
    r'(!?\[[^\[\]\n]*\]\()|(^ {4}[^\n]*)'
    '|$_candidate',
    multiLine: true,
    caseSensitive: false,
  );
  final _links = <(int, int, TapGestureRecognizer)>[];

  void _clear() {
    for (final entry in _links) {
      entry.$3.dispose();
    }
    _links.clear();
  }

  void _parse() {
    final text = widget.text;
    String? fence, code;
    Match? label;
    for (final token in _tokens.allMatches(text)) {
      if (fence != null) {
        if (token[1] != null &&
            token[1]!.trimLeft().startsWith(fence) &&
            token[0]!.trim() == token[1]!.trim()) {
          fence = null;
        }
        continue;
      }
      if (code != null) {
        if (token[2] == code) code = null;
        continue;
      }
      if (token[1] != null) {
        fence = token[1]!.trimLeft();
      } else if (token[2] != null) {
        code = token[2];
      } else if (token[3] != null) {
        label = token;
      } else if (token[4] != null) {
        continue;
      } else {
        final href = _trimLink(token[0]!);
        final address = browserAddress(href);
        if (address == null) continue;
        var start = token.start, end = start + href.length;
        if (label != null && label.end == start && text.startsWith(')', end)) {
          if (text[label.start] == '!') continue;
          start = label.start;
          end++;
        }
        _links.add((
          start,
          end,
          TapGestureRecognizer()
            ..onTap = () => openChatWebsite(context, address),
        ));
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _parse();
  }

  @override
  void didUpdateWidget(ChatSourceText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text == oldWidget.text) return;
    _clear();
    _parse();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    if (_links.isEmpty) {
      return SelectableText(
        text,
        style: widget.style,
        contextMenuBuilder: quoteToolbar,
        onSelectionChanged: widget.onSelectionChanged,
      );
    }
    final spans = <TextSpan>[];
    final style = chatLinkStyle(context);
    var cursor = 0;
    for (final (start, end, recognizer) in _links) {
      if (cursor < start) {
        spans.add(TextSpan(text: text.substring(cursor, start)));
      }
      spans.add(
        TextSpan(
          text: text.substring(start, end),
          style: style,
          recognizer: recognizer,
        ),
      );
      cursor = end;
    }
    if (cursor < text.length) spans.add(TextSpan(text: text.substring(cursor)));
    return SelectableText.rich(
      TextSpan(children: spans),
      style: widget.style,
      contextMenuBuilder: quoteToolbar,
      onSelectionChanged: widget.onSelectionChanged,
    );
  }
}

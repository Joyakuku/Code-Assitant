import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

String? previewKind(String language, String source) {
  if (source.trim().isEmpty) return null;
  final format = language.trim().toLowerCase();
  if (['math', 'latex', 'tex'].contains(format) && source.length <= 4096) {
    return 'math';
  }
  if (format == 'mermaid' &&
      source.length <= 16384 &&
      !RegExp(r'%%\s*\{|^\s*---\s*$', multiLine: true).hasMatch(source)) {
    return 'mermaid';
  }
  return null;
}

class ReadingPreview extends StatefulWidget {
  const ReadingPreview(
    this.kind,
    this.source,
    this.size, {
    this.current,
    super.key,
  });
  final String kind, source;
  final double size;
  final bool Function()? current;
  @override
  State<ReadingPreview> createState() => _ReadingPreviewState();
}

class _ReadingPreviewState extends State<ReadingPreview>
    with WidgetsBindingObserver {
  static int _serial = 0;
  int _attempt = 0;
  BasicMessageChannel<String>? _status;
  bool _source = false, _failed = false;
  bool? _dark;
  int _size = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _configure();
  }

  @override
  void didUpdateWidget(ReadingPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        oldWidget.source != widget.source || oldWidget.kind != widget.kind;
    if (changed) _source = false;
    _configure(force: changed);
  }

  void _configure({bool force = false}) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final size = MediaQuery.textScalerOf(
      context,
    ).scale(widget.size).round().clamp(10, 80);
    if (!force && dark == _dark && size == _size) return;
    _dark = dark;
    _size = size;
    _status?.setMessageHandler(null);
    _status = null;
    _failed =
        previewKind(widget.kind, widget.source) != widget.kind ||
        !(widget.current?.call() ?? true);
    if (_failed) return;
    final attempt = _attempt = ++_serial;
    // One native status-only channel per platform view. There is no script
    // interface, and late callbacks cannot affect a retried preview.
    _status =
        BasicMessageChannel<String>(
          'code_assistant/preview/$attempt',
          const StringCodec(),
        )..setMessageHandler((status) async {
          if (mounted &&
              attempt == _attempt &&
              !_failed &&
              _current() &&
              status == 'failed') {
            setState(() => _failed = true);
          }
          return '';
        });
  }

  bool _current() {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
    if (widget.current?.call() ?? true) return true;
    Navigator.pop(context);
    return false;
  }

  @override
  void dispose() {
    _status?.setMessageHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused &&
        mounted &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  Future<void> _copy() async {
    if (!_current()) return;
    var result = '已复制源码';
    try {
      await Clipboard.setData(ClipboardData(text: widget.source));
    } catch (_) {
      result = '无法访问剪贴板';
    }
    if (!mounted || !_current()) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(result), duration: const Duration(seconds: 1)),
      );
  }

  Widget _tab(bool source) {
    final selected = source == _source, colors = Theme.of(context).colorScheme;
    return Expanded(
      child: Semantics(
        selected: selected,
        child: TextButton(
          style: TextButton.styleFrom(
            foregroundColor: selected ? colors.primary : colors.onSurface,
            backgroundColor: selected ? colors.surface : Colors.transparent,
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: TextStyle(
              fontSize: 14,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
          onPressed: () {
            if (!selected && _current()) setState(() => _source = source);
          },
          child: Text(source ? '源码' : '渲染'),
        ),
      ),
    );
  }

  Widget _error() {
    final colors = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 200),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.error_outline, color: colors.onSurfaceVariant),
          const SizedBox(height: 6),
          Text(
            widget.kind == 'math' ? '无法显示公式' : '无法显示图表',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 16),
          const Text('可查看或复制源码。'),
          const SizedBox(height: 16),
          FilledButton.tonal(
            onPressed: () {
              if (_failed && _current()) {
                setState(() => _configure(force: true));
              }
            },
            child: const Text('重新读取'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final soft = _dark == true
        ? const Color(0xff24272d)
        : const Color(0xfff2f4f9);
    final math = widget.kind == 'math';
    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 4,
        title: Text(
          math ? '公式' : 'Mermaid 图表',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                decoration: ShapeDecoration(
                  color: soft,
                  shape: const StadiumBorder(),
                ),
                padding: const EdgeInsets.all(4),
                child: Row(children: [_tab(false), _tab(true)]),
              ),
              if (!_failed)
                Offstage(
                  offstage: _source,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: SizedBox(
                        height: math
                            ? (58 + _size * 2.4).clamp(98, 260).toDouble()
                            : 276,
                        child: AndroidView(
                          key: ValueKey(_attempt),
                          viewType: 'code_assistant/reading',
                          creationParamsCodec: const StandardMessageCodec(),
                          creationParams: {
                            'kind': widget.kind,
                            'source': widget.source,
                            'dark': _dark,
                            'size': _size,
                            'attempt': _attempt,
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              if (_source)
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    color: soft,
                    borderRadius: BorderRadius.circular(17),
                  ),
                  padding: const EdgeInsets.all(15),
                  child: SelectableText(
                    widget.source,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: widget.size - 1,
                      height: 1.72,
                      color: colors.onSurface,
                    ),
                  ),
                )
              else if (_failed)
                _error(),
              TextButton(
                style: TextButton.styleFrom(
                  alignment: Alignment.centerLeft,
                  foregroundColor: colors.onSurface,
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  minimumSize: const Size(0, 48),
                ),
                onPressed: _copy,
                child: const Text('复制源码'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

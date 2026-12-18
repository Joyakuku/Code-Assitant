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
  const ReadingPreview(this.kind, this.source, this.size, {super.key});
  final String kind, source;
  final double size;
  @override
  State<ReadingPreview> createState() => _ReadingPreviewState();
}

class _ReadingPreviewState extends State<ReadingPreview>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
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

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final size = MediaQuery.textScalerOf(
      context,
    ).scale(widget.size).round().clamp(10, 80);
    return Scaffold(
      appBar: AppBar(title: Text(widget.kind == 'math' ? '公式' : 'Mermaid 图表')),
      body: SafeArea(
        child: AndroidView(
          key: ValueKey((dark, size)),
          viewType: 'code_assistant/reading',
          creationParamsCodec: const StandardMessageCodec(),
          creationParams: {
            'kind': widget.kind,
            'source': widget.source,
            'dark': dark,
            'size': size,
          },
        ),
      ),
    );
  }
}

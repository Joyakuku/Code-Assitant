import 'package:flutter/material.dart';
import 'draft_cursor.dart';
import 'workbench.dart';

class OfflineSelection extends StatefulWidget {
  const OfflineSelection(
    this.text,
    this.size,
    this.w,
    this.ticket, {
    super.key,
  });
  final String text;
  final int size, ticket;
  final Workbench w;
  @override
  State<OfflineSelection> createState() => _OfflineSelectionState();
}

class _OfflineSelectionState extends State<OfflineSelection>
    with WidgetsBindingObserver {
  TextSelection? range;
  bool expired = false;
  bool get live =>
      !expired && !widget.w.connected && widget.w.connection == widget.ticket;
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
    if (state != AppLifecycleState.resumed && !expired) {
      setState(() => expired = true);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (context, _) {
      final selection = range;
      final body = widget.text;
      final selected =
          selection != null &&
          !selection.isCollapsed &&
          DraftCursor.valid(body, selection);
      final current = selected
          ? selection
          : TextSelection(baseOffset: 0, extentOffset: body.length);
      final length = current.end - current.start;
      final valid =
          (selection == null || selected) &&
          length <= 100000 &&
          current.textInside(body).trim().isNotEmpty;
      return Scaffold(
        appBar: AppBar(title: const Text('引用离线答复')),
        body: SafeArea(
          child: !live
              ? const Center(child: Text('已离开原页面，请返回重新选择。'))
              : Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(18),
                        child: SelectableText(
                          body,
                          style: TextStyle(
                            height: 1.55,
                            fontSize: widget.size.toDouble(),
                          ),
                          onSelectionChanged: (v, _) =>
                              setState(() => range = v),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          if (!valid)
                            const Text('请选择非空文字，每段最多 10 万个字符。')
                          else if (!selected)
                            const Text('长按正文可只引用选中的部分。'),
                          const SizedBox(height: 8),
                          FilledButton.tonalIcon(
                            icon: const Icon(Icons.format_quote_rounded),
                            label: Text(
                              selection != null ? '引用所选文字' : '引用完整答复',
                            ),
                            onPressed: !valid
                                ? null
                                : () {
                                    if (live) Navigator.pop(context, current);
                                  },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      );
    },
  );
}

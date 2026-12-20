import 'package:flutter/material.dart';

/// A gap belongs to pagination, never to the message or its actions. Lazy
/// lists only build this boundary as the viewport approaches the missing area.
class TimelineGap extends StatefulWidget {
  const TimelineGap({
    super.key,
    required this.load,
    required this.automatic,
    this.local = false,
  });
  final bool local;
  final VoidCallback? load;
  final bool Function() automatic;

  @override
  State<TimelineGap> createState() => _TimelineGapState();
}

class _TimelineGapState extends State<TimelineGap> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          widget.load != null &&
          ModalRoute.isCurrentOf(context) == true &&
          widget.automatic()) {
        widget.load?.call();
      }
    });
  }

  @override
  Widget build(BuildContext context) => Center(
    child: TextButton(
      onPressed: widget.load,
      child: Text(
        widget.local
            ? '联网后补齐中间的消息'
            : widget.load == null
            ? '读取中…'
            : '补齐中间的消息',
      ),
    ),
  );
}

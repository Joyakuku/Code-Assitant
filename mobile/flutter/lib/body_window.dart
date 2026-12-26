part of 'inline_body.dart';

// The outer chat owns scrolling. Keep the measured extent and verified
// Unicode offsets for evicted blocks, never a nested scroll view or a second
// in-memory copy of the entire answer.
class _BodyBlock {
  _BodyBlock(this.start, this.end);
  final int start, end;
  final key = GlobalKey();
  String? text;
  double height = 0;
  bool trusted = false;
  Map<ReplyFile, Json> files = const {};

  void release() {
    text = null;
    trusted = false;
    files = const {};
  }
}

class _BodyWindow {
  _BodyWindow(BodyRead job, List<Json> initial)
    : identity = displayBodyKey(job.source.snapshot, job.source.root),
      ticket = job.source.ticket,
      epoch = job.epoch,
      _id = job.id!,
      length = initial.first['bodyLength'] {
    for (final page in initial) {
      _append(job, page);
    }
  }

  final String? identity;
  final int ticket, epoch, length;
  String _id;
  final _blocks = <_BodyBlock>[];
  bool released = false, _plainPrefix = true;
  int _fileCount = 0;
  bool get complete => _blocks.last.end == length;
  void rebind(BodyRead job) {
    if (job.id == _id) return;
    _id = job.id!;
    for (final b in _blocks) {
      b.trusted = false;
      b.files = const {};
    }
  }

  // A terminal paragraph can be checked independently only if every earlier
  // block was plain text, without links, lists, code, HTML or reference
  // definitions, and a blank line closes the preceding paragraph. Otherwise
  // keep the exact source visible and make no file grant.
  bool _closed = false;
  static final _syntax = RegExp(
    r'[^\p{L}\p{N}\p{M}\p{So} ，。！？、：；\r\n]',
    unicode: true,
  );
  bool _standalone(String text) {
    if (_closed) return true;
    final end = text.indexOf('\n\n');
    return end >= 0 && !_syntax.hasMatch(text.substring(0, end));
  }

  void _accept(BodyRead job, _BodyBlock block, Json page) {
    final text = str(page['text']);
    if (block.end != block.start + text.runes.length ||
        page['offset'] != block.start ||
        page['bodyLength'] != length) {
      throw StateError('正文位置已变化');
    }
    if (block.end == length &&
        _plainPrefix &&
        _standalone(text) &&
        length <= 2000000 &&
        !job.source.snapshot.deep &&
        job.source.snapshot.wire['sourceVersion'] != null) {
      final files = FileIndex(
        page,
        str(job.source.snapshot.meta['cwd']),
      ).bind({...job.source.root, 'text': text});
      block.files = {
        for (final file in files.values)
          if (job.source.mainChat || !file.localProject) file: page,
      };
    }
    block.text = text;
    block.trusted = true;
  }

  void _append(BodyRead job, Json page) {
    final start = _blocks.isEmpty ? 0 : _blocks.last.end;
    final end = page['next'] ?? length;
    final count = _fileCount + rows(page['files']).length;
    if (count > 512 || end <= start || end > length) {
      throw BodyLimit();
    }
    final b = _BodyBlock(start, end);
    _accept(job, b, page);
    _blocks.add(b);
    _fileCount = count;
    if (end < length) {
      _plainPrefix &= _fileCount == 0 && !_syntax.hasMatch(b.text!);
      _closed = b.text!.endsWith('\n\n');
    } else {
      job.source.bodies.finishWindow(_id);
    }
  }

  // A single request can refill a measured hole or extend the tail.
  // The nearest viewport gets priority over speculative appends.
  int? prepare() {
    released = false;
    int? next;
    var atEnd = false;
    for (final (i, block) in _blocks.indexed) {
      final box = block.key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final view = RenderAbstractViewport.maybeOf(box);
      if (view == null) continue;
      final rect = MatrixUtils.transformRect(
        box.getTransformTo(view),
        box.paintBounds,
      );
      final area = view.paintBounds;
      if (area.isEmpty) continue;
      if (block.text != null) block.height = box.size.height;
      if (rect.overlaps(area.inflate(area.height))) {
        if (!block.trusted) next ??= i;
        if (i == _blocks.length - 1 &&
            rect.bottom < area.bottom + area.height) {
          atEnd = true;
        }
      } else if (block.text != null &&
          block.height > 0 &&
          !rect.overlaps(area.inflate(area.height * 2))) {
        block.release();
        released = true;
      }
    }
    return next ?? (atEnd && !complete ? _blocks.length : null);
  }

  Future<void> fetch(BodyRead job, int i, bool Function() active) async {
    final append = i == _blocks.length;
    if (append && i >= 4096) throw BodyLimit();
    final start = append ? _blocks.last.end : _blocks[i].start;
    final page = await job.readWindowPage(start, length, active);
    if (!active() || _id != job.id) throw BodyCancelled();
    if (append) {
      _append(job, page);
    } else {
      _accept(job, _blocks[i], page);
    }
  }

  Widget _pageText(InlineBody widget, _BodyBlock block, String text) {
    final body = block.files.isNotEmpty
        ? MessagePaths.online(
            widget.source,
            text,
            widget.render(text),
            pages: block.files,
          )
        : SelectableText(
            text,
            contextMenuBuilder: quoteToolbar,
            style: TextStyle(
              fontSize: widget.source.w.preferences.fontSize.toDouble(),
              height: 1.6,
            ),
            onSelectionChanged: (selection, _) {
              final context = block.key.currentContext;
              if (context != null) ReadingSelection.changed(context, selection);
            },
          );
    final quote = widget.quote;
    if (quote == null || !block.trusted) return body;
    final root = widget.source.root;
    return ReadingQuote(
      widget.source,
      page: {
        'key': root['key'],
        'version': root['version'],
        'offset': block.start,
        'bodyLength': length,
        'next': block.end < length ? block.end : null,
        'text': text,
      },
      active: () =>
          block.trusted &&
          block.text == text &&
          block.key.currentContext != null &&
          quote.active?.call() != false,
    ).wrap(body, text);
  }

  Iterable<Widget> render(InlineBody widget) sync* {
    for (final block in _blocks) {
      final text = block.text;
      yield SizedBox(
        key: block.key,
        height: text == null ? block.height : null,
        child: text == null ? null : _pageText(widget, block, text),
      );
    }
  }
}

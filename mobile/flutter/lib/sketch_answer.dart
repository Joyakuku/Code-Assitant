import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'dialogs.dart' show confirm;
import 'gateway.dart';
import 'input_choices.dart';
import 'question_forms.dart';
import 'sketch_board.dart';
import 'sketch_protocol.dart';
import 'transport.dart';
import 'workbench.dart';

Future<Json?> sketchAnswer(
  BuildContext context,
  Workbench w,
  Snapshot snapshot,
  Json card,
  ResponseDraft draft,
  bool Function() current,
) => showModalBottomSheet<Json>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (ctx) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
    child: _SketchAnswer(w, snapshot, card, draft, current),
  ),
);

class _SketchAnswer extends StatefulWidget {
  const _SketchAnswer(
    this.w,
    this.snapshot,
    this.card,
    this.draft,
    this.current,
  );
  final Workbench w;
  final Snapshot snapshot;
  final Json card;
  final ResponseDraft draft;
  final bool Function() current;
  @override
  State<_SketchAnswer> createState() => _SketchAnswerState();
}

class _SketchAnswerState extends State<_SketchAnswer> {
  late final question = rows(widget.card['questions']).single;
  late final proof = obj(widget.card['sketchProof']);
  late final String id = question['id'];
  late final field = TextEditingController(text: widget.draft.custom[id]);
  Timer? deadline;
  bool busy = false;
  String note = '';
  SketchSubmission? get drawing => widget.draft.drawing;

  @override
  void initState() {
    super.initState();
    watchExpiry();
  }

  void watchExpiry() {
    if (!mounted) return;
    if (!sketchAvailable(proof)) {
      widget.draft.drawing = null;
      return;
    }
    final remaining =
        (proof['expires'] as int) * 1000 -
        DateTime.now().millisecondsSinceEpoch;
    deadline = Timer(Duration(milliseconds: remaining.clamp(1, 30000)), () {
      if (mounted) setState(watchExpiry);
    });
  }

  @override
  void dispose() {
    deadline?.cancel();
    field.dispose();
    super.dispose();
  }

  Future<void> edit() async {
    if (busy ||
        !widget.current() ||
        !sketchAvailable(proof) ||
        drawing?.pending == true) {
      return;
    }
    FocusScope.of(context).unfocus();
    final image = await drawSketch(
      context,
      widget.w,
      widget.snapshot,
      answer: true,
      initial: drawing?.png,
      annotateLast: proof['annotate'] == true,
      active: () =>
          widget.w.questionForms.owns(widget.card, widget.draft) &&
          sketchAvailable(proof),
    );
    if (!mounted ||
        image == null ||
        !widget.current() ||
        !sketchAvailable(proof)) {
      return;
    }
    setState(() {
      widget.draft.drawing = SketchSubmission(proof, image);
      note = '';
    });
  }

  Future<void> stage(SketchSubmission image, {required bool checkOnly}) async {
    if (busy || !widget.current() || !image.matches(proof)) return;
    final w = widget.w,
        s = widget.snapshot,
        ticket = w.generation,
        permit = w.writePermit;
    bool current() =>
        mounted &&
        ModalRoute.of(context)?.isCurrent == true &&
        image == drawing &&
        permit != null &&
        permit == w.writePermit &&
        ticket == w.generation &&
        w.view?.proof == s.proof &&
        w.recovery.compose &&
        w.pending.isEmpty &&
        w.questionForms.owns(widget.card, widget.draft) &&
        w.questionForms.available(widget.card) &&
        image.matches(proof);
    if (!current()) return;
    setState(() {
      busy = true;
      note = '';
    });
    try {
      await w.projectMutation(() async {
        final fresh = await w.verifyTarget(s, ticket, active: current);
        if (!current() ||
            fresh.proof != s.proof ||
            !fresh.cards.any((c) => jsonEncode(c) == jsonEncode(widget.card))) {
          throw StateError('原问题或授权已变化');
        }
        await image.stage(
          w.io,
          session: fresh.chat.id,
          account: fresh.account,
          client: fresh.chat.entry.family,
          host: fresh.chat.entry.host,
          current: current,
          checkOnly: checkOnly,
        );
      });
      if (!current() || !widget.current()) return;
      if (checkOnly) {
        note = '已核对原图，确认后再发送回答';
      } else {
        finish(image);
      }
    } catch (_) {
      note = image.pending ? '附件尚未确认，画布已保留。请核对上传。' : '无法核对原问题，回答尚未发出';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void finish(SketchSubmission? image, {bool decline = false}) {
    if (!widget.current() ||
        widget.w.writePermit == null ||
        image != null &&
            (!image.verified || image != drawing || !image.matches(proof))) {
      return;
    }
    final value = decline ? '暂不提供' : (image?.prefix ?? '') + field.text.trim();
    if (value.isEmpty) return;
    final response = <String, dynamic>{
      'answers': {
        id: widget.snapshot.deep
            ? {
                'answers': [value],
              }
            : [value],
      },
      if (image != null) ...{
        'sketch': image.grant,
        'submission': image.submission,
      },
    };
    if (widget.w.questionForms.validAnswer(
      widget.card,
      response,
      widget.snapshot.deep,
    )) {
      Navigator.pop(context, response);
    }
  }

  Future<void> skip() async {
    if (busy || !widget.current()) return;
    final permit = widget.w.writePermit;
    if (await confirm(context, '跳过此题？', '此题将从待回答列表移除，其他回答不会一起提交。', '确认跳过') &&
        mounted &&
        widget.current() &&
        permit != null &&
        permit == widget.w.writePermit) {
      Navigator.pop(context, {'action': 'skip', 'questionId': id});
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.w,
    builder: (ctx, _) {
      final available = sketchAvailable(proof);
      final image = available ? drawing : null;
      final pending = image?.pending == true;
      final enabled = !busy && widget.current() && widget.w.writePermit != null;
      final canSend =
          enabled && (image != null || field.text.trim().isNotEmpty);
      if (!busy && !widget.current()) {
        return const ActionSheet('请求已变化', [], note: '请关闭并重新查看待处理事项。');
      }
      return PopScope<Json>(
        canPop: !busy,
        child: ActionSheet(
          available ? '绘制回答' : '回答问题',
          note: str(question['question']),
          [
            if (image != null)
              Image.memory(
                image.png,
                height: 160,
                fit: BoxFit.contain,
                semanticLabel: '草图回答预览',
              ),
            if (available)
              ListTile(
                enabled: enabled && !pending,
                minTileHeight: 48,
                title: Text(
                  image != null
                      ? '继续标注'
                      : proof['annotate'] == true
                      ? '标注本会话上张图片'
                      : '绘制回答',
                ),
                onTap: enabled && !pending ? edit : null,
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  sketchExpired(proof) ? '草图请求已过期，可用文字回答' : '当前无法使用草图，可用文字回答',
                ),
              ),
            if (image != null)
              TextButton(
                onPressed: enabled
                    ? () => setState(() {
                        widget.draft.drawing = null;
                        note = '';
                      })
                    : null,
                child: const Text('移除草图，改用文字'),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: field,
                    enabled: !busy,
                    minLines: 3,
                    maxLines: 5,
                    maxLength: 16000,
                    decoration: const InputDecoration(
                      hintText: '文字说明',
                      counterText: '',
                      filled: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.all(Radius.circular(16)),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: (text) =>
                        setState(() => widget.draft.custom[id] = text),
                  ),
                  if (busy) const LinearProgressIndicator(),
                  if (note.isNotEmpty || pending)
                    Text(note.isNotEmpty ? note : '回答尚未发出。请先核对原图。'),
                  FilledButton(
                    onPressed: !canSend
                        ? null
                        : () {
                            if (image != null && !image.verified) {
                              stage(image, checkOnly: pending);
                            } else {
                              finish(image);
                            }
                          },
                    child: Text(pending ? '核对上传' : '发送回答'),
                  ),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: enabled
                            ? () => finish(null, decline: true)
                            : null,
                        child: const Text('暂不提供'),
                      ),
                      if (widget.card['method'] == asyncQuestionMethod)
                        TextButton(
                          onPressed: enabled ? skip : null,
                          child: const Text('跳过此题'),
                        ),
                      TextButton(
                        onPressed: !busy ? () => Navigator.pop(ctx) : null,
                        child: const Text('稍后回答'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

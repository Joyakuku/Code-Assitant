import 'package:code_assistant/conversation.dart';
import 'package:code_assistant/quote_selection.dart';
import 'package:code_assistant/reference_inline.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only a real target line replaces a stale hint', () {
    expect(documentLabel('说明 (line 17)', 'docs/file.md#L419'), '说明 (line 419)');
    expect(documentLabel('文件:72', 'docs/file.md:419'), '文件 (line 419)');
    expect(documentLabel('7', 'docs/file.md:419-468'), 'file.md (line 419)');
    expect(documentLabel('旧文档 第 78 行', 'docs/file.md'), '旧文档 第 78 行');
    expect(documentLabel('说明 #L2', 'docs/file.md#L7'), '说明 (line 7)');
  });

  testWidgets(
    'selected inline labels keep literal U+FFFC, emoji and reversed offsets',
    (t) async {
      const source = '原文\uFFFC🌙 [**核对**](docs/verify.md#L7) 结束';
      final saved = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: QuoteRegion(
              source: source,
              owner: () => 1,
              save: (value) async {
                saved.add(value.resolve(source));
              },
              child: Builder(
                builder: (context) =>
                    Column(children: markdown(context, source).toList()),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final editor = find.byType(EditableText);
      expect(editor, findsOneWidget);
      final field = t.state<EditableTextState>(editor);
      final text = field.textEditingValue.text;
      expect(text, '原文\uFFFC🌙 \uFFFC核对 (line 7) 结束');
      await t.longPress(editor);
      await t.pumpAndSettle();
      field.hideToolbar();
      field.userUpdateTextEditingValue(
        field.textEditingValue.copyWith(
          selection: TextSelection(
            baseOffset: text.length - 2,
            extentOffset: 1,
          ),
        ),
        SelectionChangedCause.longPress,
      );
      await t.pumpAndSettle();
      field.showToolbar();
      await t.pumpAndSettle();
      await t.tap(find.text('引用所选文字'));
      await t.pumpAndSettle();
      expect(saved, ['文\uFFFC🌙 核对 (line 7) ']);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'document icon and friendly name share one line and the exact original target',
    (t) async {
      final taps = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: markdown(
                  context,
                  '参考 [检查记录](tests/upgrade.md#L419)，见 :codex-file-citation{path="docs/file.md:8"}。',
                  openFile: taps.add,
                ).toList(),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final icons = find.byType(InlineDocumentIcon);
      expect(icons, findsNWidgets(2));
      final line = find.textContaining('检查记录 (line 419)', findRichText: true);
      expect(line, findsOneWidget);
      expect(
        find.textContaining('file.md (line 8)', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('查看引用路径'), findsNothing);
      await t.tap(icons.first);
      await t.pumpAndSettle();
      expect(taps, ['tests/upgrade.md#L419']);
    },
  );
}

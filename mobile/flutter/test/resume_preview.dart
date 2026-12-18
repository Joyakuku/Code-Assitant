import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:code_assistant/offline.dart';
import 'package:code_assistant/documents.dart';
import 'package:code_assistant/offline_capture.dart';
import 'package:code_assistant/project.dart';
import 'package:code_assistant/project_transfer.dart';
import 'package:code_assistant/workbench.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'fixture.dart';
import 'device_startup_fixture.dart';
import 'fixture.dart' as ids show second;
import 'usage_fixture.dart';
import 'preview_fixture.dart';
import 'package:code_assistant/history_image.dart';
import 'package:code_assistant/reading.dart';
import 'transfer_fixture.dart';

// Two launches with the same installation. Only the encrypted Android file
// store and one phase marker persist. The transport is synthetic on both.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final io = TransferFixture()..device = true;
  const phase = 'synthetic-resume-phase';
  final w = Workbench(io);
  void require(bool value) {
    if (!value) throw StateError('unexpected transfer state');
  }

  try {
    final second = await io.native.read(phase) == 'staged';
    final startup = DeviceStartupFixture(id: 'synthetic-auto-restore');
    if (!second) {
      await startup.seed();
      require(await startup.read(DeviceStartupFixture.startupKey) == 'on');
    } else {
      final restored = Workbench(startup);
      await restored.startSavedComputer(() => true);
      require(
        restored.connected &&
            restored.host == Uri.parse(startup.address).host &&
            startup.attempts.single == restored.host &&
            restored.view?.chat.id == ids.second &&
            restored.draft == '核对列表后再提交' &&
            restored.computers.length == 2,
      );
      await restored.edit('');
      await startup.save('last:${restored.scope}', null);
      await restored.disconnect();
      for (final host in restored.computers) {
        await restored.library.forget(host);
      }
      await startup.save('computers', null);
      await startup.save(DeviceStartupFixture.startupKey, null);
      restored.dispose();
    }
    require(startup.writes.isEmpty);
    await startup.events.close();
    debugPrint('STARTUP_VERIFIED $second pid=$pid');
    final local = DeviceUsageFixture(id: 'synthetic-directory-resume');
    final editor = Workbench(local);
    final computer = Uri.parse(local.address).host;
    if (!second) {
      await editor.connect(local.address);
      await editor.savePreferences(
        editor.connection,
        editor.preferences,
        editor.preferences.change(
          theme: 'dark',
          fontSize: 20,
          wrapCode: true,
          expandInput: false,
          expandOutput: false,
        ),
      );
      await editor.edit('留给下次启动');
      await editor.storeMessage(editor.generation, editor.outbox);
      await editor.edit('还没保存过历史');
      await editor.disconnect();
    }
    final directory = (await editor.library.shelf(computer))!;
    final note = (await directory.directory()).entries.single;
    final style = await directory.readingPreferences([note]);
    require(
      style.theme == 'dark' &&
          style.fontSize == 20 &&
          style.wrapCode &&
          !style.expandInput &&
          !style.expandOutput &&
          !editor.connected,
    );
    debugPrint('STYLE_VERIFIED $second pid=$pid');
    final value = await directory.draft(note);
    require(
      note.draftOnly &&
          note.hasMail &&
          value.text == '还没保存过历史' &&
          value.box.items.single.text == '留给下次启动' &&
          local.writes.isEmpty,
    );
    if (second) {
      require(local.calls.isEmpty);
      final next = await directory.changeMail(
        value,
        null,
        item: value.box.items.single,
        disconnected: () => !editor.connected,
      );
      await directory.saveDraft(
        next,
        '',
        disconnected: () => !editor.connected,
      );
      require((await directory.directory()).entries.isEmpty);
      await local.native.save(
        'preferences:${jsonDecode(note.header)['scope']}',
        null,
      );
      await editor.library.forget(computer);
    }
    editor.dispose();
    await local.events.close();
    debugPrint('DIRECTORY_VERIFIED $second pid=$pid');
    final locked = DeviceUsageFixture(id: 'synthetic-locked-reader');
    final lockedHost = Uri.parse(locked.address).host;
    final owner = Workbench(locked);
    if (!second) {
      await owner.connect(locked.address);
      await owner.edit('身份恢复前不可见');
      await OfflineCapture(owner).capture(history: false, progress: (_) {});
      locked.denyHistory = true;
      await owner.refresh();
      require(!owner.connected);
    }
    try {
      await owner.library.shelf(lockedHost);
      throw StateError('unexpected access');
    } on OfflineAccessDenied {
      require(locked.writes.isEmpty);
    }
    locked.verified = true;
    final restricted = (await owner.library.unlockRetained(() => true))!;
    require(
      restricted.accounts.isEmpty &&
          restricted.locked.single.host == lockedHost,
    );
    await restricted.locked.single.prepare();
    restricted.locked.single.cancel();
    restricted.close();
    debugPrint('LOCKED_VERIFIED $second pid=$pid');
    if (second) {
      require(locked.calls.isEmpty);
      await owner.connect(locked.address);
      final restored = (await owner.library.shelf(lockedHost))!;
      require((await restored.list()).length == 1 && owner.draft == '身份恢复前不可见');
      await owner.edit('');
      await owner.library.forget(lockedHost);
    }
    owner.dispose();
    await locked.events.close();
    debugPrint('ACCESS_VERIFIED $second pid=$pid');
    final kept = DeviceUsageFixture(id: 'synthetic-retained-reader');
    final archive = Workbench(kept);
    final keptHost = Uri.parse(kept.address).host;
    if (!second) {
      await archive.connect(kept.address);
      await archive.edit('保留的草稿');
      await OfflineCapture(archive).capture(history: false, progress: (_) {});
      await archive.disconnect();
      await archive.remove(keptHost, retain: true);
    }
    require(await archive.library.shelf(keptHost) == null);
    require(await archive.library.unlockRetained(() => true) == null);
    kept.verified = true;
    final grant = (await archive.library.unlockRetained(() => true))!;
    final saved = await grant.open(keptHost);
    final row = (await saved.directory()).entries.single;
    final noteBody = await saved.draft(row);
    require(
      noteBody.text == '保留的草稿' && (await saved.read(row)).messages.isNotEmpty,
    );
    final editing = await saved.beginEdit(
      row,
      disconnected: () => !archive.connected,
    );
    if (!second) {
      require(
        await editing.stage(
          const TextEditingValue(
            text: '跨进程暂存 🌙',
            selection: TextSelection(baseOffset: 4, extentOffset: 1),
          ),
          disconnected: () => !archive.connected,
        ),
      );
      require((await saved.draft(row)).text == '保留的草稿');
    } else {
      require(
        editing.restored?.text == '跨进程暂存 🌙' &&
            editing.restored?.selection.baseOffset == 4 &&
            editing.restored?.selection.extentOffset == 1,
      );
      require(kept.calls.isEmpty && kept.writes.isEmpty);
      await saved.saveDraft(
        editing.original,
        '',
        edit: editing,
        disconnected: () => !archive.connected,
      );
      await archive.library.forget(keptHost);
      require(await kept.read('retained-records-v1') == null);
    }
    grant.close();
    archive.dispose();
    await kept.events.close();
    debugPrint('EDIT_VERIFIED $second pid=$pid');
    debugPrint('RETAINED_VERIFIED $second pid=$pid');
    final multi = DeviceUsageFixture(id: 'multiple-synthetic');
    final multiHost = Uri.parse(multi.address).host;
    final login = Workbench(multi);
    if (!second) {
      await login.connect(multi.address);
      await login.edit('旧账号内容');
      await login.disconnect();
      multi.gatewayIdentity = 'current-synthetic';
      await login.connect(multi.address);
      await login.edit('当前账号内容');
      await login.disconnect();
    }
    require(await login.library.unlockRetained(() => true) == null);
    multi.verified = true;
    final earlier = (await login.library.unlockRetained(() => true))!;
    final previous = await earlier.open(multiHost);
    final active = (await login.library.shelf(multiHost))!;
    for (final item in [previous, active]) {
      final draft = await item.draft((await item.directory()).entries.single);
      require(draft.text == (item.retained ? '旧账号内容' : '当前账号内容'));
      if (second) await item.saveDraft(draft, '', disconnected: () => true);
    }
    if (second) {
      require(multi.calls.isEmpty && multi.writes.isEmpty);
      await login.library.forget(multiHost);
      require(
        (await login.library.unlockRetained(() => true))!.accounts.isEmpty,
      );
    }
    login.dispose();
    await multi.events.close();
    debugPrint('ACCOUNTS_VERIFIED $second pid=$pid');
    const scope = 'usage-restart-synthetic';
    final key = 'draft:${jsonEncode([scope, 'restart-editor'])}';
    if (!second) {
      await io.native.save(key, '仅用于跨进程核对');
    } else {
      final old = await io.native.draftUsage(scope);
      require(old.active == 1 && old.pending == 0);
      await io.native.save(key, null);
    }
    final count = await io.native.draftUsage(scope);
    require(count.pending == 0 && count.active == (second ? 0 : 1));
    debugPrint('USAGE_VERIFIED ${count.active} pid=$pid');
    if (!second) await w.library.forget(Uri.parse(machine).host);
    await w.connect(machine);
    io.content = Uint8List(524291)..[0] = 53;
    if (!second) io.fault = 'interrupt';
    try {
      await OfflineCapture(
        w,
      ).capture(history: false, progress: (_) {}, attachments: true);
      require(second && io.offsets.single == 524288 && io.writes.isEmpty);
      final shelf = (await w.library.shelf(w.host))!;
      final e = (await shelf.list()).single;
      final f = (await shelf.read(e)).messages.first['attachments'][0];
      require(listEquals(await shelf.attachment(e, f), io.content));
      await shelf.remove([e]);
    } on StateError catch (error) {
      require(error.message.contains("附件读取中断"));
      require(!second && listEquals(io.offsets, [0, 524288]));
    }
    io.content = Uint8List(4 * mib + 53)..[16] = 66;
    io.fault = second ? '' : 'disconnect';
    final transfer = ProjectTransfer(ProjectReader(w));
    final info = await transfer.info('part.bin', false);
    try {
      require(
        await transfer.download(
          info,
          (file, name) async =>
              listEquals(await file.readAsBytes(), io.content),
        ),
      );
      require(
        second &&
            io.ranges.single == 'bytes=4194304-8388607' &&
            io.validators.single != null,
      );
    } on TimeoutException {
      require(!second && io.ranges.single == 'bytes=0-4194303');
    }
    final pictures = DevicePreviewFixture()..sampleImage();
    // A payload crossing two chunk boundaries exercises exact tail lengths.
    pictures.content = Uint8List(524301)..[524300] = 101;
    final reader = Workbench(pictures);
    await reader.connect(machine);
    final image = HistoryImage(Reading(reader, reader.messages.first), 0);
    require(listEquals(await image.load(), pictures.content));
    final cache = (await reader.library.shelf(reader.host))!;
    final usage = await cache.previewUsage();
    require(usage.count == 1 && usage.bytes == pictures.content.length);
    require(pictures.statuses.single == (second ? 304 : 200));
    if (second) {
      reader.previews.clear();
      await cache.discardPreviews(usage);
      require((await cache.previewUsage()).count == 0);
      require(listEquals(await image.load(), pictures.content));
      require(pictures.reads.last.$2 == null);
      await reader.disconnect();
      await reader.resetAuthorization(reader.host, reader.connection);
      require((await cache.previewUsage()).count == 0);
    }
    debugPrint('PREVIEW_VERIFIED ${pictures.statuses.first} pid=$pid');
    reader.dispose();
    await io.native.save(phase, second ? null : 'staged');
    final message = second ? 'RESUME_OK' : 'STAGED_OK';
    debugPrint('$message pid=$pid');
    runApp(
      MaterialApp(
        home: Scaffold(body: Center(child: Text('$message · $pid'))),
      ),
    );
  } catch (e, stack) {
    debugPrint('RESUME_FAILED $e $stack');
    rethrow;
  }
}

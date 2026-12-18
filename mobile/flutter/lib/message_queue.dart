import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'composer.dart';
import 'deepseek.dart';
import 'gateway.dart';
import 'transport.dart';

final _uuid = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
final _version = RegExp(r'^[0-9a-f]{64}$');
const acceptedMessage = {'accepted', 'queued', 'sent', 'delivered', 'ready'};
const rejectedMessage = {'cancelled', 'withdrawn', 'rejected', 'failed'};
void _require(bool ok) {
  if (!ok) throw StateError('队列或会话已变化，请刷新后重新核对');
}

extension RunningSession on Snapshot {
  String get activity {
    if (!(deep ? deepControl : rootWriter) ||
        !active ||
        turn.isEmpty ||
        turn == 'history' ||
        meta['requests'] is! List ||
        (meta['requests'] as List).isNotEmpty ||
        ![null, 'inProgress'].contains(meta['turnStatus'])) {
      return '';
    }
    final items = rows(wire['rows']);
    if (items.isEmpty ||
        items.last['turnId'] != turn ||
        items.any(
          (e) =>
              e['turnId'] == turn &&
              (e['turnError'] != null &&
                      e['turnError'] != false &&
                      e['turnError'] != '' ||
                  ![null, 'inProgress', 'active'].contains(e['turnStatus'])),
        )) {
      return '';
    }
    if (deep) return '执行中';
    return const {
          'thinking': '思考中',
          'tool': '正在执行工具',
          'output': '正在输出',
          'running': '执行中',
        }[obj(meta['liveActivity'])['phase']] ??
        '';
  }

  List<String> liveModes(Composition options) => [
    if (activity.isNotEmpty && options.available(this))
      for (final mode in ['queue', 'steer'])
        if ((!deep ||
                caps[mode] == true &&
                    (options.mode == null ||
                        options.mode == meta['collaborationMode'])) &&
            caps[mode] != false &&
            obj(caps['sendModes'])[mode] != false &&
            (mode != 'steer' || !options.plan(this)))
          mode,
  ];
}

/// Failure to re-establish the original session, before reading its queue.
class QueueTargetChanged extends StateError {
  QueueTargetChanged() : super('原会话或队列权限已变化');
}

class QueueItem {
  QueueItem(Json row, this.kind)
    : id = str(row['id']),
      text = str(row['text']),
      editId = str(row['editId']) {
    final files = row['attachments'];
    _require(
      id.isNotEmpty &&
          id.length <= 512 &&
          row['text'] is String &&
          files is List &&
          files.every((e) => e is String) &&
          (kind == 'desktop' || _uuid.hasMatch(id) && row['status'] == kind),
    );
    attachments = List<String>.unmodifiable(files);
  }
  final String id, text, kind, editId;
  late final List<String> attachments;
  String get summary =>
      text.trim().isEmpty ? '附件消息' : String.fromCharCodes(text.runes.take(600));
}

class MessageQueue {
  MessageQueue(Snapshot s, Json data) : this._(s, data, s.rootWriter);
  MessageQueue.side(Snapshot s, Json data)
    : this._(
        s,
        data,
        obj(s.meta['attachedParent'])['available'] == true &&
            obj(s.meta['attachedParent'])['id'] ==
                obj(s.meta['sideControl'])['parentId'] &&
            obj(s.meta['sideControl'])['queueVersion'] != null &&
            s.access['canSend'] == true,
      );
  MessageQueue._(Snapshot s, Json data, bool allowed)
    : version = str(data['version']),
      account = s.account,
      capabilities = obj(data['capabilities']),
      tracksDesktop = data.containsKey('nativeQueue'),
      desktopUnavailable =
          data.containsKey('nativeQueue') && data['nativeQueue'] == null {
    _require(
      allowed &&
          data['draftAccountIdentity'] == account &&
          data['identityPending'] != true &&
          _version.hasMatch(version) &&
          data['capabilities'] is Json,
    );
    List<QueueItem> parse(String name, String kind) {
      final raw = data[name];
      _require(raw is List && rows(raw).length == raw.length);
      return rows(raw).map((r) => QueueItem(r, kind)).toList();
    }

    receipts = rows(data['receipts']);
    if (data['receipts'] is! List ||
        receipts.length != (data['receipts'] as List).length) {
      receipts = [];
    }
    queued = parse('queue', 'queued');
    unknown = parse('unknown', 'unknown');
    desktop = data['nativeQueue'] == null
        ? []
        : parse('nativeQueue', 'desktop');
    _require(
      {...ids, ...unknown.map((e) => e.id)}.length ==
          queued.length + unknown.length,
    );
    fingerprint = jsonEncode([
      version,
      account,
      capabilities,
      data['queue'],
      data['unknown'],
      data.containsKey('nativeQueue'),
      data['nativeQueue'],
    ]);
  }
  final String version, account;
  final Json capabilities;
  final bool desktopUnavailable, tracksDesktop;
  late List<Json> receipts;
  late final List<QueueItem> queued, unknown, desktop;
  late final String fingerprint;
  List<String> get ids => queued.map((e) => e.id).toList();
  String receiptStatus(String id) {
    _require(
      _uuid.hasMatch(id) && receipts.length == 1 && receipts.single['id'] == id,
    );
    final status = str(receipts.single['status']);
    _require(queueReceiptLabels.containsKey(status));
    return status;
  }

  Json change(String op, QueueItem item, {String? text, String? editId}) {
    final i = queued.indexOf(item);
    final out = <String, dynamic>{
      'version': version,
      'expectedAccount': account,
      'action': op,
      'id': item.id,
    };
    if (op == 'ignore') {
      _require(unknown.contains(item));
    } else {
      _require(i >= 0);
      if (op == 'up' || op == 'down') {
        final other = op == 'up' ? i - 1 : i + 1;
        _require(
          capabilities['reorder'] == true &&
              other >= 0 &&
              other < queued.length,
        );
        final order = ids;
        order[i] = order[other];
        order[other] = item.id;
        out.remove('id');
        out['action'] = 'reorder';
        out['ids'] = order;
      } else if (op == 'edit') {
        _require(
          capabilities['edit'] == true &&
              text != null &&
              text != item.text &&
              text.runes.length <= 100000 &&
              (text.trim().isNotEmpty || item.attachments.isNotEmpty),
        );
        _require(
          editId == null || _uuid.hasMatch(editId) && editId != item.editId,
        );
        out['editId'] = editId ?? uuid.v4();
        out['text'] = text;
      } else {
        _require(op == 'withdraw' && capabilities[op] == true);
      }
    }
    return out;
  }

  bool confirms(MessageQueue next, Json body) {
    if (next.version == version || next.account != account) return false;
    final op = body['action'], id = body['id'];
    if (op == 'reorder') {
      return listEquals(next.ids, body['ids'] as List<String>);
    }
    if (op == 'edit') {
      return next.queued.any(
        (e) =>
            e.id == id && e.text == body['text'] && e.editId == body['editId'],
      );
    }
    return !next.ids.contains(id) && !next.unknown.any((e) => e.id == id);
  }
}

String messageReceipt(Snapshot s, Json wire, String id) {
  final receipts = rows(wire['receipts']);
  _require(
    s.rootWriter &&
        wire['draftAccountIdentity'] == s.account &&
        wire['identityPending'] != true &&
        _uuid.hasMatch(id) &&
        receipts.length == 1 &&
        (wire['receipts'] as List).length == 1 &&
        receipts.first['id'] == id,
  );
  return str(receipts.single['status']);
}

const queueReceiptLabels = {
  'accepted': '网关已接收',
  'queued': '网关已排队',
  'delivered': '已送达',
  'sent': '已发送',
  'ready': '网关已就绪',
  'withdrawn': '网关已撤回',
  'cancelled': '网关已取消',
  'ignored': '网关已忽略',
  'notFound': '未找到回执，消息仍可能已送达',
  'unknown': '发送结果仍待确认',
  'failed': '网关报告发送失败',
  'rejected': '网关已拒绝',
};

import 'package:code_assistant/draft_usage.dart';
import 'package:code_assistant/transport.dart';
import 'archive_fixture.dart';

// Private storage, synthetic conversation and gateway. The unique identity
// and address keep the test independent of the other emulator scenarios.
class DeviceUsageFixture extends ArchiveFixture
    implements DraftUsagePort, DraftDirectoryPort, DeviceVerification {
  bool verified = false;
  String? gatewayIdentity;
  @override
  Future<bool> verifyDevice() async => verified;
  DeviceUsageFixture({String? id})
    : identity = id ?? 'usage-${DateTime.now().microsecondsSinceEpoch}';
  final native = PrivateTransport();
  bool denyHistory = false;
  final String identity;
  @override
  void describeDraft(String key, String title, String project, String app) =>
      native.describeDraft(key, title, project, app);
  @override
  Future<List<dynamic>> draftDirectory(String owner) =>
      native.draftDirectory(owner);
  bool local(String name) =>
      DraftUsage.field(name) != null ||
      name.startsWith('preferences:') ||
      name == 'retained-records-v1' ||
      name == 'offline-previous-hosts-v1' ||
      name.startsWith('offline-accounts:') ||
      name.startsWith('offline-owner:') ||
      name.startsWith('offline-edit:') ||
      name.startsWith('cursor:[') ||
      name.startsWith('pending:[');
  String get address => 'https://$identity.demo.ts.net';
  final names = <String>{};
  @override
  Future<Json> request(String path, [Json? body]) async {
    if (denyHistory && path.contains('mode=recent')) {
      throw GatewayHttpFailure(403);
    }
    final data = await super.request(path, body);
    if (path == '/api/auth') {
      obj(data['sessionSync'])['identity'] = gatewayIdentity ?? identity;
    }
    return data;
  }

  @override
  Future<Object?> archiveRequest(Json request) =>
      native.archiveRequest(request);

  @override
  Future<DraftUsage> draftUsage(String scope) => native.draftUsage(scope);

  String localKey(String name) => name == 'retained-records-v1'
      ? 'test-retained:$identity'
      : name == 'offline-previous-hosts-v1'
      ? 'test-previous:$identity'
      : name;

  @override
  Future<String?> read(String name) =>
      local(name) ? native.read(localKey(name)) : super.read(name);

  @override
  Future<void> save(String name, String? value) async {
    if (!local(name)) return super.save(name, value);
    names.add(localKey(name));
    await native.save(localKey(name), value);
  }

  @override
  Future<bool> replaceDraft(
    Map<String, String?> expected,
    Map<String, String?> changes,
  ) {
    names.addAll(changes.keys);
    return native.replaceDraft(expected, changes);
  }

  Future<void> cleanup() async {
    for (final name in names) {
      await native.save(name, null);
    }
    await events.close();
  }
}

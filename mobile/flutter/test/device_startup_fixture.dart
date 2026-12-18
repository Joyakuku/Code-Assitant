import 'package:code_assistant/workbench.dart';
import 'fixture.dart';
import 'usage_fixture.dart';

class DeviceStartupFixture extends DeviceUsageFixture {
  DeviceStartupFixture({super.id});
  final attempts = <String>[];
  static const startupKey = 'local:connect-on-launch:v1';

  bool separate(String key) =>
      key == 'computers' || key == startupKey || key.startsWith('last:');

  @override
  bool local(String name) => separate(name) || super.local(name);
  @override
  String localKey(String name) =>
      separate(name) ? 'launch-test:$identity:$name' : super.localKey(name);

  @override
  Future<void> connect(String host, void Function(String) report) async {
    attempts.add(host);
    await super.connect(host, report);
  }

  Future<void> seed() async {
    final w = Workbench(this);
    await w.connect('https://other-$identity.demo.ts.net');
    await save('last:${w.scope}', null);
    await w.disconnect();
    await w.connect(address);
    await w.open(w.chats.firstWhere((e) => e.id == second));
    await w.edit('核对列表后再提交');
    await w.setConnectOnLaunch(true);
    await w.disconnect();
    w.dispose();
    attempts.clear();
    calls.clear();
  }
}

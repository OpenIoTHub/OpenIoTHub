import 'package:bonsoir/bonsoir.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openiothub/network/openiothub/mdns_publisher_bonsoir.dart';
import 'package:openiothub_service/openiothub_service.dart'
    show MdnsRegistration;

/// 不走平台通道的假广播。
class _FakeBroadcastAction extends BonsoirAction<BonsoirBroadcastEvent> {
  _FakeBroadcastAction(this.service, {this.failOnStart = false});

  final BonsoirService service;
  final bool failOnStart;
  bool readyCalled = false;
  bool started = false;
  bool stopped = false;

  @override
  Stream<BonsoirBroadcastEvent>? get eventStream => null;

  @override
  Future<void> get ready async => readyCalled = true;

  @override
  Future<void> start() async {
    if (failOnStart) throw StateError('nsd unavailable');
    started = true;
  }

  @override
  Future<void> stop() async => stopped = true;

  @override
  bool get isReady => readyCalled && !stopped;

  @override
  bool get isStopped => stopped;
}

void main() {
  late List<_FakeBroadcastAction> actions;
  var failOnStart = false;

  BonsoirMdnsPublisher newPublisher() => BonsoirMdnsPublisher(
    broadcastFactory: (service) {
      final action = _FakeBroadcastAction(service, failOnStart: failOnStart);
      actions.add(action);
      return BonsoirActionHandler<BonsoirBroadcastEvent>(action: action);
    },
  );

  const registration = MdnsRegistration(
    instance: 'nas',
    type: '_http._tcp',
    port: 18080,
    txt: ['name=NAS', 'id=abc=def', 'flag'],
  );

  setUp(() {
    actions = <_FakeBroadcastAction>[];
    failOnStart = false;
  });

  test('publish 用 bonsoir 广播同名服务，unpublish 停止广播', () async {
    final publisher = newPublisher();
    await publisher.publish(registration);

    expect(actions, hasLength(1));
    final action = actions.single;
    expect(action.readyCalled, isTrue);
    expect(action.started, isTrue);
    expect(action.service.name, 'nas');
    expect(action.service.type, '_http._tcp');
    expect(action.service.port, 18080);
    expect(action.service.attributes, {
      'name': 'NAS',
      'id': 'abc=def',
      'flag': '',
    });
    expect(publisher.activeCount, 1);

    // 同一条记录重复发布不会再建广播
    await publisher.publish(registration);
    expect(actions, hasLength(1));

    await publisher.unpublish(registration);
    expect(action.stopped, isTrue);
    expect(publisher.activeCount, 0);

    // 没发布过的记录：什么都不做
    await publisher.unpublish(registration);
  });

  test('同一实例换 TXT 时，先 unpublish 再 publish 会换成新属性', () async {
    final publisher = newPublisher();
    await publisher.publish(registration);
    await publisher.unpublish(registration);
    await publisher.publish(
      const MdnsRegistration(
        instance: 'nas',
        type: '_http._tcp',
        port: 18080,
        txt: ['run_id=abc', 'server_host=127.0.0.1'],
      ),
    );

    expect(actions, hasLength(2));
    expect(actions.first.stopped, isTrue);
    expect(actions.last.started, isTrue);
    expect(actions.last.service.attributes['run_id'], 'abc');
    expect(actions.last.service.attributes['server_host'], '127.0.0.1');
    expect(publisher.activeCount, 1);
  });

  test('类型带 .local. 后缀时去掉后缀；不是 _xxx._tcp/_udp 的记录跳过', () async {
    final publisher = newPublisher();
    await publisher.publish(
      const MdnsRegistration(
        instance: 'cam',
        type: '_rfb._tcp.local.',
        port: 5901,
      ),
    );
    expect(actions.single.service.type, '_rfb._tcp');

    await publisher.publish(
      const MdnsRegistration(instance: 'x', type: 'http', port: 80),
    );
    await publisher.publish(
      const MdnsRegistration(instance: '', type: '_http._tcp', port: 80),
    );
    await publisher.publish(
      const MdnsRegistration(instance: 'x', type: '_http._tcp', port: 0),
    );
    expect(actions, hasLength(1));
    expect(publisher.activeCount, 1);
  });

  test('广播启动失败时抛出异常且不留下记录', () async {
    failOnStart = true;
    final publisher = newPublisher();
    await expectLater(publisher.publish(registration), throwsStateError);
    expect(publisher.activeCount, 0);
    expect(actions.single.stopped, isTrue);

    // 之后可以重试
    failOnStart = false;
    await publisher.publish(registration);
    expect(publisher.activeCount, 1);
  });

  test('stopAll 停止全部广播', () async {
    final publisher = newPublisher();
    await publisher.publish(registration);
    await publisher.publish(
      const MdnsRegistration(instance: 'nas', type: '_ssh._tcp', port: 10022),
    );
    expect(publisher.activeCount, 2);

    await publisher.stopAll();
    expect(publisher.activeCount, 0);
    expect(actions.every((a) => a.stopped), isTrue);
  });
}

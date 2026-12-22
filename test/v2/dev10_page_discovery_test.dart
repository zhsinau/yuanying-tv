import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:flauncher/playback/page_discovery.dart';
import 'package:flauncher/playback/pansou.dart';

Future<void> tick() => Future<void>.delayed(Duration.zero);
void main() {
  test(
      'one throwing abort callback does not prevent other sources from cancelling',
      () {
    final t = Cancellation();
    var stopped = false;
    t.attach(() => throw StateError('fixture'));
    t.attach(() => stopped = true);
    t.cancel();
    expect(stopped, true);
  });
  test('independent lease exists before synchronous page detach callback', () async {
    final d=PageDiscovery('sync'),owner=Object();d.attach(owner);
    await d.run((token) async {d.detach(owner);expect(token.cancelled,false);});
    expect(PageDiscovery.active,0);
  });
  test('normal run, repeated attach/build merges one work request', () async {
    final d = PageDiscovery('a'), a = Object(), gate = Completer<void>();
    var starts = 0;
    d.attach(a);
    d.attach(a);
    Future<void> action(Cancellation t) async {
      starts++;
      await gate.future;
      t.check();
    }

    final f = d.run(action, owner: a), g = d.run(action, owner: a);
    expect(starts, 1);
    expect(d.running, true);
    gate.complete();
    await Future.wait([f, g]);
    expect(d.running, false);
    d.detach(a);
    expect(PageDiscovery.active, 0);
  });
  test('one shared consumer leaves, last consumer cancels underlying request',
      () async {
    final d = PageDiscovery('a'),
        a = Object(),
        b = Object(),
        stopped = Completer<void>();
    var aborts = 0;
    d.attach(a);
    d.attach(b);
    final f = d.run((t) async {
      t.attach(() {
        aborts++;
        stopped.complete();
      });
      await stopped.future;
    }, owner: a);
    final g = d.run((_) async {
      fail('must share');
    }, owner: b);
    d.detach(a);
    expect(aborts, 0);
    expect(d.running, true);
    d.detach(b);
    await Future.wait([f, g]);
    await tick();
    expect(aborts, 1);
    expect(d.running, false);
    expect(PageDiscovery.draining, 0);
  });
  test(
      'A cancels while B starts; late A cannot publish and draining is observable',
      () async {
    final a = PageDiscovery('A'),
        b = PageDiscovery('B'),
        oa = Object(),
        ob = Object(),
        old = Completer<void>(),
        fresh = Completer<void>();
    final published = <String>[];
    a.attach(oa);
    b.attach(ob);
    final fa = a.run((t) async {
      await old.future;
      t.check();
      published.add('A');
    }, owner: oa);
    a.detach(oa);
    await fa;
    expect(PageDiscovery.draining, 1);
    final fb = b.run((t) async {
      await fresh.future;
      t.check();
      published.add('B');
    }, owner: ob);
    fresh.complete();
    await fb;
    old.complete();
    await tick();
    expect(published, ['B']);
    expect(PageDiscovery.draining, 0);
    b.detach(ob);
  });
  test('old owner is rejected, new entry can run during old unwind', () async {
    final d = PageDiscovery('same'),
        old = Object(),
        next = Object(),
        gate = Completer<void>();
    var calls = 0;
    d.attach(old);
    final f = d.run((t) async {
      await gate.future;
      t.check();
    }, owner: old);
    d.detach(old);
    await f;
    await d.run((_) async {
      calls++;
    }, owner: old);
    expect(calls, 0);
    d.attach(next);
    await d.run((_) async {
      calls++;
    }, owner: next);
    expect(calls, 1);
    gate.complete();
    await tick();
    d.detach(next);
    expect(PageDiscovery.active, 0);
    expect(PageDiscovery.draining, 0);
  });
  test(
      'explicit prepare lease remains legal after page leaves; no global cancel',
      () async {
    final d = PageDiscovery('a'), o = Object(), gate = Completer<void>();
    Cancellation? token;
    d.attach(o);
    final f = d.run((t) async {
      token = t;
      await gate.future;
    }, owner: o);
    final prepare = d.run((_) async {
      fail('joined operation expected');
    });
    d.detach(o);
    expect(token!.cancelled, false);
    gate.complete();
    await Future.wait([f, prepare]);
    expect(PageDiscovery.active, 0);
  });
  test(
      '200 rapid two-show switches leave no orphan readers; independent work survives',
      () async {
    final background = Completer<void>(), b = PageDiscovery('legal-scheduler');
    final job = b.run((_) => background.future);
    var maxActive = 0, cancelled = 0;
    for (var i = 0; i < 200; i++) {
      final d = PageDiscovery('show${i % 2}'),
          o = Object(),
          stop = Completer<void>();
      d.attach(o);
      final f = d.run((t) async {
        t.attach(() {
          cancelled++;
          stop.complete();
        });
        await stop.future;
      }, owner: o);
      if (PageDiscovery.active > maxActive) maxActive = PageDiscovery.active;
      d.detach(o);
      await f;
      await tick();
      expect(PageDiscovery.active, 1);
      expect(PageDiscovery.draining, 0);
    }
    expect(cancelled, 200);
    expect(maxActive, 2);
    background.complete();
    await job;
    expect(PageDiscovery.active, 0);
  });
}

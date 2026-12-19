import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:duanju_app/core_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void _echoWorkerEntry(SendPort initPort) {
  final commands = ReceivePort();
  initPort.send(commands.sendPort);
  var calls = 0;
  final token = Isolate.current.hashCode;
  commands.listen((message) {
    if (message == null) {
      commands.close();
      return;
    }
    final request = message as (SendPort, String);
    final reply = request.$1;
    final payload = jsonDecode(request.$2) as Map<String, dynamic>;
    final mode = payload['mode'];
    if (mode == 'throw') {
      reply.send((false, 'boom'));
      return;
    }
    if (mode == 'kill') {
      Isolate.current.kill(priority: Isolate.immediate);
      return;
    }
    calls++;
    final delayMs = payload['delayMs'] as int? ?? 0;
    Future<void> respond() async {
      if (delayMs > 0) {
        await Future<void>.delayed(Duration(milliseconds: delayMs));
      }
      reply.send((true, {'calls': calls, 'token': token, 'id': payload['id']}));
    }

    unawaited(respond());
  });
}

void main() {
  test('sequential calls reuse one worker isolate', () async {
    final pool = NativeWorkerPool(entryPoint: _echoWorkerEntry);
    addTearDown(pool.dispose);
    final first = await pool.run(jsonEncode({'mode': 'ok', 'id': 1}));
    final second = await pool.run(jsonEncode({'mode': 'ok', 'id': 2}));
    expect(first['calls'], 1);
    expect(second['calls'], 2);
    expect(second['token'], first['token']);
    expect(pool.idleCount, 1);
  });

  test('concurrent calls run on separate workers up to maxIdle', () async {
    final pool = NativeWorkerPool(maxIdle: 2, entryPoint: _echoWorkerEntry);
    addTearDown(pool.dispose);
    final results = await Future.wait([
      pool.run(jsonEncode({'mode': 'ok', 'id': 1, 'delayMs': 60})),
      pool.run(jsonEncode({'mode': 'ok', 'id': 2, 'delayMs': 60})),
      pool.run(jsonEncode({'mode': 'ok', 'id': 3, 'delayMs': 60})),
    ]);
    expect(results.map((entry) => entry['id']).toList(), [1, 2, 3]);
    expect(results.map((entry) => entry['token']).toSet().length, 3);
    expect(pool.idleCount, 2);
  });

  test('worker exception propagates and replaces the worker', () async {
    final pool = NativeWorkerPool(entryPoint: _echoWorkerEntry);
    addTearDown(pool.dispose);
    final initial = await pool.run(jsonEncode({'mode': 'ok'}));
    await expectLater(
      pool.run(jsonEncode({'mode': 'throw'})),
      throwsA(isA<StateError>()),
    );
    final recovered = await pool.run(jsonEncode({'mode': 'ok'}));
    expect(recovered['calls'], 1);
    expect(recovered['token'], isNot(initial['token']));
    expect(pool.idleCount, 1);
  });

  test('fatal worker exit propagates through live exitPort', () async {
    final pool = NativeWorkerPool(entryPoint: _echoWorkerEntry);
    addTearDown(pool.dispose);
    final initial = await pool.run(jsonEncode({'mode': 'ok'}));
    await expectLater(
      pool.run(jsonEncode({'mode': 'kill'})),
      throwsA(isA<StateError>()),
    );
    final recovered = await pool.run(jsonEncode({'mode': 'ok'}));
    expect(recovered['calls'], 1);
    expect(recovered['token'], isNot(initial['token']));
    expect(pool.idleCount, 1);
  });

  test('idle TTL evicts idle workers', () async {
    final pool = NativeWorkerPool(
      idleTtl: const Duration(milliseconds: 80),
      entryPoint: _echoWorkerEntry,
    );
    addTearDown(pool.dispose);
    await pool.run(jsonEncode({'mode': 'ok'}));
    expect(pool.idleCount, 1);
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(pool.idleCount, 0);
  });
}

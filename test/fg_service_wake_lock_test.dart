import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel(
    'dev.imranr.obtainium/bg_update_service',
  );

  late List<MethodCall> calls;
  int? beginRunResult;

  setUp(() {
    calls = <MethodCall>[];
    beginRunResult = 1;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          if (call.method == 'beginRun') {
            return beginRunResult;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'alarm tick acquires wifi lock only when work starts and always ends run',
    () async {
      bool ran = false;
      final MyTaskHandler handler = MyTaskHandler(
        runCheck: ({onWorkStarted}) async {
          ran = true;
          await onWorkStarted?.call();
        },
      );

      handler.onReceiveData(<String, dynamic>{
        'command': MyTaskHandler.bgCheckCommand,
        'runId': 7,
      });
      await pumpEventQueue();

      expect(ran, isTrue);
      expect(calls.map((c) => c.method).toList(), <String>[
        'acquireWifiLock',
        'endRun',
      ]);
      expect(calls[0].arguments, 7);
      expect(calls[1].arguments, 7);
    },
  );

  test(
    'skipped alarm tick releases wake lock without acquiring wifi lock',
    () async {
      final MyTaskHandler handler = MyTaskHandler(
        runCheck: ({onWorkStarted}) async {
          // Skipped ("nothing due"): onWorkStarted is never called.
        },
      );

      handler.onReceiveData(<String, dynamic>{
        'command': MyTaskHandler.bgCheckCommand,
        'runId': 12,
      });
      await pumpEventQueue();

      expect(calls.map((c) => c.method).toList(), <String>['endRun']);
      expect(calls[0].arguments, 12);
    },
  );

  test('alarm tick still calls endRun when check throws', () async {
    final MyTaskHandler handler = MyTaskHandler(
      runCheck: ({onWorkStarted}) async {
        await onWorkStarted?.call();
        throw StateError('network failure');
      },
    );

    handler.onReceiveData(<String, dynamic>{
      'command': MyTaskHandler.bgCheckCommand,
      'runId': 9,
    });
    await pumpEventQueue();

    expect(calls.map((c) => c.method).toList(), <String>[
      'acquireWifiLock',
      'endRun',
    ]);
    expect(calls[1].arguments, 9);
  });

  test('onStart acquires run via beginRun and releases via endRun', () async {
    beginRunResult = 42;
    bool ran = false;
    final MyTaskHandler handler = MyTaskHandler(
      runCheck: ({onWorkStarted}) async {
        ran = true;
        await onWorkStarted?.call();
      },
    );

    await handler.onStart(DateTime.now(), TaskStarter.developer);
    await pumpEventQueue();

    expect(ran, isTrue);
    expect(calls.map((c) => c.method).toList(), <String>[
      'beginRun',
      'acquireWifiLock',
      'endRun',
    ]);
    expect(calls[1].arguments, 42);
    expect(calls[2].arguments, 42);
  });

  test('onStart skips when native reports a run is already active', () async {
    beginRunResult = null;
    bool ran = false;
    final MyTaskHandler handler = MyTaskHandler(
      runCheck: ({onWorkStarted}) async {
        ran = true;
      },
    );

    await handler.onStart(DateTime.now(), TaskStarter.system);
    await pumpEventQueue();

    expect(ran, isFalse);
    expect(calls.map((c) => c.method).toList(), <String>['beginRun']);
  });

  test(
    'onRepeatEvent and unrelated data payloads do not trigger runs',
    () async {
      bool ran = false;
      final MyTaskHandler handler = MyTaskHandler(
        runCheck: ({onWorkStarted}) async {
          ran = true;
        },
      );

      handler.onRepeatEvent(DateTime.now());
      handler.onReceiveData('unrelated');
      handler.onReceiveData(<String, dynamic>{'command': 'other'});
      await pumpEventQueue();

      expect(ran, isFalse);
      expect(calls, isEmpty);
    },
  );
}

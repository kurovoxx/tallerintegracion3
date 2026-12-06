import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/notes/drive_sync_signal.dart';

void main() {
  test('waitForPending espera la sincronización en vuelo', () async {
    final completer = Completer<void>();
    DriveSyncSignal.trackPending('owner-a', completer.future);
    var done = false;
    final wait = DriveSyncSignal.waitForPending('owner-a').then((_) {
      done = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(done, isFalse);
    completer.complete();
    await wait;
    expect(done, isTrue);
  });

  test('waitForPending tolera una sincronización fallida', () async {
    final completer = Completer<void>();
    DriveSyncSignal.trackPending('owner-b', completer.future);
    final wait = DriveSyncSignal.waitForPending('owner-b');
    completer.completeError(StateError('falló'));
    await wait;
  });

  test('waitForPending no espera a otro dueño', () async {
    final completer = Completer<void>();
    DriveSyncSignal.trackPending('owner-c', completer.future);
    await DriveSyncSignal.waitForPending(
      'owner-d',
    ).timeout(const Duration(milliseconds: 50));
    completer.complete();
  });
}

// Regresión: «setState() called after dispose()» en AllNotesScreen.
//
// La sincronización automática se lanza con `unawaited` desde _initAndLoad,
// así que sigue viva si el usuario cierra la pantalla. Antes, al volver de
// `await getDriveStatus()` se hacía `setState(() => _isReconciling = true)`
// sin revisar `mounted`: cerraba la app con "setState() called after dispose()".
//
// Este test monta la pantalla, espera a que la sincronización esté esperando
// la respuesta de Drive, desmonta la pantalla y solo entonces responde. Con
// el bug, takeException() devuelve la excepción de setState.
import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/database/app_database.dart';
import 'package:taller_integracion_front/core/database/local_notes_repository.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/notes/all_notes_screen.dart';

import 'support/service_uri.dart';

void main() {
  const uuid = '12345678-1234-4234-8234-123456789abc';

  String jwtFor(String userId) =>
      'e30.${base64Url.encode(utf8.encode(jsonEncode({'user_id': userId, 'exp': 9999999999}))).replaceAll('=', '')}.test';

  http.Response json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession(jwtFor('owner'), {'id': 'owner'});
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    notesHttpClientOverride = null;
    await SessionManager.clear();
    await db.close();
  });

  testWidgets('desmontar mientras se consulta Drive no llama setState', (
    tester,
  ) async {
    // Una nota local basta para entrar a la rama que sincroniza en segundo
    // plano con `unawaited(...)`.
    await LocalNotesRepository(db).upsertNote(
      LocalNote(
        id: uuid,
        title: 'Una',
        content: 'contenido',
        visibility: 'private',
        updatedAt: DateTime.now(),
        ownerUserId: 'owner',
        version: 1,
        needsSync: false,
      ),
    );
    notesHttpClientOverride = MockClient((request) async {
      if (request.url.servicePath == '/notes/me') {
        return json({
          'notes': [
            {'id': uuid, 'title': 'Una', 'version': 1},
          ],
        });
      }
      if (request.method == 'POST' &&
          request.url.servicePath == '/notes/reconcile') {
        return json({
          'removed_notes': 0,
          'removed_attachments': 0,
          'pending': 0,
          'removed_note_ids': <String>[],
        });
      }
      return json({}, 404);
    });

    final driveStatus = Completer<bool>();
    var driveStatusRequested = false;

    tester.view.physicalSize = const Size(1400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: AllNotesScreen(
          database: db,
          syncDriveStatusChecker: () {
            driveStatusRequested = true;
            return driveStatus.future;
          },
        ),
      ),
    );

    // Dar tiempo a que el sync en segundo plano llegue al chequeo de Drive
    // (MockClient responde al instante, pero Drift usa I/O real).
    for (var i = 0; i < 100 && !driveStatusRequested; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      driveStatusRequested,
      isTrue,
      reason: 'la sincronización automática no llegó a consultar Drive',
    );

    // Cerrar la pantalla antes de que Drive responda: el sync sigue en vuelo.
    await tester.pumpWidget(const SizedBox());
    driveStatus.complete(true);

    // Dejar que la cadena despierte con la pantalla ya desmontada.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(tester.takeException(), isNull);
  });
}

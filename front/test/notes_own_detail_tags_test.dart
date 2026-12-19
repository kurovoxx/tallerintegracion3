import 'support/service_uri.dart';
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

// Al abrir un apunte propio desde «Mis apuntes», el detalle debe mostrar sus
// etiquetas aunque estén guardadas solo como metadata local.
void main() {
  const id = '12345678-1234-4234-8234-123456789abc';
  final jwt =
      'eyJhbGciOiJIUzI1NiJ9.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'owner', 'exp': 9999999999}))).replaceAll('=', '')}.sig';

  setUp(() => SharedPreferences.setMockInitialValues({}));

  http.Response json(Object data, [int code = 200]) => http.Response(
    jsonEncode(data),
    code,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Future<void> settle(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('detalle de apunte propio muestra sus etiquetas', (t) async {
    await SessionManager.saveSession(jwt, {
      'id': 'owner',
    }, refreshToken: 'test-refresh');
    addTearDown(SessionManager.clear);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final repo = LocalNotesRepository(db);
    await t.runAsync(
      () => repo.upsertNote(
        LocalNote(
          needsSync: false,
          id: id,
          title: 'Apunte etiquetado',
          content: 'Contenido del apunte',
          visibility: 'private',
          tagsJson: jsonEncode(['cálculo', 'ejemplo']),
          updatedAt: DateTime.now(),
          ownerUserId: 'owner',
          version: 1,
        ),
      ),
    );

    notesHttpClientOverride = MockClient((r) async {
      if (r.url.servicePath == '/notes/me') {
        return json({
          'notes': [
            {
              'id': id,
              'title': 'Apunte etiquetado',
              'version': 1,
              'tags': ['cálculo', 'ejemplo'],
            },
          ],
        });
      }
      if (r.url.servicePath == '/notes/$id/stats') {
        return json({
          'note_id': id,
          'likes_count': 0,
          'saves_count': 0,
          'is_liked': false,
          'is_saved': false,
        });
      }
      if (r.url.servicePath == '/notes/$id') {
        return json({
          'id': id,
          'user_id': 'owner',
          'title': 'Apunte etiquetado',
          'content': 'Contenido del apunte',
          'visibility': 'private',
          'version': 1,
          'is_own': true,
          'tags': ['cálculo', 'ejemplo'],
          'attachments': [],
        });
      }
      return json({}, 404);
    });
    addTearDown(() async {
      notesHttpClientOverride = null;
      await SessionManager.clear();
    });

    t.view.physicalSize = const Size(1400, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);

    await t.pumpWidget(MaterialApp(home: AllNotesScreen(database: db)));
    await settle(t);
    await t.tap(find.text('Apunte etiquetado').first);
    await settle(t);

    expect(
      find.byKey(const ValueKey('note-detail-tag-cálculo')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('note-detail-tag-ejemplo')),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
    await t.runAsync(db.close);
  });
}

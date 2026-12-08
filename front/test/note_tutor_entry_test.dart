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
import 'package:taller_integracion_front/features/ai_assistant/note_tutor_screen.dart';
import 'package:taller_integracion_front/features/notes/all_notes_screen.dart';
import 'package:taller_integracion_front/features/notes/notes_api.dart';
import 'package:taller_integracion_front/features/notes/public_note_preview_screen.dart';

const _id = '12345678-1234-4234-8234-123456789abc';

http.Response _json(Object data, [int code = 200]) => http.Response(
  jsonEncode(data),
  code,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('vista previa pública abre el tutor del mismo apunte', (
    tester,
  ) async {
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final client = MockClient((r) async {
      if (r.url.path == '/notes/$_id') {
        return _json({
          'id': _id,
          'user_id': 'autor',
          'title': 'Física I',
          'content': '# Cinemática',
          'visibility': 'public',
          'is_own': false,
          'attachments': [],
        });
      }
      return _json({}, 404);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: PublicNotePreviewScreen(
          noteId: _id,
          api: NotesApi(client: client, baseUrl: 'http://notes'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('note-ask-ai')));
    await tester.tap(find.byKey(const Key('note-ask-ai')));
    await tester.pumpAndSettle();
    final screen = tester.widget<NoteTutorScreen>(find.byType(NoteTutorScreen));
    expect(screen.noteId, _id);
    expect(screen.noteTitle, 'Física I');
    expect(find.byKey(const Key('note-tutor-gemini-notice')), findsOneWidget);
  });

  // Visor de «Mis apuntes»: con la nota sincronizada abre el tutor; con
  // cambios locales pendientes (needsSync) no lo abre y avisa.
  for (final pending in [false, true]) {
    testWidgets('visor de apuntes: needsSync=$pending', (t) async {
      final jwt =
          'eyJhbGciOiJIUzI1NiJ9.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'owner', 'exp': 9999999999}))).replaceAll('=', '')}.firma';
      await SessionManager.saveSession(jwt, {
        'id': 'owner',
      }, refreshToken: 'test-refresh');
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final repo = LocalNotesRepository(db);
      await t.runAsync(
        () => repo.upsertNote(
          LocalNote(
            id: _id,
            title: 'Nota del tutor',
            content: 'La integral definida calcula áreas.',
            visibility: 'private',
            updatedAt: DateTime.now(),
            ownerUserId: 'owner',
            version: 1,
            needsSync: pending,
          ),
        ),
      );
      final tutorCalls = <String>[];
      notesHttpClientOverride = MockClient((r) async {
        if (r.url.servicePath.endsWith('/ai/ask')) {
          tutorCalls.add(r.url.servicePath);
        }
        // Un PATCH de sincronización falla: la nota sigue pendiente.
        if (r.method == 'PATCH' || r.method == 'POST') {
          return _json({
            'error': {'code': 'internal_error'},
          }, 503);
        }
        if (r.url.servicePath == '/notes/me') {
          return _json({
            'notes': [
              {'id': _id, 'title': 'Nota del tutor', 'version': 1},
            ],
          });
        }
        if (r.url.servicePath == '/notes/$_id') {
          return _json({
            'id': _id,
            'user_id': 'owner',
            'title': 'Nota del tutor',
            'content': 'La integral definida calcula áreas.',
            'version': 1,
            'attachments': [],
          });
        }
        return _json({}, 404);
      });
      addTearDown(() async {
        notesHttpClientOverride = null;
        await SessionManager.clear();
      });
      t.view.physicalSize = const Size(1400, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);

      Future<void> settle() async {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        for (var i = 0; i < 5; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
      }

      await t.pumpWidget(MaterialApp(home: AllNotesScreen(database: db)));
      await settle();
      await t.tap(find.text('Nota del tutor').first);
      await settle();
      final button = find.byKey(const Key('note-ask-ai'));
      await t.scrollUntilVisible(
        button,
        250,
        scrollable: find.byType(Scrollable).last,
      );
      await t.tap(button);
      await settle();
      if (pending) {
        expect(find.text(kNoteTutorSyncFirstMessage), findsOneWidget);
        expect(find.byType(NoteTutorScreen), findsNothing);
      } else {
        expect(find.byType(NoteTutorScreen), findsOneWidget);
        expect(
          t.widget<NoteTutorScreen>(find.byType(NoteTutorScreen)).noteId,
          _id,
        );
      }
      // Abrir el tutor no envía nada hasta que el estudiante pregunta.
      expect(tutorCalls, isEmpty);
      await t.runAsync(db.close);
    });
  }
}

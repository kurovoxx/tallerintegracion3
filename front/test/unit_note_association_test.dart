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
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/course_detail_tabs.dart';
import 'package:taller_integracion_front/features/notes/all_notes_screen.dart';

void main() {
  testWidgets('unidad asocia apuntes existentes y permite crear asociados', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('unit-test-token', {'id': 'user'});
    addTearDown(SessionManager.clear);
    var creationRequestSent = false;
    notesHttpClientOverride = MockClient((request) async {
      if (request.method == 'POST' && request.url.path.endsWith('/notes')) {
        creationRequestSent = true;
        expect(
          (jsonDecode(request.body) as Map<String, dynamic>)['subject_id'],
          'subject-1',
        );
      }
      return http.Response('{}', 404);
    });
    addTearDown(() => notesHttpClientOverride = null);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LocalNotesRepository(db);
    await repo.upsertNote(
      LocalNote(
        needsSync: false,
        id: 'note-1',
        title: 'Apunte de prueba',
        content: 'Contenido',
        visibility: 'private',
        updatedAt: DateTime.now(),
      ),
    );
    final api = AcademicApi(
      baseUrl: 'http://academic.test',
      client: MockClient((request) async {
        if (request.url.path == '/subjects/subject-1/grades') {
          return http.Response(
            jsonEncode({'items': []}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        expect(request.url.path, '/subjects/subject-1/contents');
        return http.Response(
          jsonEncode({
            'items': [
              {
                'id': 'unit-1',
                'subject_id': 'subject-1',
                'title': 'Unidad 1',
                'position': 0,
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(api.dispose);

    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ContentsTab(
              subjectId: 'subject-1',
              subjectCode: 'MAT-101',
              subjectName: 'Matemática',
              api: api,
              database: db,
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    await tester.tap(find.text('Unidad 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('add-unit-note-unit-1')));
    await tester.pumpAndSettle();

    expect(find.text('Apunte de prueba'), findsOneWidget);
    expect(find.text('CREAR APUNTE PARA ESTA UNIDAD'), findsOneWidget);
    await tester.tap(find.text('Apunte de prueba'));
    await tester.pumpAndSettle();

    expect((await repo.getNotesForUnit('unit-1')).map((note) => note.id), [
      'note-1',
    ]);

    await tester.tap(find.byKey(const ValueKey('add-unit-note-unit-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CREAR APUNTE PARA ESTA UNIDAD'));
    await tester.pumpAndSettle();
    final titleField = find
        .descendant(
          of: find.byType(NeobrutalistDialog).last,
          matching: find.byType(TextField),
        )
        .first;
    await tester.enterText(titleField, '[MAT-101] Apunte nuevo');
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'GUARDAR').last);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(
      (await repo.getNotesForUnit('unit-1')).map((note) => note.title).toSet(),
      {'Apunte de prueba', '[MAT-101] Apunte nuevo'},
    );
    expect(creationRequestSent, isTrue);

    await tester.tap(find.byTooltip('Volver'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apunte de prueba').last);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Editar'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/database/app_database.dart';
import 'package:taller_integracion_front/core/database/local_unit_grades_repository.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/course_detail_tabs.dart';

void main() {
  testWidgets('unidad asocia y muestra evaluaciones con o sin nota', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('unit-grade-test-token', {'id': 'user'});
    addTearDown(SessionManager.clear);

    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = LocalUnitGradesRepository(db);
    final grades = <Map<String, dynamic>>[
      {
        'grade': {
          'id': 'grade-pending',
          'subject_id': 'subject-1',
          'name': 'Control pendiente',
          'weight': 0.25,
          'score': null,
          'status': 'pending',
        },
        'children': [],
      },
      {
        'grade': {
          'id': 'grade-graded',
          'subject_id': 'subject-1',
          'name': 'Prueba calificada',
          'weight': 0.5,
          'score': 55,
          'status': 'graded',
        },
        'children': [],
      },
    ];
    final patchedScores = <String, int?>{};
    final api = AcademicApi(
      baseUrl: 'http://academic.test',
      client: MockClient((request) async {
        if (request.url.path == '/subjects/subject-1/contents') {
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
        }
        if (request.method == 'PATCH' &&
            request.url.path.startsWith('/grades/')) {
          final payload = jsonDecode(request.body) as Map<String, dynamic>;
          final gradeId = request.url.path.split('/').last;
          patchedScores[gradeId] = payload['score'] as int?;
          final node = grades.singleWhere(
            (entry) =>
                (entry['grade'] as Map<String, dynamic>)['id'] == gradeId,
          );
          (node['grade'] as Map<String, dynamic>)
            ..['score'] = payload['score']
            ..['status'] = payload['status'];
          return http.Response('', 200);
        }
        if (request.url.path == '/subjects/subject-1/grades') {
          return http.Response(
            jsonEncode({'items': grades}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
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
    await tester.tap(find.byKey(const ValueKey('add-unit-grade-unit-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Control pendiente'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('unit-grade-percent-grade-pending')),
      findsOneWidget,
    );
    expect(find.text('25%'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('unit-grade-score-grade-pending')),
      findsOneWidget,
    );
    expect(find.text('-'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('add-unit-grade-unit-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Prueba calificada'));
    await tester.pumpAndSettle();

    expect(find.text('50%'), findsOneWidget);
    expect(find.text('5.5'), findsOneWidget);
    expect(find.byTooltip('Evaluación calificada'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('edit-unit-grade-grade-graded')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('unit-grade-score-input')),
      '62',
    );
    await tester.pump();
    expect(find.text('Escala detectada: 10 – 70'), findsOneWidget);
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'GUARDAR').last);
    await tester.pumpAndSettle();
    expect(patchedScores['grade-graded'], 62);
    expect(find.text('6.2'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('edit-unit-grade-grade-pending')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('unit-grade-score-input')),
      '8',
    );
    await tester.pump();
    expect(
      find.text('Fuera de rango: usa de 1.0 a 7.0 o de 10 a 70.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<NeobrutalistButton>(
            find.widgetWithText(NeobrutalistButton, 'GUARDAR').last,
          )
          .onPressed,
      isNull,
    );
    await tester.enterText(
      find.byKey(const ValueKey('unit-grade-score-input')),
      '4,5',
    );
    await tester.pump();
    expect(find.text('Escala detectada: 1.0 – 7.0'), findsOneWidget);
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'GUARDAR').last);
    await tester.pumpAndSettle();
    expect(patchedScores['grade-pending'], 45);
    expect(find.text('4.5'), findsOneWidget);

    (grades[1]['grade'] as Map<String, dynamic>)['score'] = 64;
    await tester.tap(find.byKey(const ValueKey('refresh-unit-grades-unit-1')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('6.4'), findsOneWidget);
    expect((await repository.getGradeIdsForUnit('unit-1')).toSet(), {
      'grade-pending',
      'grade-graded',
    });
    expect(tester.takeException(), isNull);
  });
}

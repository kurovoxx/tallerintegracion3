import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/courses_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/courses_screen.dart';

/// Alta de curso eligiendo un ramo de la malla: búsqueda, ramos aprobados
/// ocultos y alerta por prerrequisitos sin aprobar.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CoursesService.instance.reset();
  });
  tearDown(() {
    SessionManager.clear();
    CoursesService.instance.reset();
  });

  Map<String, dynamic> subject(
    String id,
    String name,
    String code,
    int semester,
    String status,
  ) => {
    'id': id,
    'curriculum_id': 'm1',
    'name': name,
    'code': code,
    'semester': semester,
    'credits': 5,
    'status': status,
  };

  http.Response ok(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  Future<({AcademicApi api, List<String> patched})> backend({
    int extra = 0,
  }) async {
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    final subjects = [
      subject('a1', 'Programación I', 'INFO1001', 1, 'approved'),
      // Copia del mismo ramo ya aprobado: no se ofrece de nuevo.
      subject('a2', 'Programación I', 'INFO1001', 2, 'pending'),
      subject('c1', 'Cálculo I', 'MAT1002', 1, 'pending'),
      subject('b1', 'Programación II', 'INFO1002', 2, 'pending'),
      subject('d1', 'Física General', 'FIS1000', 3, 'pending'),
      for (var i = 1; i <= extra; i++)
        subject('e$i', 'Electivo $i', 'ELE10$i', 4, 'pending'),
    ];
    final links = [
      {
        'id': 'p1',
        'subject_id': 'b1',
        'required_subject_id': 'c1',
        'required_subject_name': 'Cálculo I',
        'required_subject_code': 'MAT1002',
        'required_subject_status': 'pending',
      },
      {
        'id': 'p2',
        'subject_id': 'b1',
        'required_subject_id': 'a1',
        'required_subject_name': 'Programación I',
        'required_subject_code': 'INFO1001',
        'required_subject_status': 'approved',
      },
    ];
    final patched = <String>[];
    final api = AcademicApi(
      baseUrl: 'http://acad',
      client: MockClient((request) async {
        final path = request.url.path;
        if (request.method == 'GET' && path == '/curricula') {
          return ok({
            'items': [
              {'id': 'm1', 'name': 'Malla', 'semester_count': 8},
            ],
          });
        }
        if (request.method == 'GET' && path == '/curricula/m1/subjects') {
          return ok({'items': subjects});
        }
        if (request.method == 'GET' && path == '/curricula/m1/prerequisites') {
          return ok({'items': links});
        }
        if (request.method == 'GET' && path.endsWith('/schedules')) {
          return ok({'items': []});
        }
        if (request.method == 'PATCH' && path.startsWith('/subjects/')) {
          final id = request.url.pathSegments.last;
          patched.add(id);
          final s = subjects.firstWhere((s) => s['id'] == id);
          s.addAll(
            Map<String, dynamic>.from(jsonDecode(request.body) as Map)
              ..removeWhere((k, _) => !s.containsKey(k)),
          );
          return ok(s);
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(api.dispose);
    return (api: api, patched: patched);
  }

  Future<void> openAddDialog(WidgetTester tester, AcademicApi api) async {
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: CoursesScreen(api: api)));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AGREGAR CURSO').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('curriculum-subject-search')), findsOne);
  }

  Finder option(String id) => find.byKey(ValueKey('curriculum-subject-$id'));

  testWidgets('no ofrece ramos ya aprobados y permite buscar', (tester) async {
    final b = await backend();
    await openAddDialog(tester, b.api);

    expect(option('a1'), findsNothing);
    expect(option('a2'), findsNothing);
    expect(option('c1'), findsOneWidget);
    expect(option('b1'), findsOneWidget);
    expect(option('d1'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('curriculum-subject-search')),
      'fis',
    );
    await tester.pumpAndSettle();
    expect(option('d1'), findsOneWidget);
    expect(option('c1'), findsNothing);
    expect(option('b1'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('curriculum-subject-search')),
      'info1002',
    );
    await tester.pumpAndSettle();
    expect(option('b1'), findsOneWidget);
    expect(option('d1'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('curriculum-subject-search')),
      'zzz',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Ningún ramo coincide'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('alerta al inscribir un ramo con requisitos sin aprobar', (
    tester,
  ) async {
    final b = await backend();
    await openAddDialog(tester, b.api);

    await tester.tap(option('b1'));
    await tester.pumpAndSettle();

    // Aviso en el formulario: solo falta Cálculo I (Programación I ya está
    // aprobado).
    final warning = find.byKey(const ValueKey('missing-prerequisites-warning'));
    expect(warning, findsOneWidget);
    expect(
      find.descendant(of: warning, matching: find.textContaining('Cálculo I')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: warning,
        matching: find.textContaining('Programación I'),
      ),
      findsNothing,
    );

    // Al confirmar pide aceptar el riesgo; cancelar no inscribe nada.
    final submit = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(NeobrutalistButton, 'AGREGAR CURSO'),
    );
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text('REQUISITOS PENDIENTES'), findsOneWidget);
    await tester.tap(find.text('CANCELAR').last);
    await tester.pumpAndSettle();
    expect(find.text('REQUISITOS PENDIENTES'), findsNothing);
    expect(b.patched, isEmpty);

    // "Agregar igual" sí lo inscribe.
    await tester.tap(submit);
    await tester.pumpAndSettle();
    await tester.tap(find.text('AGREGAR IGUAL'));
    await tester.pumpAndSettle();
    expect(b.patched, contains('b1'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('sin requisitos pendientes no muestra alerta', (tester) async {
    final b = await backend();
    await openAddDialog(tester, b.api);

    await tester.tap(option('d1'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('missing-prerequisites-warning')),
      findsNothing,
    );

    final submit = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(NeobrutalistButton, 'AGREGAR CURSO'),
    );
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.text('REQUISITOS PENDIENTES'), findsNothing);
    expect(b.patched, contains('d1'));
  });

  testWidgets('pagina los ramos de 4 en 4', (tester) async {
    // 3 ramos base elegibles + 7 electivos = 10 ramos -> 3 páginas.
    final b = await backend(extra: 7);
    await openAddDialog(tester, b.api);

    Finder anyOption() => find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith(
            'curriculum-subject-',
          ) &&
          !const {
            'curriculum-subject-search',
            'curriculum-subject-picker',
            'curriculum-subject-prev',
            'curriculum-subject-next',
          }.contains((w.key! as ValueKey<String>).value) &&
          !(w.key! as ValueKey<String>).value.startsWith(
            'curriculum-subject-page-',
          ),
    );

    expect(anyOption(), findsNWidgets(4));
    expect(find.text('Página 1 de 3 · 10 ramos'), findsOneWidget);
    expect(option('c1'), findsOneWidget); // semestre 1 va primero

    await tester.tap(find.byKey(const ValueKey('curriculum-subject-next')));
    await tester.pumpAndSettle();
    expect(find.text('Página 2 de 3 · 10 ramos'), findsOneWidget);
    expect(anyOption(), findsNWidgets(4));
    expect(option('c1'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('curriculum-subject-page-3')));
    await tester.pumpAndSettle();
    expect(find.text('Página 3 de 3 · 10 ramos'), findsOneWidget);
    expect(anyOption(), findsNWidgets(2));

    // "Siguiente" en la última página no avanza.
    await tester.tap(find.byKey(const ValueKey('curriculum-subject-next')));
    await tester.pumpAndSettle();
    expect(find.text('Página 3 de 3 · 10 ramos'), findsOneWidget);

    // Buscar vuelve a la primera página y oculta el paginador si cabe.
    await tester.enterText(
      find.byKey(const ValueKey('curriculum-subject-search')),
      'electivo',
    );
    await tester.pumpAndSettle();
    expect(find.text('Página 1 de 2 · 7 ramos'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('curriculum-subject-search')),
      'electivo 7',
    );
    await tester.pumpAndSettle();
    expect(anyOption(), findsOneWidget);
    expect(find.byKey(const ValueKey('curriculum-subject-next')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

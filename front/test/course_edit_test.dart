import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/courses_service.dart';
import 'package:taller_integracion_front/features/academic/courses_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CoursesService.instance.reset();
  });

  tearDown(() {
    CoursesService.instance.reset();
  });

  Future<void> pumpCourses(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: CoursesScreen()));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> openCourseDetail(WidgetTester tester) async {
    await tester.tap(find.text('CÁLCULO III').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Finder dialogFields() {
    return find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
  }

  testWidgets('Editar curso abre el formulario precargado', (tester) async {
    await pumpCourses(tester);
    await openCourseDetail(tester);

    expect(find.text('EDITAR CURSO'), findsOneWidget);
    await tester.tap(find.text('EDITAR CURSO'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('GUARDAR CAMBIOS'), findsOneWidget);
    final fields = dialogFields();
    expect(fields, findsNWidgets(4));
    expect(
      tester.widget<TextField>(fields.at(0)).controller!.text,
      'Cálculo III',
    );
    expect(tester.widget<TextField>(fields.at(1)).controller!.text, 'INF-1111');
    expect(tester.widget<TextField>(fields.at(2)).controller!.text, '5');
    expect(tester.widget<TextField>(fields.at(3)).controller!.text, 'Prof. 1');
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Lun / Mié · 10:00–11:30'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('SALA CJP11-204'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('la tarjeta del listado muestra contenido y notas', (
    tester,
  ) async {
    await pumpCourses(tester);

    expect(find.text('CONTENIDO'), findsWidgets);
    expect(find.text('NOTAS'), findsWidgets);
  });

  testWidgets('la tarjeta oculta contenido si el curso no tiene unidades', (
    tester,
  ) async {
    for (final course in List.of(CoursesService.instance.courses)) {
      CoursesService.instance.removeCourse(course['id'] as String);
    }
    CoursesService.instance.addCourse({
      'id': 'sin-unidades',
      'code': 'TST-100',
      'name': 'Sin unidades',
      'credits': 4,
      'status': 'in_progress',
      'professor': 'Por asignar',
      'schedule': 'Por definir',
      'room': 'Por asignar',
      'requisite': 'REQ: —',
      'requisite_alert': false,
      'semester': 'Semestre 6',
      'grades': [
        {'weight': 0.3, 'score': 50},
      ],
    });

    await pumpCourses(tester);

    expect(find.text('CONTENIDO'), findsNothing);
    expect(find.text('NOTAS'), findsOneWidget);
  });

  testWidgets('muestra avance de contenido y de notas por separado', (
    tester,
  ) async {
    await pumpCourses(tester);
    await openCourseDetail(tester);

    expect(find.text('AVANCE DEL CURSO'), findsNothing);
    expect(find.text('AVANCE DE CONTENIDO'), findsOneWidget);
    expect(find.text('AVANCE DE NOTAS'), findsOneWidget);
    expect(find.text('1 de 3 unidades completadas'), findsOneWidget);
  });

  testWidgets('Eliminar curso pide confirmación y lo quita del store', (
    tester,
  ) async {
    await pumpCourses(tester);
    await openCourseDetail(tester);

    final delete = find.text('ELIMINAR CURSO');
    await tester.ensureVisible(delete);
    await tester.pumpAndSettle();
    await tester.tap(delete);
    await tester.pumpAndSettle();

    expect(
      find.text(
        '¿Estás seguro de que quieres eliminar este curso? También será '
        'eliminado de tu malla.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('ELIMINAR'));
    await tester.pumpAndSettle();

    expect(find.text('CÁLCULO III'), findsNothing);
    expect(
      CoursesService.instance.courses.any((c) => c['id'] == 'calc-3'),
      isFalse,
    );
  });

  testWidgets('Cancelar el borrado conserva el curso', (tester) async {
    await pumpCourses(tester);
    await openCourseDetail(tester);

    final delete = find.text('ELIMINAR CURSO');
    await tester.ensureVisible(delete);
    await tester.pumpAndSettle();
    await tester.tap(delete);
    await tester.pumpAndSettle();

    await tester.tap(find.text('CANCELAR'));
    await tester.pumpAndSettle();

    expect(find.text('CÁLCULO III'), findsOneWidget);
    expect(
      CoursesService.instance.courses.any((c) => c['id'] == 'calc-3'),
      isTrue,
    );
  });

  testWidgets('Editar curso guarda cambios y refresca el detalle', (
    tester,
  ) async {
    await pumpCourses(tester);
    await openCourseDetail(tester);

    await tester.tap(find.text('EDITAR CURSO'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final fields = dialogFields();
    await tester.enterText(fields.at(0), 'Cálculo IV');
    await tester.enterText(fields.at(3), 'Prof. Nuevo');
    await tester.tap(find.text('GUARDAR CAMBIOS'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('CÁLCULO IV'), findsOneWidget);
    expect(find.text('Prof. Nuevo'), findsOneWidget);
    expect(CoursesService.instance.courses.first['name'], 'Cálculo IV');
  });
}

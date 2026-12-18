import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/workspace/sprint_sheet_screen.dart';

void main() {
  Future<void> pumpSprint(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SprintSheetScreen()));
    await tester.pumpAndSettle();
  }

  testWidgets('renderiza la planilla tecnica retro con doble scroll', (
    tester,
  ) async {
    await pumpSprint(tester, const Size(1280, 900));

    expect(find.text('HOJA DE SPRINT'), findsOneWidget);
    expect(find.text('TAREA'), findsOneWidget);
    expect(find.text('EN PROCESO'), findsWidgets);
    expect(find.text('ALTA'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tocar una tarea abre el detalle con el título completo', (
    tester,
  ) async {
    await pumpSprint(tester, const Size(1280, 900));

    await tester.tap(find.text('Investigar derivadas parciales'));
    await tester.pumpAndSettle();

    expect(find.textContaining('DETALLE DE TAREA'), findsOneWidget);
    // Título completo en el modal además de la fila.
    expect(find.text('Investigar derivadas parciales'), findsNWidgets(2));
    final dialog = find.byType(NeobrutalistDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('HORAS RESTANTES')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('HORAS USADAS')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('telefono angosto renderiza la planilla sin desbordes', (
    tester,
  ) async {
    await pumpSprint(tester, const Size(320, 800));

    expect(find.text('HOJA DE SPRINT'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

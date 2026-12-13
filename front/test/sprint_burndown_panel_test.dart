import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/workspace/sprint_burndown_math.dart';
import 'package:taller_integracion_front/features/workspace/sprint_burndown_widgets.dart';

MemberHours _m(
  String name, {
  double assigned = 5,
  double pending = 0,
  double exceeded = 0,
}) => MemberHours(
  key: name,
  name: name,
  assigned: assigned,
  registered: assigned - pending + exceeded,
  counted: assigned - pending,
  pending: pending,
  exceeded: exceeded,
);

Widget _host(Widget child, {double width = 700}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Center(
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

void main() {
  testWidgets('sin avisos: no se muestra nada', (tester) async {
    await tester.pumpWidget(_host(const BurndownHoursPanel(members: [])));
    expect(find.byKey(const ValueKey('burndown-hours-summary')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('todo al día: solo el resumen, sin secciones', (tester) async {
    await tester.pumpWidget(
      _host(BurndownHoursPanel(members: [_m('Ana'), _m('Beto')])),
    );
    expect(find.text('Sin horas pendientes ni excedidas.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('burndown-pending-section')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('burndown-exceeded-section')),
      findsNothing,
    );
  });

  testWidgets('un único aviso pendiente, atribuido al responsable', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(BurndownHoursPanel(members: [_m('Ana', pending: 2)])),
    );
    expect(find.text('HORAS PENDIENTES (1)'), findsOneWidget);
    expect(find.text('Ana'), findsOneWidget);
    expect(find.text('2h pendientes de 5h asignadas'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('burndown-exceeded-section')),
      findsNothing,
    );
    expect(
      find.text(
        'Pendientes: 2h (1 responsable)  •  Excedidas: 0h (0 responsables)',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'excedidas: redacción por responsable sin culpar a quien registró',
    (tester) async {
      await tester.pumpWidget(
        _host(BurndownHoursPanel(members: [_m('Ana', exceeded: 2)])),
      );
      expect(find.text('HORAS EXCEDIDAS (1)'), findsOneWidget);
      expect(find.text('Tareas de Ana'), findsOneWidget);
      expect(
        find.text(
          '2h excedidas; este tiempo adicional no se contabiliza en el progreso',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('registró'), findsNothing);
    },
  );

  testWidgets('secciones independientes: un miembro puede estar en ambas', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        BurndownHoursPanel(
          members: [
            _m('Ana', pending: 3, exceeded: 2, assigned: 9),
            _m('Beto', pending: 2),
          ],
        ),
      ),
    );
    expect(find.text('HORAS PENDIENTES (2)'), findsOneWidget);
    expect(find.text('HORAS EXCEDIDAS (1)'), findsOneWidget);
    expect(find.text('Tareas de Ana'), findsOneWidget);
  });

  testWidgets('muchos avisos: altura máxima, scrollbar y sin desbordes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final members = [
      for (var i = 0; i < 100; i++)
        _m('Miembro ${i.toString().padLeft(3, '0')}', pending: 1, exceeded: 1),
    ];
    await tester.pumpWidget(_host(BurndownHoursPanel(members: members)));
    final pending = find.byKey(const ValueKey('burndown-pending-list'));
    final exceeded = find.byKey(const ValueKey('burndown-exceeded-list'));
    expect(tester.getSize(pending).height, lessThanOrEqualTo(150));
    expect(tester.getSize(exceeded).height, lessThanOrEqualTo(150));
    expect(find.byType(Scrollbar), findsNWidgets(2));
    // La lista es perezosa: no construye los 100 avisos a la vez.
    expect(find.textContaining('Miembro 099'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Miembro 099'),
      300,
      scrollable: find.descendant(
        of: pending,
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.text('Miembro 099'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ventana estrecha y nombre muy largo: sin desbordes', (
    tester,
  ) async {
    const long =
        'Nombre Apellido Segundo Apellido Tercer Nombre Extremadamente Largo '
        'Que No Cabe En Una Sola Linea De Un Telefono';
    await tester.pumpWidget(
      _host(
        width: 280,
        BurndownHoursPanel(
          members: [_m(long, pending: 2.5, exceeded: 1.25, assigned: 8)],
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text(long), findsOneWidget);
    expect(find.text('Tareas de $long'), findsOneWidget);
  });

  testWidgets('el gráfico completo incluye el panel y mantiene el banner', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        buildBurndownChartForTest(
          dayLabels: const ['1/10', '2/10', '3/10'],
          cumulativeUsed: const [2, 4, 4],
          remainingByDay: const [3, 1, 1],
          totalEstimate: 5,
          totalUsed: 4,
          totalRemaining: 1,
          members: [_m('Ana', pending: 1)],
        ),
        width: 320,
      ),
    );
    expect(
      find.textContaining('Atrasado').evaluate().isNotEmpty ||
          find.textContaining('Adelantado').evaluate().isNotEmpty ||
          find.textContaining('Al ritmo').evaluate().isNotEmpty,
      isTrue,
    );
    expect(find.text('HORAS PENDIENTES (1)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

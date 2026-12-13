import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/workspace/sprint_burndown_math.dart';
import 'package:taller_integracion_front/features/workspace/sprint_burndown_widgets.dart';

Widget _host(Widget child, {double width = 800}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Center(
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

List<double> _rem(List<double> cum, double total) => [
  for (final c in cum) (total - c).clamp(0.0, total),
];

void main() {
  group('computeBurndownStatus', () {
    test('sin horas imputadas -> noData', () {
      final s = computeBurndownStatus(
        cumulativeUsed: const [0, 0, 0, 0, 0],
        totalEstimate: 20,
        remainingByDay: _rem(const [0, 0, 0, 0, 0], 20),
        dayCount: 5,
      );
      expect(s.pace, BurndownPace.noData);
      expect(s.dayIndex, -1);
    });

    test('estimación 0 -> noData aunque haya horas', () {
      final s = computeBurndownStatus(
        cumulativeUsed: const [2, 2],
        totalEstimate: 0,
        remainingByDay: _rem(const [2, 2], 0),
        dayCount: 2,
      );
      expect(s.pace, BurndownPace.noData);
    });

    test('adelantado: queda menos que lo ideal', () {
      // 20h, 5 días: al final del día 2 (índice 1) lo ideal es 12h. Real: 10h.
      final s = computeBurndownStatus(
        cumulativeUsed: const [5, 10, 10, 10, 10],
        totalEstimate: 20,
        remainingByDay: _rem(const [5, 10, 10, 10, 10], 20),
        dayCount: 5,
      );
      expect(s.dayIndex, 1);
      expect(s.remaining, 10);
      expect(s.ideal, 12);
      expect(s.pace, BurndownPace.ahead);
      expect(s.delta, -2);
    });

    test('atrasado: queda más que lo ideal', () {
      // Final del día 3 (índice 2): ideal 8h; real 20-2 = 18h.
      final s = computeBurndownStatus(
        cumulativeUsed: const [0, 0, 2, 2, 2],
        totalEstimate: 20,
        remainingByDay: _rem(const [0, 0, 2, 2, 2], 20),
        dayCount: 5,
      );
      expect(s.dayIndex, 2);
      expect(s.pace, BurndownPace.behind);
      expect(s.message, contains('Atrasado'));
    });

    test('al ritmo ideal dentro de la tolerancia', () {
      // Final del día 2 (índice 1): ideal 12h; real 20-8 = 12h.
      final s = computeBurndownStatus(
        cumulativeUsed: const [0, 8],
        remainingByDay: _rem(const [0, 8], 20),
        totalEstimate: 20,
        dayCount: 5,
      );
      expect(s.ideal, 12);
      expect(s.remaining, 12);
      expect(s.pace, BurndownPace.onTrack);
    });

    test('horas sobre la estimación no dejan restante negativo', () {
      final s = computeBurndownStatus(
        cumulativeUsed: const [30],
        totalEstimate: 20,
        remainingByDay: _rem(const [30], 20),
        dayCount: 1,
      );
      expect(s.remaining, 0);
      expect(s.ideal, 0);
    });
  });

  group('burndownRemainingByDay', () {
    test('suma el restante por tarea con mínimo 0 por tarea', () {
      // A: est 10, usa 12 (excede). B: est 5, usa 1. Restante = 0 + 4 = 4,
      // no (15 - 13) = 2: el exceso de A no reduce lo que falta de B.
      final r = burndownRemainingByDay(
        estimates: [10, 5],
        dailyHours: [
          [12.0, 0.0],
          [1.0, 0.0],
        ],
        dayCount: 2,
      );
      expect(r, [4.0, 4.0]);
    });

    test('acumula día a día y coincide con la suma de restantes finales', () {
      final r = burndownRemainingByDay(
        estimates: [8, 4],
        dailyHours: [
          [2.0, 3.0, 1.0],
          [1.0, 0.0, 5.0],
        ],
        dayCount: 3,
      );
      // A: 6, 3, 2   B: 3, 3, 0  -> 9, 6, 2
      expect(r, [9.0, 6.0, 2.0]);
    });

    test('sin tareas o sin días', () {
      expect(
        burndownRemainingByDay(estimates: [], dailyHours: [], dayCount: 3),
        [0.0, 0.0, 0.0],
      );
      expect(
        burndownRemainingByDay(estimates: [5], dailyHours: [[]], dayCount: 0),
        isEmpty,
      );
    });

    test('el banner usa el restante por tarea', () {
      final s = computeBurndownStatus(
        cumulativeUsed: const [13, 13],
        remainingByDay: [4.0, 4.0],
        totalEstimate: 15,
        dayCount: 2,
      );
      expect(s.remaining, 4);
    });
  });

  group('línea ideal', () {
    List<double> ideal(double total, int days) => [
      for (var k = 0; k <= days; k++) burndownIdealRemaining(total, days, k),
    ];

    test('5 h en 5 días: 5, 4, 3, 2, 1, 0 (1 h por día)', () {
      expect(ideal(5, 5), [5, 4, 3, 2, 1, 0]);
      expect(burndownRecommendedPerDay(5, 5), 1.0);
    });

    test('1 día: parte en el total y termina en 0 ese día', () {
      expect(ideal(8, 1), [8, 0]);
      expect(burndownRecommendedPerDay(8, 1), 8.0);
    });

    test('otras duraciones: 10 h en 4 días y 7 h en 3 días', () {
      expect(ideal(10, 4), [10, 7.5, 5, 2.5, 0]);
      final seven = ideal(7, 3);
      expect(seven.first, 7);
      expect(seven[1], closeTo(14 / 3, 1e-9));
      expect(seven.last, 0);
      // Pasos iguales: total / días.
      expect(seven[0] - seven[1], closeTo(7 / 3, 1e-9));
      expect(seven[2] - seven[3], closeTo(7 / 3, 1e-9));
    });

    test('sin días o sin horas estimadas', () {
      expect(burndownRecommendedPerDay(5, 0), isNull);
      expect(burndownIdealRemaining(5, 0, 0), 5);
      expect(ideal(0, 5), [0, 0, 0, 0, 0, 0]);
      expect(burndownRecommendedPerDay(0, 5), 0.0);
    });

    test('posición fuera de rango se acota', () {
      expect(burndownIdealRemaining(5, 5, 9), 0);
      expect(burndownIdealRemaining(5, 5, -1), 5);
    });

    test('el banner compara con el final del día (no con el intervalo)', () {
      // 5 h en 5 días, 1 h el primer día: remaining 4 == ideal 4.
      final s = computeBurndownStatus(
        cumulativeUsed: const [1, 1, 1, 1, 1],
        remainingByDay: const [4, 4, 4, 4, 4],
        totalEstimate: 5,
        dayCount: 5,
      );
      expect(s.dayIndex, 0);
      expect(s.ideal, 4);
      expect(s.pace, BurndownPace.onTrack);
    });
  });

  test('formatBurndownHours', () {
    expect(formatBurndownHours(12), '12h');
    expect(formatBurndownHours(12.5), '12.5h');
    expect(formatBurndownHours(0), '0h');
    expect(formatBurndownHours(7.04), '7.04h');
    expect(formatBurndownHours(3.333), '3.33h');
  });

  group('gráfico', () {
    testWidgets('explica qué muestra y cómo leerlo', (tester) async {
      await tester.pumpWidget(
        _host(
          buildBurndownChartForTest(
            dayLabels: const ['29/09', '30/09', '01/10', '02/10', '03/10'],
            cumulativeUsed: const [1, 2, 2, 2, 2],
            totalEstimate: 20,
            totalUsed: 2,
            totalRemaining: 18,
          ),
        ),
      );
      expect(find.text('BURNDOWN • HORAS QUE FALTAN POR DÍA'), findsOneWidget);
      expect(find.textContaining('REAL:'), findsOneWidget);
      expect(find.textContaining('IDEAL:'), findsOneWidget);
      expect(find.textContaining('Cómo leerlo'), findsOneWidget);
      expect(find.text('HORAS RECOMENDADAS POR DÍA'), findsOneWidget);
      expect(find.text('4.0 h/día'), findsOneWidget);
      expect(
        find.text('20 horas estimadas ÷ 5 días de sprint'),
        findsOneWidget,
      );
      expect(find.textContaining('Atrasado'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('sin horas muestra mensaje y no falla', (tester) async {
      await tester.pumpWidget(
        _host(
          buildBurndownChartForTest(
            dayLabels: const ['a', 'b'],
            cumulativeUsed: const [0, 0],
            totalEstimate: 0,
          ),
        ),
      );
      expect(find.textContaining('Aún no hay horas imputadas'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('muchos días y ancho estrecho sin desbordes', (tester) async {
      final labels = [for (var i = 1; i <= 20; i++) '$i/10'];
      await tester.pumpWidget(
        _host(
          width: 320,
          buildBurndownChartForTest(
            dayLabels: labels,
            cumulativeUsed: [for (var i = 1; i <= 20; i++) i * 1.0],
            totalEstimate: 40,
            totalUsed: 20,
            totalRemaining: 20,
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('sin días muestra guion y no falla', (tester) async {
      await tester.pumpWidget(
        _host(
          buildBurndownChartForTest(
            dayLabels: const [],
            cumulativeUsed: const [],
            totalEstimate: 6,
          ),
        ),
      );
      expect(find.text('—'), findsOneWidget);
      expect(find.text('El sprint no tiene días'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('1 día usa singular', (tester) async {
      await tester.pumpWidget(
        _host(
          buildBurndownChartForTest(
            dayLabels: const ['1/10'],
            cumulativeUsed: const [0],
            totalEstimate: 1,
          ),
        ),
      );
      expect(find.text('1.0 h/día'), findsOneWidget);
      expect(find.text('1 hora estimada ÷ 1 día de sprint'), findsOneWidget);
    });

    testWidgets('un solo día no falla', (tester) async {
      await tester.pumpWidget(
        _host(
          buildBurndownChartForTest(
            dayLabels: const ['1/10'],
            cumulativeUsed: const [3],
            totalEstimate: 10,
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });
}

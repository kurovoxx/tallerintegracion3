import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/workspace/sprint_burndown_math.dart';

/// Horas diarias iguales durante [days] días para una sola tarea.
List<double> _remaining(double estimate, List<double> daily) =>
    burndownRemainingByDay(
      estimates: [estimate],
      dailyHours: [daily],
      dayCount: daily.length,
    );

BurndownTaskInput _task(String key, double est, double used, {String? name}) =>
    BurndownTaskInput(
      memberKey: key,
      memberName: name ?? key,
      estimate: est,
      registered: used,
    );

void main() {
  group('horas recomendadas e ideal', () {
    test('5 h en 5 días', () {
      expect(burndownRecommendedPerDay(5, 5), 1.0);
      expect(
        [for (var k = 0; k <= 5; k++) burndownIdealRemaining(5, 5, k)],
        [5, 4, 3, 2, 1, 0],
      );
    });

    test('17 h en 5 días: 3,4 h/día y la ideal baja de a 3,4', () {
      expect(burndownRecommendedPerDay(17, 5), 3.4);
      expect(
        [for (var k = 0; k <= 5; k++) burndownIdealRemaining(17, 5, k)],
        [17, 13.6, 10.2, 6.8, 3.4, 0],
      );
    });

    test('10 h en 4 días', () {
      expect(burndownRecommendedPerDay(10, 4), 2.5);
      expect(
        [for (var k = 0; k <= 4; k++) burndownIdealRemaining(10, 4, k)],
        [10, 7.5, 5, 2.5, 0],
      );
    });

    test('valores decimales', () {
      expect(burndownRecommendedPerDay(7.5, 3), 2.5);
      expect(burndownRecommendedPerDay(0.3, 3), 0.1);
      final r = [
        for (var k = 0; k <= 3; k++) burndownIdealRemaining(10.1, 3, k),
      ];
      expect(r.first, 10.1);
      expect(r.last, 0);
      expect(r[1], closeTo(6.73, 0.005));
    });

    test('sin días o sin horas', () {
      expect(burndownRecommendedPerDay(5, 0), isNull);
      expect(burndownRecommendedPerDay(0, 5), 0.0);
      expect(burndownIdealRemaining(5, 0, 0), 5);
    });
  });

  group('registrar exactamente el ritmo recomendado termina en 0 h', () {
    test('17 h en 5 días a 3,4 h/día: sin errores de redondeo', () {
      final r = _remaining(17, List.filled(5, 3.4));
      expect(r, [13.6, 10.2, 6.8, 3.4, 0.0]);
      // Coincide con la línea ideal al final de cada día.
      for (var i = 0; i < 5; i++) {
        expect(r[i], burndownIdealRemaining(17, 5, i + 1));
      }
    });

    test('5 h en 5 días y 10 h en 4 días', () {
      expect(_remaining(5, List.filled(5, 1.0)).last, 0.0);
      expect(_remaining(10, List.filled(4, 2.5)).last, 0.0);
    });

    test('decimales sin ruido de coma flotante (0,1 + 0,2 = 0,3)', () {
      final r = _remaining(0.1 + 0.2, [0.3]);
      expect(r, [0.0]);
      expect(_remaining(0.3, [0.1, 0.1, 0.1]).last, 0.0);
    });

    test('el último día queda exactamente en 0 con el ritmo recomendado', () {
      final perDay = burndownRecommendedPerDay(17, 5)!;
      expect(_remaining(17, List.filled(5, perDay)).last, 0.0);
    });

    test('ligeramente por debajo del ritmo: queda un remanente', () {
      final r = _remaining(17, List.filled(5, 3.3)); // 16,5 h
      expect(r.last, 0.5);
      final s = computeBurndownStatus(
        cumulativeUsed: const [3.3, 6.6, 9.9],
        remainingByDay: r,
        totalEstimate: 17,
        dayCount: 5,
      );
      expect(s.dayIndex, 2);
      expect(s.pace, BurndownPace.behind); // 7,1 h vs 6,8 h ideal
    });

    test('ligeramente por encima del ritmo: termina antes y sin negativos', () {
      final r = _remaining(17, List.filled(5, 3.5)); // 17,5 h
      expect(r.last, 0.0);
      expect(r[3], 3.0); // 17 - 14: ya por debajo de los 3,4 ideales
      final s = computeBurndownStatus(
        cumulativeUsed: const [3.5, 7.0, 10.5],
        remainingByDay: r,
        totalEstimate: 17,
        dayCount: 5,
      );
      expect(s.pace, BurndownPace.ahead); // 6,5 h vs 6,8 h ideal
    });

    test('burndownLastLoggedDay ignora ruido y detecta el último día', () {
      expect(burndownLastLoggedDay([0, 0, 0], 3), -1);
      expect(burndownLastLoggedDay([3.4, 6.8, 6.8, 6.8], 4), 1);
    });
  });

  group('horas excedidas', () {
    test('un miembro registra más de lo asignado: se detecta el excedente', () {
      final m = computeMemberHours([_task('a', 5, 7)]).single;
      expect(m.assigned, 5);
      expect(m.registered, 7);
      expect(m.exceeded, 2);
      expect(m.pending, 0);
      expect(m.hasExceeded, isTrue);
      expect(m.hasPending, isFalse);
    });

    test('el excedente no se suma al progreso (máximo lo asignado)', () {
      final m = computeMemberHours([_task('a', 5, 7)]).single;
      expect(m.counted, 5);
      // En el gráfico: la tarea no baja de 0 ni resta a otras.
      expect(
        burndownRemainingByDay(
          estimates: [5, 4],
          dailyHours: [
            [7.0],
            [1.0],
          ],
          dayCount: 1,
        ),
        [3.0],
      );
    });

    test('el excedente de un miembro no compensa lo pendiente de otro', () {
      final ms = computeMemberHours([
        _task('a', 5, 7),
        _task('b', 8, 6),
        _task('c', 4, 4),
      ]);
      final a = ms.firstWhere((m) => m.key == 'a');
      final b = ms.firstWhere((m) => m.key == 'b');
      final c = ms.firstWhere((m) => m.key == 'c');
      expect(a.exceeded, 2);
      expect(b.pending, 2);
      expect(b.exceeded, 0);
      expect(c.hasPending || c.hasExceeded, isFalse);
      final s = summarizeMemberHours(ms);
      expect(s.pending, 2); // no se reduce por las 2 h excedidas de A
      expect(s.exceeded, 2);
      expect(s.membersPending, 1);
      expect(s.membersExceeded, 1);
      // Progreso del grupo: 5 + 6 + 4, no 7 + 6 + 4.
      expect(ms.fold<double>(0, (acc, m) => acc + m.counted), 15);
    });

    test('dentro de un mismo miembro, una tarea no compensa a la otra', () {
      final m = computeMemberHours([
        _task('a', 5, 7, name: 'Ana'),
        _task('a', 4, 1, name: 'Ana'),
      ]).single;
      expect(m.assigned, 9);
      expect(m.registered, 8);
      expect(m.exceeded, 2);
      expect(m.pending, 3);
      expect(m.counted, 6);
    });

    test('tarea sin estimación con horas: todo es excedente', () {
      final m = computeMemberHours([_task('a', 0, 2.5)]).single;
      expect(m.exceeded, 2.5);
      expect(m.counted, 0);
    });
  });

  group('horas pendientes', () {
    test('miembros con distintas cantidades asignadas y registradas', () {
      final ms = computeMemberHours([
        _task('a', 5, 3),
        _task('b', 8, 8),
        _task('c', 4, 1),
      ]);
      Map<String, double> pend() => {for (final m in ms) m.key: m.pending};
      expect(pend(), {'a': 2.0, 'b': 0.0, 'c': 3.0});
      expect(ms.firstWhere((m) => m.key == 'b').hasPending, isFalse);
      final s = summarizeMemberHours(ms);
      expect(s.pending, 5);
      expect(s.membersPending, 2);
      expect(s.exceeded, 0);
      expect(s.isClear, isFalse);
    });

    test('nadie registró horas: todo lo asignado está pendiente', () {
      final s = summarizeMemberHours(
        computeMemberHours([_task('a', 5, 0), _task('b', 2.5, 0)]),
      );
      expect(s.pending, 7.5);
      expect(s.membersPending, 2);
    });

    test('grupo con excedidos y con pendientes a la vez', () {
      final ms = computeMemberHours([
        _task('a', 5, 9), // +4
        _task('b', 6, 2), // -4
        _task('c', 3, 3),
        _task('d', 2, 3.5), // +1,5
      ]);
      final s = summarizeMemberHours(ms);
      expect(s.exceeded, 5.5);
      expect(s.pending, 4);
      expect(s.membersExceeded, 2);
      expect(s.membersPending, 1);
    });

    test('todo al día: resumen vacío', () {
      final s = summarizeMemberHours(
        computeMemberHours([_task('a', 5, 5), _task('b', 1.5, 1.5)]),
      );
      expect(s.isClear, isTrue);
    });

    test('precisión de centésimas: 0,1 + 0,2 contra 0,3', () {
      final m = computeMemberHours([
        _task('a', 0.1, 0.1),
        _task('a', 0.2, 0.2),
      ]).single;
      expect(m.pending, 0.0);
      expect(m.exceeded, 0.0);
      expect(m.assigned, 0.3);
    });

    test(
      'coherente con HORAS RESTANTES: suma de pendientes = restante final',
      () {
        final tasks = [
          (est: 5.0, daily: [3.0, 4.0]), // +2 excedidas
          (est: 4.0, daily: [1.0, 0.0]), // 3 pendientes
          (est: 6.5, daily: [0.0, 2.25]), // 4,25 pendientes
        ];
        final remaining = burndownRemainingByDay(
          estimates: [for (final t in tasks) t.est],
          dailyHours: [for (final t in tasks) t.daily],
          dayCount: 2,
        );
        final members = computeMemberHours([
          for (var i = 0; i < tasks.length; i++)
            _task(
              'm$i',
              tasks[i].est,
              tasks[i].daily.fold<double>(0, (a, b) => a + b),
            ),
        ]);
        final summary = summarizeMemberHours(members);
        expect(summary.pending, 7.25);
        expect(remaining.last, summary.pending);
      },
    );
  });

  group('agrupación por responsable', () {
    test('misma clave se agrupa; mismo nombre con otra clave no', () {
      final ms = computeMemberHours([
        _task('u1', 2, 1, name: 'Ana'),
        _task('u2', 3, 3, name: 'Ana'),
        _task('u1', 1, 0, name: 'Ana'),
      ]);
      expect(ms.length, 2);
      expect(ms.firstWhere((m) => m.key == 'u1').assigned, 3);
    });

    test('orden estable por nombre sin distinguir mayúsculas', () {
      final ms = computeMemberHours([
        _task('3', 1, 0, name: 'zoe'),
        _task('1', 1, 0, name: 'Ana'),
        _task('2', 1, 0, name: 'beto'),
      ]);
      expect([for (final m in ms) m.name], ['Ana', 'beto', 'zoe']);
    });

    test('sin tareas', () {
      expect(computeMemberHours(const []), isEmpty);
      expect(summarizeMemberHours(const []).isClear, isTrue);
    });
  });

  group('formato (solo presentación)', () {
    test('formatBurndownHours', () {
      expect(formatBurndownHours(12), '12h');
      expect(formatBurndownHours(2.5), '2.5h');
      expect(formatBurndownHours(3.33), '3.33h');
      expect(formatBurndownHours(0), '0h');
      expect(formatBurndownHours(100), '100h');
    });

    test('formatHoursPerDay conserva hasta 2 decimales', () {
      expect(formatHoursPerDay(3.4), '3.4');
      expect(formatHoursPerDay(1), '1.0');
      expect(formatHoursPerDay(17 / 6), '2.83');
      expect(formatHoursPerDay(0), '0.0');
    });

    test('el redondeo de pantalla no altera los valores internos', () {
      final perDay = burndownRecommendedPerDay(17, 6)!;
      expect(perDay, closeTo(2.8333, 1e-3));
      expect(burndownIdealRemaining(17, 6, 6), 0);
    });
  });
}

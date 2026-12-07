import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/academic/grade_calculator_screen.dart';
import 'package:taller_integracion_front/features/academic/score_scale_calculator.dart';

void main() {
  const config = ScoreScaleConfig(
    maxScore: 100,
    exigency: 60,
    minGrade: 1.0,
    passGrade: 4.0,
    maxGrade: 7.0,
  );

  group('ScoreScaleConfig', () {
    test('puntaje de aprobación = exigencia * máximo', () {
      expect(config.passScore, 60);
    });

    test('extremos y umbral de aprobación', () {
      expect(config.gradeFor(0), 1.0);
      expect(config.gradeFor(60), 4.0);
      expect(config.gradeFor(100), 7.0);
    });

    test('tramos lineales bajo y sobre la exigencia', () {
      expect(config.gradeFor(30), 2.5); // 1 + 3*30/60
      expect(config.gradeFor(59), 4.0); // 3.95 -> 4.0 (half-up)
      expect(config.gradeFor(58), 3.9); // 3.9
      expect(config.gradeFor(80), 5.5); // 4 + 3*20/40
      expect(config.gradeFor(61), 4.1); // 4.075 -> 4.1
    });

    test('valida rangos', () {
      expect(config.validate(), isNull);
      expect(
        const ScoreScaleConfig(
          maxScore: 100,
          exigency: 100,
          minGrade: 1,
          passGrade: 4,
          maxGrade: 7,
        ).validate(),
        isNotNull,
      );
      expect(
        const ScoreScaleConfig(
          maxScore: 100,
          exigency: 60,
          minGrade: 1,
          passGrade: 7,
          maxGrade: 4,
        ).validate(),
        isNotNull,
      );
    });

    test('tabla incluye 0 y el máximo, con incrementos', () {
      const half = ScoreScaleConfig(
        maxScore: 10,
        exigency: 60,
        minGrade: 1,
        passGrade: 4,
        maxGrade: 7,
        step: 0.5,
      );
      final scores = half.tableScores();
      expect(scores.first, 0);
      expect(scores.last, 10);
      expect(scores.length, 21);

      const odd = ScoreScaleConfig(
        maxScore: 7,
        exigency: 60,
        minGrade: 1,
        passGrade: 4,
        maxGrade: 7,
        step: 2,
      );
      expect(odd.tableScores(), [0, 2, 4, 6, 7]);
    });
  });

  testWidgets('la pantalla cambia a la calculadora por puntaje', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(home: GradeCalculatorScreen(embedded: false)),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('calc-type-score')));
    await tester.pumpAndSettle();

    expect(find.byType(ScoreScaleCalculator), findsOneWidget);
    expect(find.text('60 / 100'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('scale-score')), '80');
    await tester.pump();
    final grade = tester.widget<Text>(
      find.byKey(const ValueKey('scale-result-grade')),
    );
    expect(grade.data, '5.5');
  });
}

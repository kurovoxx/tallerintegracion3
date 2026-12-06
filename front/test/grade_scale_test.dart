// 5_4_2: notas en escala 1.0–7.0 o 10–70 con punto o coma decimal
// (lógica pura: parseo, detección de escala y normalización).

import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/academic/grade_scale.dart';

const _one = GradeScale.oneToSeven;
const _ten = GradeScale.tenToSeventy;

int? _raw(String s) => parseGradeInput(s).raw;
GradeScale? _scaleOf(String s) => parseGradeInput(s).scale;

void main() {
  group('detección de escala', () {
    test('1. primera nota 10 → escala 10–70', () {
      expect(_scaleOf('10'), _ten);
      expect(
        resolveGradeScale(current: null, committed: '10', others: []),
        _ten,
      );
    });
    test('2. primera nota 1.0 → escala 1.0–7.0', () {
      expect(_scaleOf('1.0'), _one);
      expect(
        resolveGradeScale(current: null, committed: '1.0', others: []),
        _one,
      );
    });
    test('3. primera nota 1,0 → escala 1.0–7.0', () {
      expect(_scaleOf('1,0'), _one);
      expect(
        resolveGradeScale(current: null, committed: '1,0', others: []),
        _one,
      );
    });
    test('4. primera nota 70 → escala 10–70', () {
      expect(_scaleOf('70'), _ten);
      expect(
        resolveGradeScale(current: null, committed: '70', others: []),
        _ten,
      );
    });
    test('5. vacío, incompleto o inválido no deciden la escala', () {
      for (final s in ['', '   ', '4,', '4.', '8', 'abc', '1,2,3']) {
        expect(
          resolveGradeScale(current: null, committed: s, others: []),
          isNull,
          reason: s,
        );
      }
      // Confirmar un campo vacío no fija la escala aunque otro tenga nota.
      expect(
        resolveGradeScale(current: null, committed: '', others: ['40']),
        isNull,
      );
    });
    test('la escala ya fijada se mantiene con notas de la otra escala', () {
      expect(
        resolveGradeScale(current: _ten, committed: '1,0', others: ['10']),
        _ten,
      );
      expect(
        resolveGradeScale(current: _one, committed: '40', others: ['1,0']),
        _one,
      );
    });
    test(
      'sin notas válidas la detección se reinicia (salvo fijada a mano)',
      () {
        expect(
          resolveGradeScale(current: _ten, committed: '', others: ['']),
          isNull,
        );
        expect(
          resolveGradeScale(
            current: _ten,
            committed: '',
            others: [],
            pinned: true,
          ),
          _ten,
        );
      },
    );
    test('Fase 17: la única nota válida decide la escala al editarla', () {
      // Se borraron las otras notas: la que queda pasa de "40" a "4.0" y la
      // calculadora adopta 1.0–7.0 sin pasar por un campo vacío.
      expect(
        resolveGradeScale(current: _ten, committed: '4.0', others: ['', '']),
        _one,
      );
      expect(
        resolveGradeScale(current: _one, committed: '40', others: ['']),
        _ten,
      );
      // Con otras notas válidas, la escala vigente se respeta.
      expect(
        resolveGradeScale(current: _ten, committed: '4.0', others: ['50']),
        _ten,
      );
      expect(
        resolveGradeScale(current: _one, committed: '70', others: ['5,5']),
        _one,
      );
      // Elegida a mano: no cambia sola.
      expect(
        resolveGradeScale(
          current: _ten,
          committed: '4.0',
          others: [],
          pinned: true,
        ),
        _ten,
      );
      // La única nota queda a medias: no decide; sin notas, se reinicia.
      expect(
        resolveGradeScale(current: _ten, committed: '4,', others: ['']),
        isNull,
      );
    });
    test('Fase 17: conversiones pedidas en cada escala', () {
      expect(normalizeGradeText('4.0', _ten), '40');
      expect(normalizeGradeText('4,0', _ten), '40');
      expect(normalizeGradeText('5.5', _ten), '55');
      expect(normalizeGradeText('40', _one), '4.0');
      expect(normalizeGradeText('55', _one), '5.5');
      expect(normalizeGradeText('70', _one), '7.0');
    });
    test('entero 1–7 sin decimal es escala 1.0–7.0', () {
      expect(parseGradeInput('4').raw, 40);
      expect(_scaleOf('4'), _one);
    });
  });

  group('normalización', () {
    test('6. 1.0 equivale a 10', () => expect(_raw('1.0'), 10));
    test('7. 1,0 equivale a 10', () => expect(_raw('1,0'), 10));
    test('8. 4.0 equivale a 40', () => expect(_raw('4.0'), 40));
    test('9. 4,5 equivale a 45', () => expect(_raw('4,5'), 45));
    test('10. 7.0 equivale a 70', () => expect(_raw('7.0'), 70));
    test('tabla completa de equivalencias', () {
      for (var t = 10; t <= 70; t += 5) {
        final a = (t / 10).toStringAsFixed(1);
        expect(_raw(a), t, reason: a);
        expect(_raw(a.replaceAll('.', ',')), t, reason: a);
        expect(_raw('$t'), t, reason: '$t');
        expect(parseGradeInput(a).ui, parseGradeInput('$t').ui);
      }
    });
    test('décimas intermedias admitidas (Academic guarda décimas)', () {
      expect(_raw('6,7'), 67);
      expect(_raw('6.7'), 67);
      expect(_raw('63'), 63);
      expect(_raw('6.20'), 62);
      expect(_raw('45,0'), 45);
    });
    test('11. bidireccional según la escala elegida', () {
      expect(normalizeGradeText('40', _one), '4.0');
      expect(normalizeGradeText('4,5', _ten), '45');
      expect(normalizeGradeText('1.0', _ten), '10');
      expect(normalizeGradeText('67', _one), '6.7');
      expect(formatGradeRaw(45, _one), '4.5');
      expect(formatGradeRaw(45, _ten), '45');
      expect(formatGradeValue(5.4, _ten), '54');
      expect(formatGradeValue(5.4, _one), '5.4');
    });
    test('12. sin conversiones dobles (idempotente)', () {
      for (final scale in GradeScale.values) {
        for (final s in ['10', '1,0', '4.5', '45', '70', '7']) {
          final once = normalizeGradeText(s, scale) ?? s;
          expect(normalizeGradeText(once, scale), isNull, reason: '$s $scale');
          expect(_raw(once), _raw(s), reason: '$s $scale');
        }
      }
      // Lo escrito en la escala vigente se respeta tal cual ("4,5").
      expect(normalizeGradeText('4,5', _one), isNull);
      expect(normalizeGradeText('45', _ten), isNull);
    });
  });

  group('validación', () {
    void rejects(String s) {
      final p = parseGradeInput(s);
      expect(p.isValid, isFalse, reason: s);
      expect(p.raw, isNull, reason: s);
      expect(p.blocks, isTrue, reason: s);
      expect(p.error, isNotNull, reason: s);
    }

    test('13. bajo el mínimo', () {
      for (final s in ['0', '0.5', '0,9', '9', '00']) {
        rejects(s);
      }
    });
    test('14. sobre el máximo', () {
      for (final s in ['8.0', '7.1', '7,5', '8', '71', '75', '100', '75,0']) {
        rejects(s);
      }
    });
    test('15. no numéricas y negativas', () {
      for (final s in ['abc', '4a', '-1', '-4,0', 'NaN', '4 5']) {
        rejects(s);
      }
    });
    test('16. separadores múltiples o mal puestos', () {
      for (final s in ['1,2,3', '4..5', '4,.5', '.5', ',5']) {
        rejects(s);
      }
    });
    test('precisión incompatible se rechaza con su mensaje', () {
      expect(parseGradeInput('4,55').error, gradePrecisionMessage);
      expect(parseGradeInput('45,5').error, gradePrecisionMessage);
      rejects('6.25');
    });
    test('17. vacío = nota no ingresada (no es cero ni error)', () {
      for (final s in ['', '  ']) {
        final p = parseGradeInput(s);
        expect(p.isEmpty, isTrue);
        expect(p.blocks, isFalse);
        expect(p.raw, isNull);
      }
    });
    test('incompleto ("4,") no es nota ni cero', () {
      final p = parseGradeInput('4,');
      expect(p.status, GradeInputStatus.incomplete);
      expect(p.raw, isNull);
      expect(p.blocks, isTrue);
    });
  });

  group('Fase 17: resultados siempre en 1.0–7.0', () {
    // Promedio simple como lo hace la calculadora: canónico / 10.
    String avg(List<String> inputs) {
      final ui = inputs.map((t) => parseGradeInput(t).ui!).toList();
      return formatGradeResult(ui.reduce((a, b) => a + b) / ui.length);
    }

    test('tabla de ejemplos obligatorios', () {
      expect(avg(['40', '40']), '4.0');
      expect(avg(['40', '50']), '4.5');
      expect(avg(['40', '60']), '5.0');
      expect(avg(['4.0', '5.0']), '4.5');
      expect(avg(['1.0', '7.0']), '4.0');
      expect(avg(['30', '50']), '4.0');
      expect(avg(['55', '65']), '6.0');
    });
    test('mezcla de escalas y extremos válidos', () {
      expect(avg(['4,0', '50']), '4.5');
      expect(avg(['10', '7,0']), '4.0');
      expect(avg(['70', '70']), '7.0');
      expect(avg(['1', '10']), '1.0');
    });
    test('mismo redondeo half-up de una décima', () {
      expect(formatGradeResult(4.45), '4.5');
      expect(formatGradeResult(4.44), '4.4');
      expect(formatGradeResult(5.4), '5.4');
    });
  });
}

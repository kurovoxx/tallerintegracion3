import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/academic/academic_models.dart';
import 'package:taller_integracion_front/features/academic/subject_prerequisites.dart';

AcademicPrerequisite _link(
  String id,
  String subject,
  String required, {
  String name = 'Req',
  String? code,
  String status = 'in_progress',
}) => AcademicPrerequisite(
  id: id,
  subjectId: subject,
  requiredSubjectId: required,
  requiredSubjectName: name,
  requiredSubjectCode: code,
  requiredSubjectStatus: status,
);

void main() {
  group('prerequisitesOf / textos', () {
    final links = [
      _link('l1', 'calc2', 'calc1', name: 'Cálculo I', code: 'MAT-101'),
      _link('l2', 'calc2', 'alg', name: 'Álgebra', status: 'approved'),
      _link('l3', 'otro', 'alg', name: 'Álgebra'),
    ];

    test('filtra por ramo y usa el estado vigente si existe', () {
      final reqs = prerequisitesOf('calc2', links, {'calc1': 'approved'});
      expect(reqs.map((r) => r.subjectId), ['calc1', 'alg']);
      expect(reqs[0].approved, isTrue); // estado vigente gana a la API
      expect(reqs[0].label, 'MAT-101 · Cálculo I');
      expect(reqs[1].label, 'Álgebra');
      expect(reqs[1].approved, isTrue); // sin estado vigente: el de la API
    });

    test('texto y alerta', () {
      final reqs = prerequisitesOf('calc2', links, const {});
      expect(requisiteText(reqs), 'REQ: MAT-101 · Cálculo I, Álgebra');
      expect(hasUnmetPrerequisite('in_progress', reqs), isTrue);
      expect(unmetPrerequisiteLabels(reqs), ['MAT-101 · Cálculo I']);
      expect(requisiteText(const []), 'REQ: —');
    });

    test('un ramo ya aprobado no alerta aunque falten requisitos', () {
      final reqs = prerequisitesOf('calc2', links, const {});
      expect(hasUnmetPrerequisite('approved', reqs), isFalse);
    });

    test('sin alerta cuando todos los prerrequisitos están aprobados', () {
      final reqs = prerequisitesOf('calc2', links, {'calc1': 'approved'});
      expect(hasUnmetPrerequisite('pending', reqs), isFalse);
      expect(unmetPrerequisiteLabels(reqs), isEmpty);
    });
  });

  group('diffPrerequisites', () {
    final current = prerequisitesOf('s', [
      _link('l1', 's', 'a'),
      _link('l2', 's', 'b'),
    ], const {});

    test('agrega y quita lo que cambió', () {
      final d = diffPrerequisites(
        current: current,
        desiredSubjectIds: ['b', 'c'],
      );
      expect(d.toAdd, ['c']);
      expect(d.toRemoveLinkIds, ['l1']);
      expect(d.isEmpty, isFalse);
    });

    test('sin cambios está vacío; duplicados no repiten altas', () {
      expect(
        diffPrerequisites(
          current: current,
          desiredSubjectIds: ['a', 'b'],
        ).isEmpty,
        isTrue,
      );
      final d = diffPrerequisites(
        current: const [],
        desiredSubjectIds: ['x', 'x'],
      );
      expect(d.toAdd, ['x']);
    });
  });

  group('wouldCreateCycle', () {
    final links = [_link('1', 'b', 'a'), _link('2', 'c', 'b')]; // c→b→a

    test('detecta ciclos directos e indirectos y a sí mismo', () {
      expect(wouldCreateCycle(links, 'a', 'b'), isTrue);
      expect(wouldCreateCycle(links, 'a', 'c'), isTrue);
      expect(wouldCreateCycle(links, 'a', 'a'), isTrue);
    });

    test('permite diamantes y ramos sin relación', () {
      expect(wouldCreateCycle(links, 'c', 'a'), isFalse);
      expect(wouldCreateCycle(links, 'd', 'c'), isFalse);
      expect(wouldCreateCycle(const [], 'a', 'b'), isFalse);
    });
  });

  test('AcademicPrerequisite.fromJson', () {
    final p = AcademicPrerequisite.fromJson({
      'id': 'i',
      'subject_id': 's',
      'required_subject_id': 'r',
      'required_subject_name': 'Cálculo I',
      'required_subject_code': ' MAT-1 ',
      'required_subject_status': 'approved',
    });
    expect(p.requiredSubjectCode, 'MAT-1');
    expect(p.requiredSubjectStatus, 'approved');
    final empty = AcademicPrerequisite.fromJson({'required_subject_code': ''});
    expect(empty.requiredSubjectCode, isNull);
    expect(empty.requiredSubjectStatus, 'in_progress');
  });
}

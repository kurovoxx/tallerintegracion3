import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/academic/academic_models.dart';
import 'package:taller_integracion_front/features/academic/course_progress.dart';

AcademicContent content(String id, {bool done = false}) {
  return AcademicContent(
    id: id,
    subjectId: 's1',
    title: id,
    position: 0,
    done: done,
  );
}

AcademicGrade grade(
  String id, {
  required double weight,
  int? score,
  String? parentId,
}) {
  return AcademicGrade(
    id: id,
    subjectId: 's1',
    parentGradeId: parentId,
    name: id,
    score: score,
    weight: weight,
  );
}

AcademicGradeNode node(
  AcademicGrade parent, [
  List<AcademicGrade> children = const [],
]) {
  return AcademicGradeNode(grade: parent, children: children);
}

void main() {
  test('contenido sin unidades no muestra progreso', () {
    final progress = courseProgressFromBackend(contents: [], grades: []);
    expect(progress.hasContent, isFalse);
    expect(progress.contentPercent, 0);
  });

  test('contenido reparte el porcentaje por igual entre unidades', () {
    final progress = courseProgressFromBackend(
      contents: [
        content('u1', done: true),
        content('u2'),
        content('u3'),
        content('u4'),
      ],
      grades: [],
    );
    expect(progress.hasContent, isTrue);
    expect(progress.contentDone, 1);
    expect(progress.contentPercent, 25);
  });

  test('notas suman solo la ponderación con nota guardada', () {
    final progress = courseProgressFromBackend(
      contents: [],
      grades: [
        node(grade('n1', weight: 0.2)),
        node(grade('n2', weight: 0.2, score: 30)),
        node(grade('n3', weight: 0.3, score: 53)),
        node(grade('n4', weight: 0.3)),
      ],
    );
    expect(progress.hasGrades, isTrue);
    expect(progress.gradesPercent, 50);
  });

  test('subnotas aportan al peso del padre segun su ponderacion', () {
    final progress = courseProgressFromBackend(
      contents: [],
      grades: [
        node(grade('n1', weight: 0.4), [
          grade('n1a', weight: 0.5, score: 50, parentId: 'n1'),
          grade('n1b', weight: 0.5, parentId: 'n1'),
        ]),
      ],
    );
    expect(progress.gradesPercent, 20);
  });

  test('agregados del backend distinguen notas guardadas sin ponderar', () {
    final progress = courseProgressFromLocal({
      'content_done': 2,
      'content_total': 4,
      'grades_count': 3,
      'graded_weight': 0,
    });
    expect(progress.contentPercent, 50);
    expect(progress.hasGrades, isTrue);
    expect(progress.gradesPercent, 0);
  });

  test('curso local usa unidades completadas y notas con score', () {
    final progress = courseProgressFromLocal({
      'units': [
        {
          'badge': 'completado',
          'items': [
            {'checked': true},
          ],
        },
        {
          'badge': 'en curso',
          'items': [
            {'checked': true},
            {'checked': false},
          ],
        },
      ],
      'grades': [
        {'weight': 0.2},
        {'weight': 0.3, 'score': 50},
      ],
    });
    expect(progress.contentPercent, 50);
    expect(progress.hasGrades, isTrue);
    expect(progress.gradesPercent, 30);
  });
}

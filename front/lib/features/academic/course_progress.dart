import 'academic_models.dart';

class CourseProgressSnapshot {
  const CourseProgressSnapshot({
    required this.contentDone,
    required this.contentTotal,
    required this.hasGrades,
    required this.gradedWeight,
  });

  final int contentDone;
  final int contentTotal;
  final bool hasGrades;
  final double gradedWeight;

  bool get hasContent => contentTotal > 0;

  int get contentPercent {
    if (contentTotal == 0) return 0;
    return ((contentDone / contentTotal) * 100).round().clamp(0, 100).toInt();
  }

  int get gradesPercent => (gradedWeight * 100).round().clamp(0, 100).toInt();
}

CourseProgressSnapshot courseProgressFromBackend({
  required List<AcademicContent> contents,
  required List<AcademicGradeNode> grades,
}) {
  final done = contents.where((content) => content.done).length;
  var gradedWeight = 0.0;

  for (final node in grades) {
    final grade = node.grade;
    if (node.children.isEmpty) {
      if (grade.score != null) gradedWeight += grade.weight;
      continue;
    }

    var childWeight = 0.0;
    var gradedChildWeight = 0.0;
    for (final child in node.children) {
      childWeight += child.weight;
      if (child.score != null) gradedChildWeight += child.weight;
    }
    if (childWeight > 0) {
      gradedWeight += grade.weight * (gradedChildWeight / childWeight);
    } else if (grade.score != null) {
      gradedWeight += grade.weight;
    }
  }

  return CourseProgressSnapshot(
    contentDone: done,
    contentTotal: contents.length,
    hasGrades: grades.isNotEmpty,
    gradedWeight: gradedWeight,
  );
}

CourseProgressSnapshot courseProgressFromLocal(Map<String, dynamic> course) {
  if (course.containsKey('content_total')) {
    final gradesCount = _asInt(course['grades_count']);
    return CourseProgressSnapshot(
      contentDone: _asInt(course['content_done']),
      contentTotal: _asInt(course['content_total']),
      hasGrades: gradesCount > 0,
      gradedWeight: _asWeight(course['graded_weight']),
    );
  }

  var contentDone = 0;
  var contentTotal = 0;
  final units = course['units'];
  if (units is List) {
    for (final raw in units) {
      if (raw is! Map) continue;
      contentTotal++;
      final badge = (raw['badge'] as String?)?.trim().toLowerCase();
      final items = raw['items'];
      final allChecked =
          items is List &&
          items.isNotEmpty &&
          items.every((item) => item is Map && item['checked'] == true);
      if (badge == 'completado' || allChecked) contentDone++;
    }
  }

  var hasGrades = false;
  var gradedWeight = 0.0;
  final grades = course['grades'];
  if (grades is List && grades.isNotEmpty) {
    hasGrades = true;
    for (final raw in grades) {
      if (raw is! Map || raw['score'] == null) continue;
      gradedWeight += _asWeight(raw['weight']);
    }
  }

  return CourseProgressSnapshot(
    contentDone: contentDone,
    contentTotal: contentTotal,
    hasGrades: hasGrades,
    gradedWeight: gradedWeight,
  );
}

double _asWeight(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString().replaceAll(',', '.') ?? '') ?? 0;
}

int _asInt(dynamic value) {
  if (value is int) return value;
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

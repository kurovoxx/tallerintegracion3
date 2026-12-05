/// Helpers puros de fechas para el calendario de evaluaciones de un curso.
///
/// `academic.grades.scheduled_date` es un `date` de Postgres. El backend lo
/// serializa como `2026-12-05T00:00:00Z` (time.Time en Go), pero se acepta
/// también `2026-12-05`. Se trabaja siempre con fechas locales sin hora para
/// que la zona horaria no corra el día.
library;

import 'academic_models.dart';

/// Normaliza el valor del backend a `yyyy-MM-dd` (o null si no es válido).
String? scheduledDateOnly(String? raw) {
  final parsed = parseScheduledDate(raw);
  return parsed == null ? null : formatIsoDate(parsed);
}

/// `2026-12-05T00:00:00Z` o `2026-12-05` -> DateTime(2026, 12, 5) local.
DateTime? parseScheduledDate(String? raw) {
  final value = raw?.trim() ?? '';
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(value);
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final date = DateTime(year, month, day);
  // Rechaza fechas imposibles (p. ej. 2026-02-31 se desbordaría a marzo).
  if (date.month != month || date.day != day) return null;
  return date;
}

/// DateTime -> `yyyy-MM-dd` (formato que espera el backend).
String formatIsoDate(DateTime date) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${date.year.toString().padLeft(4, '0')}-${two(date.month)}-${two(date.day)}';
}

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Agrupa por día todas las evaluaciones con fecha (tops y subnotas).
Map<DateTime, List<AcademicGrade>> groupEvaluationsByDay(
  List<AcademicGradeNode> nodes,
) {
  final byDay = <DateTime, List<AcademicGrade>>{};
  void add(AcademicGrade grade) {
    final day = parseScheduledDate(grade.scheduledDate);
    if (day == null) return;
    byDay.putIfAbsent(day, () => []).add(grade);
  }

  for (final node in nodes) {
    add(node.grade);
    node.children.forEach(add);
  }
  return byDay;
}

/// Evaluaciones (tops y subnotas) que todavía no tienen fecha.
List<AcademicGrade> undatedEvaluations(List<AcademicGradeNode> nodes) {
  return [
    for (final node in nodes) ...[
      if (parseScheduledDate(node.grade.scheduledDate) == null) node.grade,
      for (final child in node.children)
        if (parseScheduledDate(child.scheduledDate) == null) child,
    ],
  ];
}

/// Celdas del mes en semanas que empiezan el lunes. Los huecos antes del día
/// 1 y después del último día son null, y el total es múltiplo de 7.
List<DateTime?> monthGridDays(DateTime month) {
  final first = DateTime(month.year, month.month, 1);
  final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
  final leading = first.weekday - DateTime.monday; // 0..6
  final cells = <DateTime?>[
    for (var i = 0; i < leading; i++) null,
    for (var d = 1; d <= daysInMonth; d++) DateTime(month.year, month.month, d),
  ];
  while (cells.length % 7 != 0) {
    cells.add(null);
  }
  return cells;
}

const List<String> kMonthNamesEs = [
  'Enero',
  'Febrero',
  'Marzo',
  'Abril',
  'Mayo',
  'Junio',
  'Julio',
  'Agosto',
  'Septiembre',
  'Octubre',
  'Noviembre',
  'Diciembre',
];

const List<String> kWeekdayShortEs = ['L', 'M', 'X', 'J', 'V', 'S', 'D'];

const List<String> kWeekdayNamesEs = [
  'Lunes',
  'Martes',
  'Miércoles',
  'Jueves',
  'Viernes',
  'Sábado',
  'Domingo',
];

/// "Viernes 5 de diciembre".
String formatLongDayEs(DateTime d) =>
    '${kWeekdayNamesEs[d.weekday - 1]} ${d.day} de '
    '${kMonthNamesEs[d.month - 1].toLowerCase()}';

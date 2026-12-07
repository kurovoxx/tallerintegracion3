/// Promedio acumulado en el tiempo ("Tu promedio en el tiempo").
///
/// Lógica pura + tarjeta de UI. Cada evaluación con nota (escala 1.0–7.0)
/// mueve el promedio general: por curso es el promedio ponderado por peso de
/// sus evaluaciones calificadas hasta ese momento, y el general pondera los
/// cursos por créditos. Se calcula siempre sobre el semestre en curso
/// (ene–jun = 1, jul–dic = 2); las pestañas Semana/Mes solo recortan qué
/// puntos se muestran.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import 'academic_models.dart';
import 'evaluation_dates.dart';

const double kPassingGrade = 4.0;

/// Una evaluación calificada (escala 1.0–7.0) de un curso.
class PerformanceGrade {
  const PerformanceGrade({
    required this.subjectId,
    required this.subjectName,
    required this.name,
    required this.score,
    required this.weight,
    required this.date,
    this.credits = 1,
  });

  final String subjectId;
  final String subjectName;
  final String name;

  /// Nota en escala 1.0–7.0.
  final double score;

  /// Peso como fracción 0–1 dentro de su curso.
  final double weight;
  final DateTime date;

  /// Créditos del curso (pondera el promedio general).
  final double credits;
}

/// Punto de la curva: promedio general tras una evaluación.
class PerformancePoint {
  const PerformancePoint({
    required this.grade,
    required this.average,
    this.delta,
  });

  final PerformanceGrade grade;
  final double average;

  /// Variación respecto al punto anterior (null = primer promedio).
  final double? delta;
}

enum PerformancePeriod { week, month, semester }

DateTime? _parseCreatedAt(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return null;
  final parsed = DateTime.tryParse(value);
  if (parsed == null) return null;
  final local = parsed.toLocal();
  return DateTime(local.year, local.month, local.day);
}

/// Evaluaciones calificadas de un curso a partir de su árbol de notas.
///
/// Con subnotas, la nota efectiva es el promedio ponderado de las que tienen
/// puntaje (igual que el backend); sin subnotas, su propio puntaje. La fecha
/// es la programada o, si no hay, la de creación; con subnotas, la más
/// reciente de ellas. Las evaluaciones sin nota o sin fecha se omiten.
List<PerformanceGrade> performanceGradesFromNodes({
  required String subjectId,
  required String subjectName,
  required double credits,
  required List<AcademicGradeNode> nodes,
}) {
  DateTime? dateOf(AcademicGrade g) =>
      parseScheduledDate(g.scheduledDate) ?? _parseCreatedAt(g.createdAt);

  final out = <PerformanceGrade>[];
  for (final node in nodes) {
    final scored = node.children.where((c) => c.score != null).toList();
    double? score;
    DateTime? date;
    if (scored.isNotEmpty) {
      var sum = 0.0;
      var sumW = 0.0;
      for (final c in scored) {
        sum += c.score! * c.weight;
        sumW += c.weight;
      }
      if (sumW > 0) {
        score = sum / sumW / 10;
        for (final c in scored) {
          final d = dateOf(c);
          if (d != null && (date == null || d.isAfter(date))) date = d;
        }
        date ??= dateOf(node.grade);
      }
    } else if (node.children.isEmpty && node.grade.score != null) {
      score = node.grade.score! / 10;
      date = dateOf(node.grade);
    }
    if (score == null || date == null) continue;
    out.add(
      PerformanceGrade(
        subjectId: subjectId,
        subjectName: subjectName,
        name: node.grade.name,
        score: score,
        weight: node.grade.weight,
        date: date,
        credits: credits,
      ),
    );
  }
  return out;
}

/// Primer día del semestre al que pertenece [now] (1 ene o 1 jul).
DateTime semesterStart(DateTime now) =>
    DateTime(now.year, now.month <= 6 ? 1 : 7, 1);

/// "2026-2".
String semesterLabel(DateTime now) => '${now.year}-${now.month <= 6 ? 1 : 2}';

/// Curva del promedio general en el semestre de [now]: un punto por
/// evaluación, ordenados por fecha (empate: orden de entrada).
List<PerformancePoint> computePerformanceTimeline(
  Iterable<PerformanceGrade> grades,
  DateTime now,
) {
  final start = semesterStart(now);
  final end = DateTime(start.year, start.month + 6, 1);
  final inSemester = <PerformanceGrade>[
    for (final g in grades)
      if (!g.date.isBefore(start) && g.date.isBefore(end)) g,
  ];
  // sort de Dart no es estable: desempata por índice original.
  final indexed = inSemester.asMap().entries.toList()
    ..sort((a, b) {
      final c = a.value.date.compareTo(b.value.date);
      return c != 0 ? c : a.key.compareTo(b.key);
    });

  final bySubject = <String, List<PerformanceGrade>>{};
  final points = <PerformancePoint>[];
  double? previous;
  for (final entry in indexed) {
    final g = entry.value;
    bySubject.putIfAbsent(g.subjectId, () => []).add(g);

    var total = 0.0;
    var totalCredits = 0.0;
    for (final list in bySubject.values) {
      var sum = 0.0;
      var sumW = 0.0;
      for (final x in list) {
        sum += x.score * x.weight;
        sumW += x.weight;
      }
      final courseAvg = sumW > 0
          ? sum / sumW
          : list.fold<double>(0, (a, x) => a + x.score) / list.length;
      final credits = list.first.credits > 0 ? list.first.credits : 1.0;
      total += courseAvg * credits;
      totalCredits += credits;
    }
    final avg = total / totalCredits;
    points.add(
      PerformancePoint(
        grade: g,
        average: avg,
        delta: previous == null ? null : avg - previous,
      ),
    );
    previous = avg;
  }
  return points;
}

/// Recorta la curva a la ventana elegida (semana = 7 días, mes = 30 días,
/// incluyendo hoy).
List<PerformancePoint> filterPerformancePoints(
  List<PerformancePoint> points,
  PerformancePeriod period,
  DateTime now,
) {
  if (period == PerformancePeriod.semester) return points;
  final today = DateTime(now.year, now.month, now.day);
  final days = period == PerformancePeriod.week ? 6 : 29;
  final from = today.subtract(Duration(days: days));
  return [
    for (final p in points)
      if (!p.grade.date.isBefore(from)) p,
  ];
}

/// Peso evaluado (0–1) de todos los cursos, ponderado por créditos.
/// Cada curso es el mapa de `CoursesService` (`graded_weight`, `credits`).
double evaluatedWeightOf(Iterable<Map<String, dynamic>> courses) {
  var sum = 0.0;
  var sumCredits = 0.0;
  for (final c in courses) {
    final w = c['graded_weight'];
    final cr = c['credits'];
    final credits = cr is num && cr > 0 ? cr.toDouble() : 1.0;
    sum += (w is num ? w.toDouble().clamp(0.0, 1.0) : 0.0) * credits;
    sumCredits += credits;
  }
  return sumCredits == 0 ? 0 : sum / sumCredits;
}

/// 4.0 -> "4,0".
String formatAverage(double v) => v.toStringAsFixed(1).replaceAll('.', ',');

/// 3.0 -> "+3,00"; -0.5 -> "-0,50".
String formatDelta(double v) {
  final s = v.abs().toStringAsFixed(2).replaceAll('.', ',');
  return v < 0 ? '-$s' : '+$s';
}

/// "2 dic".
String formatShortDayEs(DateTime d) =>
    '${d.day} ${kMonthNamesEs[d.month - 1].substring(0, 3).toLowerCase()}';

String _periodCaption(PerformancePeriod period, DateTime now) {
  switch (period) {
    case PerformancePeriod.week:
      return 'Últimos 7 días';
    case PerformancePeriod.month:
      return 'Últimos 30 días';
    case PerformancePeriod.semester:
      return 'Semestre actual · ${semesterLabel(now)}';
  }
}

/// Tarjeta "Tu promedio en el tiempo".
class PerformanceTimelineCard extends StatefulWidget {
  const PerformanceTimelineCard({
    super.key,
    required this.grades,
    required this.evaluatedWeight,
    this.now,
  });

  final List<PerformanceGrade> grades;

  /// Peso evaluado general, fracción 0–1.
  final double evaluatedWeight;

  /// Fecha de referencia (inyectable para tests).
  final DateTime? now;

  @override
  State<PerformanceTimelineCard> createState() =>
      _PerformanceTimelineCardState();
}

class _PerformanceTimelineCardState extends State<PerformanceTimelineCard> {
  PerformancePeriod _period = PerformancePeriod.semester;
  bool _showTimeline = false;

  DateTime get _now => widget.now ?? DateTime.now();

  @override
  Widget build(BuildContext context) {
    final now = _now;
    final all = computePerformanceTimeline(widget.grades, now);
    final points = filterPerformancePoints(all, _period, now);
    final last = points.isEmpty ? null : points.last;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Tu promedio en el tiempo',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 18,
            color: AppColors.text,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        NeobrutalistCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _periodCaption(_period, now),
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                  color: AppColors.mutedStrong,
                ),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              Text(
                last == null ? '—' : formatAverage(last.average),
                key: const ValueKey('performance-average'),
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 56,
                  height: 1,
                  color: last == null
                      ? AppColors.muted
                      : (last.average >= kPassingGrade
                            ? AppColors.successDeep
                            : AppColors.errorDeep),
                ),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              if (last != null) _buildDeltaLine(last),
              const SizedBox(height: AppDimens.spaceLg),
              if (points.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: AppDimens.spaceLg,
                  ),
                  child: Text(
                    'Aún no hay notas en este período.',
                    key: const ValueKey('performance-empty'),
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.text,
                    ),
                  ),
                )
              else
                SizedBox(
                  height: 220,
                  child: CustomPaint(
                    key: const ValueKey('performance-chart'),
                    size: Size.infinite,
                    painter: _PerformancePainter(
                      points: points,
                      line: AppColors.text,
                      fill: AppColors.accentBlue,
                      dot: AppColors.accentYellow,
                      textColor: AppColors.text,
                    ),
                  ),
                ),
              const SizedBox(height: AppDimens.spaceLg),
              _buildPeriodTabs(),
            ],
          ),
        ),
        const SizedBox(height: AppDimens.spaceMd),
        _buildTimelineToggle(),
        if (_showTimeline) ...[
          const SizedBox(height: AppDimens.spaceSm),
          _buildTimeline(points),
        ],
        const SizedBox(height: AppDimens.spaceMd),
        _buildEvaluatedWeight(),
      ],
    );
  }

  Widget _buildDeltaLine(PerformancePoint last) {
    final delta = last.delta;
    return Text.rich(
      TextSpan(
        children: [
          if (delta != null)
            TextSpan(
              text: formatDelta(delta),
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: delta >= 0 ? AppColors.successDeep : AppColors.errorDeep,
              ),
            ),
          TextSpan(
            text: delta == null
                ? 'Primer promedio con ${last.grade.name} de '
                      '${last.grade.subjectName}'
                : ' con ${last.grade.name} de ${last.grade.subjectName}',
          ),
        ],
      ),
      style: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 13,
        color: AppColors.text,
      ),
    );
  }

  Widget _buildPeriodTabs() {
    Widget tab(String label, PerformancePeriod p) {
      final selected = _period == p;
      return Expanded(
        child: NeobrutalistButton(
          key: ValueKey('performance-tab-${p.name}'),
          label: label,
          variant: selected
              ? NeobrutalistButtonVariant.accent
              : NeobrutalistButtonVariant.secondary,
          expand: true,
          onPressed: () => setState(() => _period = p),
        ),
      );
    }

    return Row(
      children: [
        tab('Semana', PerformancePeriod.week),
        const SizedBox(width: AppDimens.spaceSm),
        tab('Mes', PerformancePeriod.month),
        const SizedBox(width: AppDimens.spaceSm),
        tab('Semestre', PerformancePeriod.semester),
      ],
    );
  }

  Widget _buildTimelineToggle() {
    return Align(
      alignment: Alignment.centerLeft,
      child: NeobrutalistButton(
        key: const ValueKey('performance-timeline-toggle'),
        label: _showTimeline
            ? 'Ocultar línea de tiempo'
            : 'Ver línea de tiempo',
        icon: _showTimeline
            ? Icons.expand_less_rounded
            : Icons.expand_more_rounded,
        variant: NeobrutalistButtonVariant.secondary,
        onPressed: () => setState(() => _showTimeline = !_showTimeline),
      ),
    );
  }

  Widget _buildTimeline(List<PerformancePoint> points) {
    if (points.isEmpty) {
      return Text(
        'Sin evaluaciones para mostrar.',
        style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.text),
      );
    }
    final newestFirst = points.reversed.toList();
    return Column(
      key: const ValueKey('performance-timeline'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final p in newestFirst)
          Padding(
            padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
            child: NeobrutalistCard(
              padding: const EdgeInsets.all(AppDimens.spaceMd),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.grade.name,
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 15,
                            color: AppColors.text,
                          ),
                        ),
                        Text(
                          p.grade.subjectName,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                            color: AppColors.mutedStrong,
                          ),
                        ),
                        Text(
                          formatShortDayEs(p.grade.date),
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                            color: AppColors.mutedStrong,
                          ),
                        ),
                        const SizedBox(height: AppDimens.spaceSm),
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: 'Promedio ${formatAverage(p.average)}  ',
                              ),
                              if (p.delta == null)
                                const TextSpan(text: 'Primer promedio')
                              else
                                TextSpan(
                                  text:
                                      '${p.delta! >= 0 ? '↑' : '↓'} '
                                      '${formatDelta(p.delta!)} puntos',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    color: p.delta! >= 0
                                        ? AppColors.successDeep
                                        : AppColors.errorDeep,
                                  ),
                                ),
                            ],
                          ),
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: AppColors.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        'Nota',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                          color: AppColors.mutedStrong,
                        ),
                      ),
                      Text(
                        p.grade.score.toStringAsFixed(2).replaceAll('.', ','),
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 22,
                          color: p.grade.score >= kPassingGrade
                              ? AppColors.successDeep
                              : AppColors.errorDeep,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildEvaluatedWeight() {
    final pct = (widget.evaluatedWeight * 100).round().clamp(0, 100);
    return NeobrutalistCard(
      backgroundColor: AppColors.surfaceLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Peso evaluado',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12,
              color: AppColors.mutedStrong,
            ),
          ),
          const SizedBox(height: AppDimens.spaceXs),
          Text(
            '$pct%',
            key: const ValueKey('performance-evaluated-weight'),
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 36,
              color: AppColors.text,
            ),
          ),
          Text(
            'Del peso evaluable de tus ramos.',
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 12,
              color: AppColors.text,
            ),
          ),
        ],
      ),
    );
  }
}

class _PerformancePainter extends CustomPainter {
  _PerformancePainter({
    required this.points,
    required this.line,
    required this.fill,
    required this.dot,
    required this.textColor,
  });

  final List<PerformancePoint> points;
  final Color line;
  final Color fill;
  final Color dot;
  final Color textColor;

  void _text(
    Canvas canvas,
    String text,
    Offset anchor, {
    bool alignRight = false,
    bool alignLeft = false,
    bool bold = false,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: textColor,
          fontSize: 11,
          fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    var dx = anchor.dx - tp.width / 2;
    if (alignRight) dx = anchor.dx - tp.width;
    if (alignLeft) dx = anchor.dx;
    tp.paint(canvas, Offset(dx, anchor.dy - tp.height / 2));
  }

  @override
  void paint(Canvas canvas, Size size) {
    const left = 30.0, right = 14.0, top = 14.0, bottom = 26.0;
    final plot = Rect.fromLTRB(
      left,
      top,
      math.max(left + 1, size.width - right),
      math.max(top + 1, size.height - bottom),
    );

    // Rango Y: incluye 4.0 y todos los promedios, con al menos 2 de alto.
    var minY = kPassingGrade;
    var maxY = kPassingGrade;
    for (final p in points) {
      minY = math.min(minY, p.average);
      maxY = math.max(maxY, p.average);
    }
    var lo = math.max(1.0, minY.floorToDouble());
    var hi = math.min(7.0, maxY.ceilToDouble());
    if (hi - lo < 2) {
      hi = math.min(7.0, lo + 2);
      lo = math.max(1.0, hi - 2);
    }

    double yOf(double v) => plot.bottom - (v - lo) / (hi - lo) * plot.height;

    final grid = Paint()
      ..color = line.withValues(alpha: 0.15)
      ..strokeWidth = 1;
    for (var g = lo.toInt(); g <= hi.toInt(); g++) {
      final y = yOf(g.toDouble());
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), grid);
      _text(
        canvas,
        '$g',
        Offset(plot.left - 6, y),
        alignRight: true,
        bold: g == kPassingGrade.toInt(),
      );
    }

    // Referencia 4.0 punteada.
    final passY = yOf(kPassingGrade);
    final pass = Paint()
      ..color = line.withValues(alpha: 0.6)
      ..strokeWidth = 1.5;
    for (var x = plot.left; x < plot.right; x += 12) {
      canvas.drawLine(
        Offset(x, passY),
        Offset(math.min(x + 6, plot.right), passY),
        pass,
      );
    }

    final axis = Paint()
      ..color = line
      ..strokeWidth = 2;
    canvas.drawLine(plot.bottomLeft, plot.bottomRight, axis);
    canvas.drawLine(plot.topLeft, plot.bottomLeft, axis);

    final n = points.length;
    final offsets = <Offset>[
      for (var i = 0; i < n; i++)
        Offset(
          n == 1
              ? plot.center.dx
              : plot.left + 12 + i * (plot.width - 24) / (n - 1),
          yOf(points[i].average.clamp(lo, hi)),
        ),
    ];

    if (n > 1) {
      final path = Path()..moveTo(offsets.first.dx, offsets.first.dy);
      for (final o in offsets.skip(1)) {
        path.lineTo(o.dx, o.dy);
      }
      final area = Path.from(path)
        ..lineTo(offsets.last.dx, plot.bottom)
        ..lineTo(offsets.first.dx, plot.bottom)
        ..close();
      canvas.drawPath(area, Paint()..color = fill.withValues(alpha: 0.18));
      canvas.drawPath(
        path,
        Paint()
          ..color = line
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeJoin = StrokeJoin.round,
      );
    }

    for (final o in offsets) {
      canvas.drawCircle(o, 6.5, Paint()..color = dot);
      canvas.drawCircle(
        o,
        6.5,
        Paint()
          ..color = line
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
    }

    // Fechas de los extremos.
    _text(
      canvas,
      formatShortDayEs(points.first.grade.date),
      Offset(plot.left, plot.bottom + 14),
      alignLeft: true,
    );
    if (n > 1) {
      _text(
        canvas,
        formatShortDayEs(points.last.grade.date),
        Offset(plot.right, plot.bottom + 14),
        alignRight: true,
      );
    }
  }

  @override
  bool shouldRepaint(_PerformancePainter old) =>
      old.points != points ||
      old.line != line ||
      old.fill != fill ||
      old.dot != dot ||
      old.textColor != textColor;
}

/// Componentes visuales del Burndown de la hoja de sprint.
///
/// Solo presentación: los cálculos viven en `sprint_burndown_math.dart` y la
/// pantalla (`sprint_sheet_screen.dart`) coordina los datos.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import 'sprint_burndown_math.dart';

/// Gráfico Burndown del sprint con sus métricas, el banner de ritmo global y
/// los avisos individuales (pendientes / excedidas).
class SprintBurndownChart extends StatelessWidget {
  const SprintBurndownChart({
    super.key,
    required this.dayLabels,
    required this.cumulativeUsed,
    required this.remainingByDay,
    required this.totalEstimate,
    required this.sprintName,
    this.goal = '',
    required this.totalUsed,
    required this.totalRemaining,
    required this.progressPercent,
    this.members = const [],
  });

  final List<String> dayLabels;
  final List<double> cumulativeUsed;

  /// Horas que faltan al cierre de cada día: suma del restante de cada
  /// tarea (mínimo 0 por tarea), el mismo criterio de «HORAS RESTANTES».
  final List<double> remainingByDay;
  final double totalEstimate;
  final String sprintName;
  final String goal;
  final double totalUsed;
  final double totalRemaining;
  final double progressPercent;

  /// Reparto por responsable (tarea por tarea, agregado por miembro).
  final List<MemberHours> members;

  @override
  Widget build(BuildContext context) {
    final configuration = SprintMetricTile(
      label: 'CONFIGURACIÓN',
      value: '$sprintName • ${dayLabels.length} días',
      bg: AppColors.accentYellow,
    );
    final metrics = <Widget>[
      SprintMetricTile(
        label: 'HORAS ESTIMADAS',
        value: '${totalEstimate.toStringAsFixed(1)}h',
        bg: AppColors.surfaceLow,
      ),
      SprintMetricTile(
        label: 'HORAS REALES IMPUTADAS',
        value: '${totalUsed.toStringAsFixed(1)}h',
        bg: AppColors.infoTint,
      ),
      SprintMetricTile(
        label: 'HORAS RECOMENDADAS POR DÍA',
        value: _recommendedValue(),
        caption: _recommendedCaption(),
        bg: AppColors.surface,
      ),
      SprintMetricTile(
        label: 'HORAS RESTANTES',
        value: '${totalRemaining.toStringAsFixed(1)}h',
        bg: AppColors.subjectPeach,
      ),
    ];
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 2),
        boxShadow: AppShadows.card,
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // En el celular el nombre del sprint ocupa su propia fila y el
            // resto va en columnas iguales.
            if (context.isCompact) ...[
              SizedBox(width: double.infinity, child: configuration),
              const SizedBox(height: AppDimens.spaceMd),
              NeobrutalistTileGrid(minTileWidth: 108, children: metrics),
            ] else
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [configuration, ...metrics],
              ),
            const SizedBox(height: 10),
            if (goal.trim().isNotEmpty) ...[
              Text(
                'OBJETIVO: ${goal.trim()}',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: AppColors.muted,
                ),
              ),
              const SizedBox(height: 8),
            ],
            _buildProgressRow(),
            const SizedBox(height: 12),
            _buildChartSection(),
            if (members.isNotEmpty) ...[
              const SizedBox(height: 12),
              BurndownHoursPanel(members: members),
            ],
          ],
        ),
      ),
    );
  }

  String _recommendedValue() {
    final perDay = burndownRecommendedPerDay(totalEstimate, dayLabels.length);
    return perDay == null ? '—' : '${formatHoursPerDay(perDay)} h/día';
  }

  String _recommendedCaption() {
    final days = dayLabels.length;
    if (days <= 0) return 'El sprint no tiene días';
    final estText = formatHoursNumber(totalEstimate);
    return '$estText ${estText == '1' ? 'hora estimada' : 'horas estimadas'} ÷ '
        '$days ${days == 1 ? 'día' : 'días'} de sprint';
  }

  Widget _buildProgressRow() {
    final pct = progressPercent.round();
    return Row(
      children: [
        Text(
          'COMPLETADO',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w900,
            color: AppColors.muted,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return Stack(
                children: [
                  Container(
                    height: 16,
                    decoration: BoxDecoration(
                      color: AppColors.bg,
                      border: Border.all(color: AppColors.outline, width: 2),
                      borderRadius: BorderRadius.circular(AppDimens.radius),
                    ),
                  ),
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: progressPercent / 100,
                    child: Container(
                      height: 16,
                      decoration: BoxDecoration(
                        color: AppColors.accentYellow,
                        border: Border.all(color: AppColors.outline, width: 2),
                        borderRadius: BorderRadius.circular(AppDimens.radius),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 42,
          child: Text(
            '$pct%',
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChartSection() {
    final status = computeBurndownStatus(
      cumulativeUsed: cumulativeUsed,
      remainingByDay: remainingByDay,
      totalEstimate: totalEstimate,
      dayCount: dayLabels.length,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'BURNDOWN • HORAS QUE FALTAN POR DÍA',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w900,
            color: AppColors.text,
            letterSpacing: 0.3,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Muestra cuántas horas estimadas quedan por completar al final de '
          'cada día. La línea azul debería ir bajando hasta 0 al terminar '
          'el sprint.',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: AppColors.muted,
          ),
        ),
        const SizedBox(height: 8),
        _BurndownStatusBanner(status: status),
        const SizedBox(height: 8),
        Wrap(
          spacing: 14,
          runSpacing: 4,
          children: [
            _MiniLegend(
              color: AppColors.accentBlue,
              label: 'REAL: horas que quedan según lo imputado',
            ),
            _MiniLegend(
              color: AppColors.muted,
              label: 'IDEAL: ritmo parejo hasta 0',
              dashed: true,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Semantics(
          label: status.semanticsSummary(totalEstimate),
          child: SizedBox(
            height: 230,
            child: CustomPaint(
              size: Size.infinite,
              painter: _BurndownPainter(
                dayLabels: dayLabels,
                cumulativeUsed: cumulativeUsed,
                remainingByDay: remainingByDay,
                totalEstimate: totalEstimate,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Cómo leerlo: si la línea azul va por debajo de la gris, el equipo '
          'va adelantado; si va por encima, va atrasado.',
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: AppColors.muted,
          ),
        ),
      ],
    );
  }
}

/// Horas que faltan al cierre de cada día, con el mismo criterio que el tile
/// «HORAS RESTANTES»: suma del restante de cada tarea (estimación menos horas
/// imputadas hasta ese día), con mínimo 0 por tarea. Una tarea que excede su
/// estimación no reduce lo que falta de las demás.

class _BurndownStatusBanner extends StatelessWidget {
  const _BurndownStatusBanner({required this.status});

  final BurndownStatus status;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, Color bg, Color fg) = switch (status.pace) {
      BurndownPace.noData => (
        Icons.hourglass_empty_rounded,
        AppColors.surfaceLow,
        AppColors.text,
      ),
      BurndownPace.ahead => (
        Icons.trending_down_rounded,
        AppColors.success,
        AppColors.onAccent,
      ),
      BurndownPace.onTrack => (
        Icons.check_circle_outline_rounded,
        AppColors.infoTint,
        AppColors.text,
      ),
      BurndownPace.behind => (
        Icons.warning_amber_rounded,
        AppColors.subjectPeach,
        AppColors.text,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: AppColors.outline, width: 1.5),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              status.message,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Avisos individuales: horas pendientes y horas excedidas
// ---------------------------------------------------------------------------

/// Resumen y avisos por responsable. Cada lista tiene altura máxima con
/// scrollbar, para que un grupo grande no haga crecer el modal sin límite.
///
/// Las horas se atribuyen al **responsable de la tarea** (el modelo no guarda
/// quién registró cada hora). Es información de avance, no una evaluación.
class BurndownHoursPanel extends StatelessWidget {
  const BurndownHoursPanel({
    super.key,
    required this.members,
    this.maxListHeight = 150,
  });

  final List<MemberHours> members;
  final double maxListHeight;

  @override
  Widget build(BuildContext context) {
    if (members.isEmpty) return const SizedBox.shrink();
    final pending = [
      for (final m in members)
        if (m.hasPending) m,
    ];
    final exceeded = [
      for (final m in members)
        if (m.hasExceeded) m,
    ];
    final summary = summarizeMemberHours(members);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SummaryBar(summary: summary),
        if (pending.isNotEmpty) ...[
          const SizedBox(height: 10),
          _HoursSection(
            sectionKey: const ValueKey('burndown-pending-section'),
            listKey: const ValueKey('burndown-pending-list'),
            title: 'HORAS PENDIENTES',
            subtitle:
                'Trabajo asignado que todavía no se completa. Es información '
                'de avance de cada responsable.',
            color: AppColors.subjectPeach,
            icon: Icons.hourglass_bottom_rounded,
            maxListHeight: maxListHeight,
            rows: [
              for (final m in pending)
                _HoursRow(
                  title: m.name,
                  detail:
                      '${formatBurndownHours(m.pending)} pendientes de '
                      '${formatBurndownHours(m.assigned)} asignadas',
                ),
            ],
          ),
        ],
        if (exceeded.isNotEmpty) ...[
          const SizedBox(height: 10),
          _HoursSection(
            sectionKey: const ValueKey('burndown-exceeded-section'),
            listKey: const ValueKey('burndown-exceeded-list'),
            title: 'HORAS EXCEDIDAS',
            subtitle:
                'Tiempo registrado sobre lo asignado en las tareas de cada '
                'responsable. No se contabiliza en el progreso del Burndown ni '
                'compensa horas pendientes de otras tareas.',
            color: AppColors.accentYellow,
            icon: Icons.add_alarm_rounded,
            maxListHeight: maxListHeight,
            rows: [
              for (final m in exceeded)
                _HoursRow(
                  title: 'Tareas de ${m.name}',
                  detail:
                      '${formatBurndownHours(m.exceeded)} excedidas; este '
                      'tiempo adicional no se contabiliza en el progreso',
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _SummaryBar extends StatelessWidget {
  const _SummaryBar({required this.summary});

  final BurndownHoursSummary summary;

  @override
  Widget build(BuildContext context) {
    String people(int n) => n == 1 ? '1 responsable' : '$n responsables';
    final text = summary.isClear
        ? 'Sin horas pendientes ni excedidas.'
        : [
            'Pendientes: ${formatBurndownHours(summary.pending)} '
                '(${people(summary.membersPending)})',
            'Excedidas: ${formatBurndownHours(summary.exceeded)} '
                '(${people(summary.membersExceeded)})',
          ].join('  •  ');
    return Container(
      key: const ValueKey('burndown-hours-summary'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(color: AppColors.outline, width: 1.5),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w900,
          color: AppColors.text,
        ),
      ),
    );
  }
}

class _HoursRow {
  const _HoursRow({required this.title, required this.detail});

  final String title;
  final String detail;
}

class _HoursSection extends StatefulWidget {
  const _HoursSection({
    required this.sectionKey,
    required this.listKey,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.icon,
    required this.rows,
    required this.maxListHeight,
  }) : super(key: sectionKey);

  final Key sectionKey;
  final Key listKey;
  final String title;
  final String subtitle;
  final Color color;
  final IconData icon;
  final List<_HoursRow> rows;
  final double maxListHeight;

  @override
  State<_HoursSection> createState() => _HoursSectionState();
}

class _HoursSectionState extends State<_HoursSection> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(widget.icon, size: 16, color: AppColors.text),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '${widget.title} (${widget.rows.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                  letterSpacing: 0.3,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          widget.subtitle,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: AppColors.muted,
          ),
        ),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxListHeight),
          child: Scrollbar(
            controller: _controller,
            thumbVisibility: true,
            child: ListView.separated(
              key: widget.listKey,
              controller: _controller,
              shrinkWrap: true,
              padding: const EdgeInsets.only(right: 10),
              itemCount: widget.rows.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, i) {
                final row = widget.rows[i];
                final rowFg = widget.color == AppColors.accentYellow
                    ? AppColors.onAccent
                    : AppColors.text;
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: widget.color,
                    border: Border.all(color: AppColors.outline, width: 1.5),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                          color: rowFg,
                        ),
                      ),
                      Text(
                        row.detail,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: rowFg,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// Solo para pruebas: monta el gráfico sin abrir la pantalla completa.
@visibleForTesting
Widget buildBurndownChartForTest({
  required List<String> dayLabels,
  required List<double> cumulativeUsed,
  List<double>? remainingByDay,
  required double totalEstimate,
  double totalUsed = 0,
  double totalRemaining = 0,
  List<MemberHours> members = const [],
}) {
  return SprintBurndownChart(
    dayLabels: dayLabels,
    cumulativeUsed: cumulativeUsed,
    remainingByDay:
        remainingByDay ??
        [
          for (final c in cumulativeUsed)
            (totalEstimate - c).clamp(0.0, totalEstimate),
        ],
    totalEstimate: totalEstimate,
    sprintName: 'Sprint 1',
    totalUsed: totalUsed,
    totalRemaining: totalRemaining,
    progressPercent: totalEstimate == 0
        ? 0
        : (totalUsed / totalEstimate * 100).clamp(0.0, 100.0),
    members: members,
  );
}

class _MiniLegend extends StatelessWidget {
  const _MiniLegend({
    required this.color,
    required this.label,
    this.dashed = false,
  });

  final Color color;
  final String label;
  final bool dashed;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dashed)
          Row(
            children: [
              for (var i = 0; i < 3; i++) ...[
                Container(width: 6, height: 3, color: color),
                if (i < 2) const SizedBox(width: 3),
              ],
            ],
          )
        else
          Container(width: 22, height: 4, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              color: AppColors.muted,
            ),
          ),
        ),
      ],
    );
  }
}

class SprintMetricTile extends StatelessWidget {
  const SprintMetricTile({
    super.key,
    required this.label,
    required this.value,
    required this.bg,
    this.caption,
  });

  final String label;
  final String value;
  final Color bg;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final isAccentBg = bg == AppColors.accentYellow;
    final labelColor = isAccentBg ? AppColors.onAccent : AppColors.mutedStrong;
    final valueColor = isAccentBg ? AppColors.onAccent : AppColors.text;
    return Container(
      width: context.isCompact ? null : 150,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: AppColors.outline, width: 1.5),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: context.isCompact ? 3 : 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w900,
              color: labelColor,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: context.isCompact ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w900,
              color: valueColor,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
          if (caption != null) ...[
            const SizedBox(height: 2),
            Text(
              caption!,
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                color: labelColor,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _BurndownPainter extends CustomPainter {
  const _BurndownPainter({
    required this.dayLabels,
    required this.cumulativeUsed,
    required this.remainingByDay,
    required this.totalEstimate,
  });

  final List<String> dayLabels;
  final List<double> cumulativeUsed;
  final List<double> remainingByDay;
  final double totalEstimate;

  static const double _leftPad = 56;
  static const double _rightPad = 18;
  static const double _topPad = 22;
  static const double _bottomPad = 44;
  static const int _yDivisions = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final chartW = size.width - _leftPad - _rightPad;
    final chartH = size.height - _topPad - _bottomPad;
    if (chartW <= 0 || chartH <= 0) return;

    final maxValue = math.max(totalEstimate, 1.0);
    final n = dayLabels.length;
    if (n == 0) return;

    // Posición 0 = inicio del sprint; posición k = final del día k (1…n).
    double x(int k) => _leftPad + chartW * k / n;
    double y(double v) => _topPad + chartH * (1 - v / maxValue);
    double remainingAt(int i) =>
        (i < remainingByDay.length ? remainingByDay[i] : 0.0).clamp(
          0.0,
          maxValue,
        );

    final axisPaint = Paint()
      ..color = AppColors.outline
      ..strokeWidth = 1.5;

    // Cuadrícula horizontal con valores en horas (0 … estimación total).
    for (var k = 0; k <= _yDivisions; k++) {
      final v = maxValue * k / _yDivisions;
      final yy = y(v);
      canvas.drawLine(
        Offset(_leftPad, yy),
        Offset(_leftPad + chartW, yy),
        Paint()
          ..color = AppColors.muted.withValues(alpha: 0.28)
          ..strokeWidth = 1,
      );
      final tp = _layoutText(
        formatBurndownHours(v),
        size: 10,
        color: AppColors.muted,
      );
      tp.paint(canvas, Offset(_leftPad - 6 - tp.width, yy - tp.height / 2));
    }

    // Ejes.
    canvas.drawLine(
      Offset(_leftPad, _topPad),
      Offset(_leftPad, _topPad + chartH),
      axisPaint,
    );
    canvas.drawLine(
      Offset(_leftPad, _topPad + chartH),
      Offset(_leftPad + chartW, _topPad + chartH),
      axisPaint,
    );

    // Línea ideal: de totalEstimate al inicio a 0 al final del último día,
    // en n pasos iguales (discontinua).
    _drawDashedLine(
      canvas,
      Offset(x(0), y(burndownIdealRemaining(totalEstimate, n, 0))),
      Offset(x(n), y(burndownIdealRemaining(totalEstimate, n, n))),
      Paint()
        ..color = AppColors.muted
        ..strokeWidth = 2.5
        ..style = PaintingStyle.stroke,
    );

    // Línea real: horas estimadas menos horas imputadas acumuladas. Se dibuja
    // solo hasta el último día con horas imputadas para no sugerir que el
    // trabajo se detuvo en los días que todavía no tienen registro.
    final lastLogged = burndownLastLoggedDay(cumulativeUsed, n);
    final lastDrawn = lastLogged < 0 ? 0 : lastLogged;
    final realPath = Path()..moveTo(x(0), y(totalEstimate));
    for (var i = 0; i <= lastDrawn; i++) {
      realPath.lineTo(x(i + 1), y(remainingAt(i)));
    }
    canvas.drawPath(
      realPath,
      Paint()
        ..color = AppColors.accentBlue
        ..strokeWidth = 3.5
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // Punto de partida (inicio del sprint, antes del primer día).
    final start = Offset(x(0), y(totalEstimate));
    canvas.drawCircle(start, 4, Paint()..color = AppColors.surface);
    canvas.drawCircle(
      start,
      4,
      Paint()
        ..color = AppColors.accentBlue
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
    for (var i = 0; i <= lastDrawn; i++) {
      if (lastLogged < 0) break;
      final center = Offset(x(i + 1), y(remainingAt(i)));
      final isLast = i == lastDrawn && lastLogged >= 0;
      canvas.drawCircle(
        center,
        isLast ? 6 : 4,
        Paint()..color = AppColors.accentBlue,
      );
      canvas.drawCircle(
        center,
        isLast ? 6 : 4,
        Paint()
          ..color = AppColors.outline
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
    }

    // Valor del último punto real («faltan 12h»).
    if (lastLogged >= 0) {
      final tp = _layoutText(
        'Faltan ${formatBurndownHours(remainingAt(lastLogged))}',
        size: 10.5,
        color: AppColors.text,
        weight: FontWeight.w900,
      );
      final px = x(lastLogged + 1);
      final py = y(remainingAt(lastLogged));
      var dx = px - tp.width / 2;
      dx = dx.clamp(_leftPad + 2, size.width - tp.width - 2);
      final above = py - tp.height - 10 >= 0;
      tp.paint(canvas, Offset(dx, above ? py - tp.height - 9 : py + 9));
    }

    // Etiquetas de días (se espacian si no caben) con su marca en el eje.
    final slot = chartW / n;
    final step = math.max(1, (44 / slot).ceil());
    for (var k = 0; k <= n; k++) {
      canvas.drawLine(
        Offset(x(k), _topPad + chartH),
        Offset(x(k), _topPad + chartH + 4),
        axisPaint,
      );
      if (k % step != 0) continue;
      final tp = _layoutText(
        k == 0 ? 'Inicio' : dayLabels[k - 1],
        size: 10,
        color: AppColors.text,
      );
      var dx = x(k) - tp.width / 2;
      dx = dx.clamp(0.0, size.width - tp.width);
      tp.paint(canvas, Offset(dx, _topPad + chartH + 6));
    }

    // Títulos de ejes.
    final xTitle = _layoutText(
      'Días del sprint',
      size: 10,
      color: AppColors.muted,
      weight: FontWeight.w900,
    );
    xTitle.paint(
      canvas,
      Offset(_leftPad + (chartW - xTitle.width) / 2, size.height - 14),
    );
    final yTitle = _layoutText(
      'Horas que faltan',
      size: 10,
      color: AppColors.muted,
      weight: FontWeight.w900,
    );
    canvas.save();
    canvas.translate(2, _topPad + (chartH + yTitle.width) / 2);
    canvas.rotate(-math.pi / 2);
    yTitle.paint(canvas, Offset.zero);
    canvas.restore();
  }

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    const dash = 8.0;
    const gap = 5.0;
    final total = (b - a).distance;
    if (total == 0) return;
    final dir = (b - a) / total;
    var d = 0.0;
    while (d < total) {
      final end = math.min(d + dash, total);
      canvas.drawLine(a + dir * d, a + dir * end, paint);
      d += dash + gap;
    }
  }

  TextPainter _layoutText(
    String text, {
    required double size,
    required Color color,
    FontWeight weight = FontWeight.w800,
  }) {
    return TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: size, fontWeight: weight, color: color),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
  }

  @override
  bool shouldRepaint(covariant _BurndownPainter oldDelegate) {
    return oldDelegate.totalEstimate != totalEstimate ||
        oldDelegate.cumulativeUsed.length != cumulativeUsed.length ||
        oldDelegate.dayLabels.length != dayLabels.length ||
        !listEquals(oldDelegate.cumulativeUsed, cumulativeUsed) ||
        !listEquals(oldDelegate.remainingByDay, remainingByDay) ||
        !listEquals(oldDelegate.dayLabels, dayLabels);
  }
}

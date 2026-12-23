import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import 'academic_models.dart';
import 'evaluation_dates.dart';

/// Calendario mensual de las evaluaciones de UN curso (5_2_2).
///
/// Es un widget de presentación: recibe el árbol de notas ya cargado
/// (GET /subjects/:id/grades) y delega las acciones en callbacks, así la
/// pantalla dueña decide cómo persistir (PATCH/POST) y recargar.
class CourseEvaluationsCalendar extends StatefulWidget {
  const CourseEvaluationsCalendar({
    super.key,
    required this.nodes,
    required this.onScheduleOnDay,
    required this.onEditDate,
    required this.onClearDate,
    this.today,
  });

  final List<AcademicGradeNode> nodes;

  /// Programar (crear o asignar) una evaluación en el día elegido.
  final ValueChanged<DateTime> onScheduleOnDay;

  /// Cambiar la fecha de una evaluación existente.
  final ValueChanged<AcademicGrade> onEditDate;

  /// Dejar una evaluación sin fecha.
  final ValueChanged<AcademicGrade> onClearDate;

  /// Inyectable para tests; por defecto, hoy.
  final DateTime? today;

  @override
  State<CourseEvaluationsCalendar> createState() =>
      _CourseEvaluationsCalendarState();
}

class _CourseEvaluationsCalendarState extends State<CourseEvaluationsCalendar> {
  late DateTime _month;
  late DateTime _selectedDay;

  DateTime get _today => dateOnly(widget.today ?? DateTime.now());

  @override
  void initState() {
    super.initState();
    _selectedDay = _today;
    _month = DateTime(_today.year, _today.month);
  }

  void _shiftMonth(int delta) {
    setState(() => _month = DateTime(_month.year, _month.month + delta));
  }

  void _goToday() {
    setState(() {
      _selectedDay = _today;
      _month = DateTime(_today.year, _today.month);
    });
  }

  @override
  Widget build(BuildContext context) {
    final byDay = groupEvaluationsByDay(widget.nodes);
    final undated = undatedEvaluations(widget.nodes).length;
    final selectedEvaluations = byDay[_selectedDay] ?? const <AcademicGrade>[];

    return NeobrutalistCard(
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MonthHeader(
            label:
                '${kMonthNamesEs[_month.month - 1].toUpperCase()} ${_month.year}',
            onPrevious: () => _shiftMonth(-1),
            onNext: () => _shiftMonth(1),
            onToday: _goToday,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          _MonthGrid(
            month: _month,
            today: _today,
            selectedDay: _selectedDay,
            countByDay: {
              for (final entry in byDay.entries) entry.key: entry.value.length,
            },
            onSelect: (day) => setState(() => _selectedDay = day),
          ),
          if (undated > 0) ...[
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              undated == 1
                  ? '1 evaluación sin fecha'
                  : '$undated evaluaciones sin fecha',
              key: const ValueKey('evaluations-calendar-undated'),
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 12,
                color: AppColors.mutedStrong,
              ),
            ),
          ],
          const SizedBox(height: AppDimens.spaceMd),
          Divider(
            color: AppColors.border,
            thickness: AppDimens.borderWidth,
            height: 1,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          _DayDetail(
            day: _selectedDay,
            evaluations: selectedEvaluations,
            onSchedule: () => widget.onScheduleOnDay(_selectedDay),
            onEditDate: widget.onEditDate,
            onClearDate: widget.onClearDate,
          ),
        ],
      ),
    );
  }
}

class _MonthHeader extends StatelessWidget {
  const _MonthHeader({
    required this.label,
    required this.onPrevious,
    required this.onNext,
    required this.onToday,
  });

  final String label;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onToday;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        NeobrutalistIconButton(
          key: const ValueKey('evaluations-calendar-prev'),
          icon: Icons.chevron_left_rounded,
          tooltip: 'Mes anterior',
          onPressed: onPrevious,
        ),
        Expanded(
          child: Text(
            label,
            key: const ValueKey('evaluations-calendar-month'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 14,
              letterSpacing: 0.6,
              color: AppColors.text,
            ),
          ),
        ),
        NeobrutalistIconButton(
          key: const ValueKey('evaluations-calendar-today'),
          icon: Icons.today_rounded,
          tooltip: 'Ir a hoy',
          onPressed: onToday,
        ),
        const SizedBox(width: AppDimens.spaceXs),
        NeobrutalistIconButton(
          key: const ValueKey('evaluations-calendar-next'),
          icon: Icons.chevron_right_rounded,
          tooltip: 'Mes siguiente',
          onPressed: onNext,
        ),
      ],
    );
  }
}

class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.month,
    required this.today,
    required this.selectedDay,
    required this.countByDay,
    required this.onSelect,
  });

  final DateTime month;
  final DateTime today;
  final DateTime selectedDay;
  final Map<DateTime, int> countByDay;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final cells = monthGridDays(month);
    final weeks = [
      for (var i = 0; i < cells.length; i += 7) cells.sublist(i, i + 7),
    ];
    return Column(
      children: [
        Row(
          children: [
            for (final label in kWeekdayShortEs)
              Expanded(
                child: Center(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 11,
                      color: AppColors.mutedStrong,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceXs),
        for (final week in weeks)
          Row(
            children: [
              for (final day in week)
                Expanded(
                  child: day == null
                      ? const SizedBox(height: 44)
                      : _DayCell(
                          day: day,
                          count: countByDay[day] ?? 0,
                          isToday: day == today,
                          isSelected: day == selectedDay,
                          onTap: () => onSelect(day),
                        ),
                ),
            ],
          ),
      ],
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.day,
    required this.count,
    required this.isToday,
    required this.isSelected,
    required this.onTap,
  });

  final DateTime day;
  final int count;
  final bool isToday;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasEvaluations = count > 0;
    final background = isSelected
        ? AppColors.primary
        : hasEvaluations
        ? AppColors.accentYellow
        : Colors.transparent;
    final foreground = isSelected
        ? AppColors.onPrimary
        : hasEvaluations
        ? AppColors.onAccent
        : AppColors.text;

    return Semantics(
      button: true,
      selected: isSelected,
      label:
          '${formatLongDayEs(day)}'
          '${hasEvaluations ? ', $count evaluaciones' : ''}',
      child: InkWell(
        key: ValueKey('evaluations-calendar-day-${formatIsoDate(day)}'),
        onTap: onTap,
        child: Container(
          height: 44,
          margin: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: background,
            border: Border.all(
              color: isToday || isSelected || hasEvaluations
                  ? AppColors.outline
                  : AppColors.border.withValues(alpha: 0.35),
              width: isToday ? AppDimens.borderWidthThick : 1.5,
            ),
          ),
          // La celda no crece con el texto: más grande, el contador se montaba
          // sobre el número.
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.4,
            child: Stack(
              children: [
                Center(
                  child: Text(
                    '${day.day}',
                    style: TextStyle(
                      fontWeight: hasEvaluations || isToday
                          ? FontWeight.w900
                          : FontWeight.w700,
                      fontSize: 13,
                      color: foreground,
                    ),
                  ),
                ),
                if (hasEvaluations)
                  Positioned(
                    right: 3,
                    top: 2,
                    child: Text(
                      '$count',
                      key: ValueKey(
                        'evaluations-calendar-count-${formatIsoDate(day)}',
                      ),
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 9,
                        color: foreground,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DayDetail extends StatelessWidget {
  const _DayDetail({
    required this.day,
    required this.evaluations,
    required this.onSchedule,
    required this.onEditDate,
    required this.onClearDate,
  });

  final DateTime day;
  final List<AcademicGrade> evaluations;
  final VoidCallback onSchedule;
  final ValueChanged<AcademicGrade> onEditDate;
  final ValueChanged<AcademicGrade> onClearDate;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          formatLongDayEs(day).toUpperCase(),
          key: const ValueKey('evaluations-calendar-selected-day'),
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 12.5,
            letterSpacing: 0.4,
            color: AppColors.text,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        if (evaluations.isEmpty)
          Text(
            'Sin evaluaciones este día.',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
              color: AppColors.muted,
            ),
          )
        else
          for (final grade in evaluations)
            _EvaluationTile(
              grade: grade,
              onEditDate: () => onEditDate(grade),
              onClearDate: () => onClearDate(grade),
            ),
        const SizedBox(height: AppDimens.spaceMd),
        Align(
          alignment: Alignment.centerLeft,
          child: NeobrutalistButton(
            key: const ValueKey('evaluations-calendar-schedule'),
            label: 'Programar evaluación',
            icon: Icons.event_available_rounded,
            variant: NeobrutalistButtonVariant.accent,
            onPressed: onSchedule,
          ),
        ),
      ],
    );
  }
}

/// Etiqueta corta del estado de una evaluación para el detalle del día.
String evaluationStatusLabel(AcademicGrade grade) {
  final score = grade.score;
  if (score != null) return 'Nota ${(score / 10).toStringAsFixed(1)}';
  return switch (grade.status) {
    'excused' => 'Justificada',
    'missing' => 'No rendida',
    'graded' => 'Registrada',
    _ => 'Pendiente',
  };
}

class _EvaluationTile extends StatelessWidget {
  const _EvaluationTile({
    required this.grade,
    required this.onEditDate,
    required this.onClearDate,
  });

  final AcademicGrade grade;
  final VoidCallback onEditDate;
  final VoidCallback onClearDate;

  @override
  Widget build(BuildContext context) {
    final graded = grade.score != null;
    return Container(
      margin: const EdgeInsets.only(bottom: AppDimens.spaceSm),
      padding: const EdgeInsets.all(AppDimens.spaceSm),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${grade.parentGradeId != null ? '↳ ' : ''}${grade.name}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceXs),
                Wrap(
                  spacing: AppDimens.spaceSm,
                  runSpacing: AppDimens.spaceXs,
                  children: [
                    NeobrutalistBadge(
                      label:
                          'Ponderación ${(grade.weight * 100).toStringAsFixed(0)}%',
                      tone: NeobrutalistTone.neutral,
                      compact: true,
                    ),
                    NeobrutalistBadge(
                      label: evaluationStatusLabel(grade),
                      tone: graded
                          ? NeobrutalistTone.success
                          : NeobrutalistTone.pending,
                      compact: true,
                    ),
                  ],
                ),
              ],
            ),
          ),
          NeobrutalistIconButton(
            key: ValueKey('evaluations-calendar-edit-${grade.id}'),
            icon: Icons.edit_calendar_rounded,
            tooltip: 'Cambiar fecha',
            onPressed: onEditDate,
          ),
          const SizedBox(width: AppDimens.spaceXs),
          NeobrutalistIconButton(
            key: ValueKey('evaluations-calendar-clear-${grade.id}'),
            icon: Icons.event_busy_rounded,
            tooltip: 'Quitar fecha',
            onPressed: onClearDate,
          ),
        ],
      ),
    );
  }
}

/// Resultado del diálogo "Programar evaluación": asignar la fecha a una
/// evaluación existente sin fecha, o crear una nueva ya fechada.
class ScheduleEvaluationResult {
  const ScheduleEvaluationResult.existing(AcademicGrade this.existing)
    : name = null,
      weight = null;

  const ScheduleEvaluationResult.create({
    required String this.name,
    required double this.weight,
  }) : existing = null;

  final AcademicGrade? existing;
  final String? name;

  /// Fracción 0..1, como la espera el backend.
  final double? weight;
}

/// Diálogo para programar una evaluación en [day]. Si hay evaluaciones sin
/// fecha, ofrece asignar una de ellas; siempre permite crear una nueva.
/// [usedWeight] es la suma (0..1) de las ponderaciones tope del curso, para
/// no superar el 100% al crear.
class ScheduleEvaluationDialog extends StatefulWidget {
  const ScheduleEvaluationDialog({
    super.key,
    required this.day,
    required this.undated,
    required this.usedWeight,
  });

  final DateTime day;
  final List<AcademicGrade> undated;
  final double usedWeight;

  @override
  State<ScheduleEvaluationDialog> createState() =>
      _ScheduleEvaluationDialogState();
}

class _ScheduleEvaluationDialogState extends State<ScheduleEvaluationDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _weightCtrl = TextEditingController();
  late bool _createNew = widget.undated.isEmpty;
  AcademicGrade? _picked;

  double get _remainingPct =>
      ((1 - widget.usedWeight) * 100).clamp(0, 100).toDouble();

  @override
  void dispose() {
    _nameCtrl.dispose();
    _weightCtrl.dispose();
    super.dispose();
  }

  String? _validateWeight(String? raw) {
    final pct = double.tryParse((raw ?? '').trim().replaceAll(',', '.'));
    if (pct == null) return 'Ingresa un porcentaje';
    if (pct <= 0 || pct > 100) return 'Debe ser mayor a 0 y hasta 100';
    // Margen de redondeo para sumas como 33.3 + 33.3 + 33.4.
    if (pct > _remainingPct + 0.05) {
      return 'Supera el 100% (disponible ${_remainingPct.toStringAsFixed(0)}%)';
    }
    return null;
  }

  void _submit() {
    if (!_createNew) {
      final picked = _picked;
      if (picked == null) return;
      Navigator.of(context).pop(ScheduleEvaluationResult.existing(picked));
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final pct = double.parse(_weightCtrl.text.trim().replaceAll(',', '.'));
    Navigator.of(context).pop(
      ScheduleEvaluationResult.create(
        name: _nameCtrl.text.trim(),
        weight: double.parse((pct / 100).toStringAsFixed(3)),
      ),
    );
  }

  TextStyle get _labelStyle => TextStyle(
    fontWeight: FontWeight.w900,
    fontSize: 12,
    letterSpacing: 0.5,
    color: AppColors.text,
  );

  InputDecoration _decoration(String hint) => InputDecoration(
    hintText: hint,
    filled: true,
    fillColor: AppColors.bg,
    isDense: true,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppDimens.radius),
      borderSide: BorderSide(
        color: AppColors.outline,
        width: AppDimens.borderWidth,
      ),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppDimens.radius),
      borderSide: BorderSide(
        color: AppColors.outline,
        width: AppDimens.borderWidth,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final canSubmit = _createNew || _picked != null;
    final assignExisting = NeobrutalistButton(
      key: const ValueKey('schedule-mode-existing'),
      label: 'Asignar existente',
      variant: _createNew
          ? NeobrutalistButtonVariant.secondary
          : NeobrutalistButtonVariant.primary,
      onPressed: () => setState(() => _createNew = false),
    );
    final createNew = NeobrutalistButton(
      key: const ValueKey('schedule-mode-new'),
      label: 'Nueva evaluación',
      variant: _createNew
          ? NeobrutalistButtonVariant.primary
          : NeobrutalistButtonVariant.secondary,
      onPressed: () => setState(() => _createNew = true),
    );
    return NeobrutalistFormDialog(
      title: Text(
        'PROGRAMAR · ${formatLongDayEs(widget.day).toUpperCase()}',
        style: TextStyle(
          fontWeight: FontWeight.w900,
          fontSize: 14,
          color: AppColors.text,
        ),
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.undated.isNotEmpty) ...[
                  // En el celular no caben uno al lado del otro: van apilados y
                  // del mismo ancho.
                  if (context.isCompact)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        assignExisting,
                        const SizedBox(height: AppDimens.spaceSm),
                        createNew,
                      ],
                    )
                  else
                    Wrap(
                      spacing: AppDimens.spaceSm,
                      runSpacing: AppDimens.spaceSm,
                      children: [assignExisting, createNew],
                    ),
                  const SizedBox(height: AppDimens.spaceMd),
                ],
                if (!_createNew) ...[
                  Text('EVALUACIONES SIN FECHA', style: _labelStyle),
                  const SizedBox(height: AppDimens.spaceSm),
                  for (final grade in widget.undated)
                    InkWell(
                      key: ValueKey('schedule-pick-${grade.id}'),
                      onTap: () => setState(() => _picked = grade),
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: _picked == grade
                              ? AppColors.accentYellow
                              : AppColors.bg,
                          border: Border.all(
                            color: AppColors.outline,
                            width: AppDimens.borderWidth,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _picked == grade
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_off_rounded,
                              size: 18,
                              color: _picked == grade
                                  ? AppColors.onAccent
                                  : AppColors.text,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${grade.parentGradeId != null ? '↳ ' : ''}'
                                '${grade.name} · '
                                '${(grade.weight * 100).toStringAsFixed(0)}%',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                  color: _picked == grade
                                      ? AppColors.onAccent
                                      : AppColors.text,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ] else ...[
                  Text('NOMBRE', style: _labelStyle),
                  const SizedBox(height: 6),
                  TextFormField(
                    key: const ValueKey('schedule-new-name'),
                    controller: _nameCtrl,
                    maxLength: 200,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: AppColors.text,
                    ),
                    decoration: _decoration('Ej. Certamen 2'),
                    validator: (v) => (v ?? '').trim().isEmpty
                        ? 'El nombre es requerido'
                        : null,
                  ),
                  const SizedBox(height: AppDimens.spaceSm),
                  Text('PONDERACIÓN (%)', style: _labelStyle),
                  const SizedBox(height: 6),
                  TextFormField(
                    key: const ValueKey('schedule-new-weight'),
                    controller: _weightCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: AppColors.text,
                    ),
                    decoration: _decoration(
                      'Disponible ${_remainingPct.toStringAsFixed(0)}%',
                    ),
                    validator: _validateWeight,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        NeobrutalistButton(
          label: 'Cancelar',
          variant: NeobrutalistButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
        NeobrutalistButton(
          key: const ValueKey('schedule-submit'),
          label: 'Programar',
          icon: Icons.check_rounded,
          variant: NeobrutalistButtonVariant.accent,
          onPressed: canSubmit ? _submit : null,
        ),
      ],
    );
  }
}

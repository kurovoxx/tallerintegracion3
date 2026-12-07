import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/common_widgets.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';

/// Máximo de filas que se dibujan en la tabla de escala (evita congelar la
/// UI con incrementos muy chicos sobre puntajes muy altos).
const int kScoreScaleMaxRows = 1000;

/// Configuración de una escala de notas por puntaje (estilo chileno):
/// el puntaje de aprobación es `exigencia% * puntajeMax`; bajo ese umbral la
/// nota va lineal de [minGrade] a [passGrade], y sobre él de [passGrade] a
/// [maxGrade].
class ScoreScaleConfig {
  const ScoreScaleConfig({
    required this.maxScore,
    required this.exigency,
    required this.minGrade,
    required this.passGrade,
    required this.maxGrade,
    this.step = 1,
  });

  final double maxScore;

  /// Porcentaje de exigencia (0–100, exclusivo en ambos extremos).
  final double exigency;
  final double minGrade;
  final double passGrade;
  final double maxGrade;

  /// Incremento entre filas de la tabla.
  final double step;

  /// Puntaje mínimo para obtener la nota de aprobación.
  double get passScore => maxScore * exigency / 100;

  /// Devuelve un mensaje de error o `null` si la configuración es válida.
  String? validate() {
    if (maxScore <= 0) return 'El puntaje máximo debe ser mayor a 0.';
    if (exigency <= 0 || exigency >= 100) {
      return 'La exigencia debe estar entre 1% y 99%.';
    }
    if (!(minGrade < passGrade && passGrade < maxGrade)) {
      return 'Debe cumplirse: nota mínima < nota de aprobación < nota máxima.';
    }
    if (step <= 0) return 'El incremento debe ser mayor a 0.';
    return null;
  }

  /// Nota (sin redondear) para un puntaje; se acota a [0, maxScore].
  double rawGradeFor(double score) {
    final s = score.clamp(0.0, maxScore).toDouble();
    final pass = passScore;
    if (s < pass) {
      return minGrade + (passGrade - minGrade) * s / pass;
    }
    return passGrade + (maxGrade - passGrade) * (s - pass) / (maxScore - pass);
  }

  /// Nota redondeada a una décima (half-up, tolerante a error de coma flotante).
  double gradeFor(double score) => roundGrade(rawGradeFor(score));

  /// Puntajes de la tabla: 0, step, 2·step, … y siempre incluye [maxScore].
  List<double> tableScores() {
    final scores = <double>[];
    for (var i = 0; ; i++) {
      final s = _clean(i * step);
      if (s >= maxScore - 1e-9 || scores.length >= kScoreScaleMaxRows) break;
      scores.add(s);
    }
    scores.add(maxScore);
    return scores;
  }

  /// Cantidad de filas que tendría la tabla completa (sin tope).
  int get fullRowCount => (maxScore / step).ceil() + 1;
}

/// Redondeo half-up a una décima. El epsilon solo corrige artefactos de
/// coma flotante (p. ej. 3.95 representado como 3.94999…).
double roundGrade(double value) {
  return ((value * 10) + 0.5 + 1e-9).floorToDouble() / 10;
}

double _clean(double v) => double.parse(v.toStringAsFixed(6));

String formatScore(double v) {
  final fixed = v.toStringAsFixed(2);
  return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
}

double? _parse(String raw) {
  final normalized = raw.trim().replaceAll(',', '.');
  if (normalized.isEmpty) return null;
  return double.tryParse(normalized);
}

final RegExp _inputRegex = RegExp(r'^\d{0,5}([.,]\d{0,2})?$');

/// Calculadora de escala de notas por puntaje: puntaje máximo, exigencia,
/// nota mínima / aprobación / máxima e incremento → tabla puntaje-nota y
/// conversión del puntaje obtenido. Cálculo 100% local.
class ScoreScaleCalculator extends StatefulWidget {
  const ScoreScaleCalculator({super.key});

  @override
  State<ScoreScaleCalculator> createState() => _ScoreScaleCalculatorState();
}

class _ScoreScaleCalculatorState extends State<ScoreScaleCalculator> {
  final _maxScore = TextEditingController(text: '100');
  final _exigency = TextEditingController(text: '60');
  final _minGrade = TextEditingController(text: '1.0');
  final _passGrade = TextEditingController(text: '4.0');
  final _maxGrade = TextEditingController(text: '7.0');
  final _step = TextEditingController(text: '1');
  final _score = TextEditingController();

  @override
  void dispose() {
    for (final c in [
      _maxScore,
      _exigency,
      _minGrade,
      _passGrade,
      _maxGrade,
      _step,
      _score,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _reset() {
    setState(() {
      _maxScore.text = '100';
      _exigency.text = '60';
      _minGrade.text = '1.0';
      _passGrade.text = '4.0';
      _maxGrade.text = '7.0';
      _step.text = '1';
      _score.clear();
    });
  }

  /// Config parseada o mensaje de error.
  ({ScoreScaleConfig? config, String? error}) _readConfig() {
    final values = [
      _parse(_maxScore.text),
      _parse(_exigency.text),
      _parse(_minGrade.text),
      _parse(_passGrade.text),
      _parse(_maxGrade.text),
      _parse(_step.text),
    ];
    if (values.any((v) => v == null)) {
      return (config: null, error: 'Completa todos los campos de la escala.');
    }
    final config = ScoreScaleConfig(
      maxScore: values[0]!,
      exigency: values[1]!,
      minGrade: values[2]!,
      passGrade: values[3]!,
      maxGrade: values[4]!,
      step: values[5]!,
    );
    final error = config.validate();
    return (config: error == null ? config : null, error: error);
  }

  @override
  Widget build(BuildContext context) {
    final read = _readConfig();
    final config = read.config;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildParameters(),
        const SizedBox(height: AppDimens.spaceLg),
        if (config == null)
          _ErrorBanner(message: read.error ?? 'Revisa los datos.')
        else ...[
          _buildScoreResult(config),
          const SizedBox(height: AppDimens.spaceXl),
          _buildTable(config),
        ],
        const SizedBox(height: AppDimens.spaceLg),
        Align(
          alignment: Alignment.centerLeft,
          child: NeobrutalistButton(
            label: 'Reset',
            icon: Icons.restart_alt_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: _reset,
          ),
        ),
      ],
    );
  }

  Widget _buildParameters() {
    void changed() => setState(() {});
    final fields = <Widget>[
      _LabeledInput(
        label: 'PUNTAJE MÁXIMO',
        controller: _maxScore,
        hint: '100',
        fieldKey: const ValueKey('scale-max-score'),
        onChanged: changed,
      ),
      _LabeledInput(
        label: 'EXIGENCIA (%)',
        controller: _exigency,
        hint: '60',
        fieldKey: const ValueKey('scale-exigency'),
        onChanged: changed,
      ),
      _LabeledInput(
        label: 'NOTA MÍNIMA',
        controller: _minGrade,
        hint: '1.0',
        fieldKey: const ValueKey('scale-min-grade'),
        onChanged: changed,
      ),
      _LabeledInput(
        label: 'NOTA APROBACIÓN',
        controller: _passGrade,
        hint: '4.0',
        fieldKey: const ValueKey('scale-pass-grade'),
        onChanged: changed,
      ),
      _LabeledInput(
        label: 'NOTA MÁXIMA',
        controller: _maxGrade,
        hint: '7.0',
        fieldKey: const ValueKey('scale-max-grade'),
        onChanged: changed,
      ),
      _LabeledInput(
        label: 'INCREMENTO',
        controller: _step,
        hint: '1',
        fieldKey: const ValueKey('scale-step'),
        onChanged: changed,
      ),
    ];

    return NeobrutalistCard(
      title: 'ESCALA DE NOTAS',
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= 840
              ? 6
              : constraints.maxWidth >= 420
              ? 3
              : 2;
          final width =
              (constraints.maxWidth - AppDimens.spaceMd * (columns - 1)) /
              columns;
          return Wrap(
            spacing: AppDimens.spaceMd,
            runSpacing: AppDimens.spaceMd,
            children: [
              for (final f in fields) SizedBox(width: width, child: f),
            ],
          );
        },
      ),
    );
  }

  Widget _buildScoreResult(ScoreScaleConfig config) {
    final score = _parse(_score.text);
    final outOfRange = score != null && (score < 0 || score > config.maxScore);
    final grade = score != null && !outOfRange ? config.gradeFor(score) : null;
    final passed = grade != null && grade >= config.passGrade;

    final Color bg;
    final Color fg;
    if (grade == null) {
      bg = AppColors.surface;
      fg = AppColors.text;
    } else if (passed) {
      bg = AppColors.accentYellow;
      fg = AppColors.text;
    } else {
      bg = AppColors.errorDeep;
      fg = AppColors.surface;
    }

    final input = _LabeledInput(
      label: 'PUNTAJE OBTENIDO',
      controller: _score,
      hint: 'Ej: ${formatScore(config.passScore)}',
      fieldKey: const ValueKey('scale-score'),
      onChanged: () => setState(() {}),
    );

    final String message;
    if (outOfRange) {
      message = 'El puntaje debe estar entre 0 y ${formatScore(config.maxScore)}.';
    } else if (grade == null) {
      message = 'Ingresa tu puntaje para ver la nota.';
    } else if (passed) {
      message =
          'Aprobado (nota de aprobación '
          '${config.passGrade.toStringAsFixed(1)}).';
    } else {
      message =
          'Reprobado: te faltan '
          '${formatScore(config.passScore - score!)} pts para aprobar.';
    }

    final result = Container(
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidthThick,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.dialog,
      ),
      child: Column(
        children: [
          Text(
            'NOTA',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.6,
              color: fg,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            grade != null ? grade.toStringAsFixed(1) : '—',
            key: const ValueKey('scale-result-grade'),
            style: TextStyle(
              fontSize: 52,
              fontWeight: FontWeight.w900,
              height: 1,
              color: fg,
            ),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: fg,
              height: 1.35,
            ),
          ),
        ],
      ),
    );

    final passInfo = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(color: AppColors.border, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Row(
        children: [
          Icon(Icons.flag_rounded, size: 18, color: AppColors.text),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'PUNTAJE PARA APROBAR (${config.passGrade.toStringAsFixed(1)})',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Text(
            '${formatScore(config.passScore)} / ${formatScore(config.maxScore)}',
            key: const ValueKey('scale-pass-score'),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
        ],
      ),
    );

    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [input, const SizedBox(height: AppDimens.spaceMd), passInfo],
    );

    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [left, const SizedBox(height: AppDimens.spaceMd), result],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: left),
        const SizedBox(width: AppDimens.spaceLg),
        Expanded(child: result),
      ],
    );
  }

  Widget _buildTable(ScoreScaleConfig config) {
    final scores = config.tableScores();
    final truncated = config.fullRowCount > scores.length;
    final current = _parse(_score.text);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'TABLA PUNTAJE → NOTA',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 13,
            letterSpacing: 0.4,
            color: AppColors.text,
          ),
        ),
        const SizedBox(height: AppDimens.spaceXs),
        Text(
          truncated
              ? 'Mostrando las primeras ${scores.length - 1} filas y el '
                    'puntaje máximo. Aumenta el incremento para ver la tabla '
                    'completa.'
              : 'Rojo: reprobado · Azul: aprobado.',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 11.5,
            color: AppColors.mutedStrong,
          ),
        ),
        const SizedBox(height: AppDimens.spaceMd),
        LayoutBuilder(
          builder: (context, constraints) {
            const minCell = 118.0;
            final columns = (constraints.maxWidth / (minCell + 6))
                .floor()
                .clamp(1, 10);
            final width =
                (constraints.maxWidth - 6 * (columns - 1)) / columns;
            return Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final s in scores)
                  SizedBox(
                    width: width,
                    child: _ScaleCell(
                      score: s,
                      grade: config.gradeFor(s),
                      passed: config.gradeFor(s) >= config.passGrade,
                      highlighted:
                          current != null && (current - s).abs() < 1e-9,
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _LabeledInput extends StatelessWidget {
  const _LabeledInput({
    required this.label,
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.fieldKey,
  });

  final String label;
  final TextEditingController controller;
  final String hint;
  final VoidCallback onChanged;
  final Key? fieldKey;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.4,
            color: AppColors.mutedStrong,
          ),
        ),
        const SizedBox(height: AppDimens.spaceXs),
        TextField(
          key: fieldKey,
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(_inputRegex)],
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 13,
            color: AppColors.text,
          ),
          decoration: appInputDecoration(hint).copyWith(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: AppDimens.spaceSm + AppDimens.borderWidth,
            ),
            hintStyle: TextStyle(
              color: AppColors.muted,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
          onChanged: (_) => onChanged(),
        ),
      ],
    );
  }
}

class _ScaleCell extends StatelessWidget {
  const _ScaleCell({
    required this.score,
    required this.grade,
    required this.passed,
    required this.highlighted,
  });

  final double score;
  final double grade;
  final bool passed;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final gradeColor = highlighted
        ? AppColors.text
        : (passed ? AppColors.accentBlueDeep : AppColors.errorDeep);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceSm,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: highlighted ? AppColors.accentYellow : AppColors.surface,
        border: Border.all(
          color: highlighted ? AppColors.outline : AppColors.border,
          width: highlighted ? AppDimens.borderWidth : 1.5,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              formatScore(score),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
          ),
          Text(
            grade.toStringAsFixed(1),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              color: gradeColor,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(color: AppColors.error, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, size: 18, color: AppColors.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: AppColors.error,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

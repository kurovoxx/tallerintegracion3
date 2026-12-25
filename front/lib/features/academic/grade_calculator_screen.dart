import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/common_widgets.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/section_header.dart';
import 'academic_api.dart';
import 'academic_mappers.dart';
import 'academic_models.dart';
import 'grade_scale.dart';
import 'score_scale_calculator.dart';

enum _ResultState { none, success, reached, invalid }

const double _passingGrade = 4.0;

/// Redondeo half-up para mostrar resultados a una décima.
double roundHalfUp(double value, int decimals) {
  final factor = math.pow(10, decimals).toDouble();
  return (value * factor + 0.5).floorToDouble() / factor;
}

/// Conversión para el futuro contrato academic.grades.score (10-70).
int toRawScore(double uiScore) {
  return roundHalfUp(uiScore * 10, 0).round().clamp(10, 70);
}

double fromRawScore(int rawScore) => rawScore / 10;

/// Nota de un campo en escala 1–7 (la que usa el cálculo), a partir del
/// canónico 10–70: "40", "4", "4.0" y "4,0" dan exactamente 4.0. null si el
/// campo está vacío, a medias o es inválido (nunca se convierte en cero).
double? _scoreOf(TextEditingController c) => parseGradeInput(c.text).ui;

/// Canónico 10–70 de un campo (lo que se guarda en Academic) o null.
int? _rawOf(TextEditingController c) => parseGradeInput(c.text).raw;

double? _parseNumber(String raw) {
  final normalized = raw.trim().replaceAll(',', '.');
  if (normalized.isEmpty) return null;
  return double.tryParse(normalized);
}

/// Nota del padre calculada como promedio ponderado de sus subnotas:
/// nota_padre = sum(subnota_i * subpeso_i) / sum(subpeso_i).
double? _computedParentNote(_GradeItem parent) {
  var sumScore = 0.0;
  var sumWeight = 0.0;
  for (final child in parent.children) {
    final score = _scoreOf(child.scoreController);
    final weight = (_parseNumber(child.weightController.text) ?? 0)
        .clamp(0.0, 100.0)
        .toDouble();
    if (score != null) {
      sumScore += score * weight;
      sumWeight += weight;
    }
  }
  if (sumWeight == 0) return null;
  return sumScore / sumWeight;
}

final RegExp _numberRegex = RegExp(r'^\d{0,3}([.,]\d{0,2})?$');

/// Campos de nota: solo dígitos y separadores; el formato y el rango los
/// valida [parseGradeInput] con un mensaje (no se bloquea en silencio).
final RegExp _gradeCharsRegex = RegExp(r'^[0-9.,]{0,6}$');

/// Comunica a los campos de nota con la calculadora sin pasar callbacks por
/// cada tarjeta: al confirmar un campo (pierde el foco o Enter) se detecta
/// o aplica la escala; al escribir, se recuerda el campo pendiente.
class _GradeFieldScope extends InheritedWidget {
  const _GradeFieldScope({
    required this.onCommit,
    required this.onEdit,
    required this.register,
    required this.unregister,
    required super.child,
  });

  final ValueChanged<TextEditingController> onCommit;
  final ValueChanged<TextEditingController> onEdit;
  final void Function(TextEditingController, FocusNode) register;
  final void Function(TextEditingController, FocusNode) unregister;

  static _GradeFieldScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_GradeFieldScope>();

  @override
  bool updateShouldNotify(_GradeFieldScope oldWidget) => false;
}

class _GradeItem {
  _GradeItem({required this.id})
    : scoreController = TextEditingController(),
      weightController = TextEditingController(),
      children = [];

  final String id;
  final TextEditingController scoreController;
  final TextEditingController weightController;
  List<_GradeItem> children;

  /// Nivel de confianza 1/2/3 (default 2 = Media) para el reparto.
  int confidence = 2;

  /// Nombre backend preservado al hidratar (para guardar sin renombrar).
  String? backendName;

  /// ID de la nota en Academic (null = fila nueva o simulador local). Al
  /// guardar, las filas con ID actualizan ese mismo registro (conserva su
  /// fecha programada y sus recordatorios).
  String? backendId;

  /// Estado guardado en Academic (pending/graded/excused/missing). Sin nota,
  /// se conserva al guardar en vez de forzarlo a pending.
  String? backendStatus;

  bool get isSubdivided => children.isNotEmpty;

  void dispose() {
    scoreController.dispose();
    weightController.dispose();
    for (final child in children) {
      child.dispose();
    }
  }
}

class _CalcEntry {
  const _CalcEntry({
    required this.label,
    required this.score,
    required this.weight,
  });

  final String label;
  final double? score;
  final double weight;
}

/// Hoja para el reparto por confianza (tops simples, examen/final o hijas).
class _ConfidenceLeaf {
  const _ConfidenceLeaf({required this.item, required this.entry});

  final _GradeItem item;
  final ConfidenceEntry entry;
}

class GradeCalculatorScreen extends StatefulWidget {
  const GradeCalculatorScreen({
    super.key,
    this.initialCourse,
    this.embedded = false,
    this.onSaved,
    this.dataVersion = 0,
    this.academicApi,
  });

  /// Cliente de Academic inyectable (pruebas). Sin él se crea uno propio.
  final AcademicApi? academicApi;

  /// Materia de la ventana que se usa para hidratar las notas.
  /// Vacío = simulador local sin curso asociado.
  final String? initialCourse;

  /// Embebida en otra ventana (sin Scaffold/scroll/header propios:
  /// los provee el padre).
  final bool embedded;

  /// Se invoca tras un guardado backend exitoso (sin fallos parciales)
  /// para que el padre recargue IDs vivos (rename sobre IDs nuevos).
  final VoidCallback? onSaved;

  /// El padre lo incrementa cuando las notas del ramo cambian fuera de la
  /// calculadora (p. ej. una evaluación creada o reprogramada desde el
  /// calendario del curso). Si no hay ediciones sin guardar, la calculadora
  /// se recarga para mostrar la misma información que el calendario.
  final int dataVersion;

  @override
  State<GradeCalculatorScreen> createState() => _GradeCalculatorScreenState();
}

class _GradeCalculatorScreenState extends State<GradeCalculatorScreen> {
  late final String _selectedCourse;
  final TextEditingController _targetController = TextEditingController(
    text: '4.0',
  );

  /// Estado para modo normal.
  List<_GradeItem> _normalGrades = [];

  /// Estado para modo final + examen.
  _GradeItem? _finalGrade;
  _GradeItem? _exam;
  bool _finalExamMode = false;

  /// Pantalla standalone: muestra la escala por puntaje en vez del
  /// simulador por ponderación (el estado del simulador se conserva).
  bool _scoreScaleMode = false;

  bool _isRedistributing = false;
  _ResultState _resultState = _ResultState.none;
  String? _error;
  double? _average;
  double? _neededPendingGrade;
  bool _isReachable = true;

  /// Fill-back de la calculadora con confianza: ids con nota auto-calculada
  /// + si con ellas se alcanza el objetivo (verde) o no (rojo). Se limpian
  /// al editar (vuelven a negro) vía [_resetResult].
  final Set<String> _calculatedIds = {};
  bool _calcReached = true;

  // Backend Academic: con sesión se hidratan las notas (GET anidados +
  // average) y se persiste el árbol (fan-out de hijas); sin sesión rige
  // el estado local.
  late final AcademicApi _academicApi = widget.academicApi ?? AcademicApi();
  bool _backendMode = false;
  String? _backendSubjectId;
  double? _backendAverage;
  String? _backendAverageStatus;
  String? _backendError;
  bool _isSavingBackend = false;
  bool _isReloading = false;

  /// IDs (tops y subnotas) que se cargaron de Academic: lo que la
  /// calculadora conoce y puede actualizar o eliminar al guardar.
  Set<String> _knownIds = {};

  /// Firma de las filas tal como se cargaron, para saber si hay ediciones
  /// sin guardar antes de recargar por un cambio externo.
  String? _loadedSignature;

  /// 5_4_2: escala de visualización (null = aún no detectada; se muestra en
  /// 1.0–7.0). La fija la primera nota válida confirmada y se reinicia si no
  /// queda ninguna nota válida. Es por instancia: cada ramo abre su propia
  /// calculadora y no arrastra la escala de otro.
  GradeScale? _scale;

  /// El usuario eligió la escala a mano (indicador): no se reinicia sola.
  bool _scalePinned = false;

  /// Último campo de nota editado y aún no confirmado (Calcular/Guardar lo
  /// confirman antes de leer las notas).
  TextEditingController? _pendingCommit;

  @override
  void initState() {
    super.initState();
    _selectedCourse = widget.initialCourse?.trim() ?? '';
    _initializeNormalGrades();
    _loadFromBackend();
  }

  @override
  void didUpdateWidget(covariant GradeCalculatorScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.dataVersion != oldWidget.dataVersion &&
        _backendMode &&
        !_isSavingBackend &&
        !_hasUnsavedChanges) {
      _loadFromBackend();
    }
  }

  bool get _hasUnsavedChanges =>
      _loadedSignature != null && _signature() != _loadedSignature;

  /// Firma compacta de lo que se guardaría (IDs, notas y pesos).
  String _signature() {
    if (_finalExamMode) return 'final-exam-mode';
    // Las notas inválidas no se guardan, pero sí son ediciones pendientes.
    final invalid = _visibleScores()
        .where((f) => parseGradeInput(f.controller.text).blocks)
        .map((f) => f.controller.text)
        .join(',');
    final drafts = _normalDrafts()
        .map(
          (d) =>
              '${d.id}:${d.score}:${d.weight}:${d.status}'
              '[${d.children.map((c) => '${c.id}:${c.score}:${c.weight}:${c.status}').join(',')}]',
        )
        .join('|');
    return '$invalid#$drafts';
  }

  /// Reemplaza las filas por las notas de Academic y recuerda sus IDs.
  void _hydrate(
    List<AcademicGradeNode> nodes,
    String subjectId,
    AcademicAverage? average,
  ) {
    _resetResult();
    _disposeNormalGrades();
    _normalGrades = nodes.map((n) {
      final item = _itemFromGrade(n.grade, 'backend-${n.grade.id}');
      item.children = n.children
          .map((c) => _itemFromGrade(c, 'backend-${c.id}'))
          .toList();
      return item;
    }).toList();
    if (_normalGrades.isEmpty) _initializeNormalGrades();
    _knownIds = {
      for (final n in nodes) ...[n.grade.id, for (final c in n.children) c.id],
    };
    _backendMode = true;
    _backendSubjectId = subjectId;
    _backendAverage = average?.average;
    _backendAverageStatus = average?.status;
    _backendError = null;
    _pendingCommit = null;
    // Se conserva la escala vigente (recarga tras guardar); si ya no hay
    // notas válidas, la detección vuelve a empezar.
    _applyScale();
    _loadedSignature = _signature();
  }

  @override
  void dispose() {
    _targetController.dispose();
    _disposeNormalGrades();
    _finalGrade?.dispose();
    _exam?.dispose();
    if (widget.academicApi == null) _academicApi.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------
  // INITIALIZATION / RESET
  // ---------------------------------------------------------------------

  void _initializeNormalGrades() {
    _disposeNormalGrades();
    _normalGrades = List.generate(
      5,
      (index) => _GradeItem(id: 'normal-$index'),
    );
    _normalGrades.first.weightController.text = '100';
  }

  void _disposeNormalGrades() {
    _pendingCommit = null;
    for (final item in _normalGrades) {
      item.dispose();
    }
    _normalGrades = [];
  }

  void _resetResult() {
    _resultState = _ResultState.none;
    _error = null;
    _average = null;
    _neededPendingGrade = null;
    _isReachable = true;
    _calculatedIds.clear();
    _calcReached = true;
  }

  /// Confianza 1/2/3: invalida el resultado (limpia fill verde/rojo).
  void _changeConfidence(_GradeItem item, int value) {
    if (value < 1 || value > 3 || item.confidence == value) return;
    setState(() {
      item.confidence = value;
      _resetResult();
    });
  }

  Color _scoreColor(String id) {
    if (!_calculatedIds.contains(id)) return AppColors.text;
    return _calcReached ? AppColors.successDeep : AppColors.error;
  }

  void _resetCalculator() {
    setState(() {
      _resetResult();
      _scale = null;
      _scalePinned = false;
      _pendingCommit = null;

      if (_finalExamMode) {
        _finalGrade?.dispose();
        _exam?.dispose();
        _finalGrade = _newItem('final', weight: 70);
        _exam = _newItem('exam', weight: 30);
      } else {
        _initializeNormalGrades();
      }
    });
  }

  _GradeItem _newItem(String id, {double? weight}) {
    final item = _GradeItem(id: id);
    if (weight != null) {
      item.weightController.text = _formatWeight(weight);
    }
    return item;
  }

  // ---------------------------------------------------------------------
  // BACKEND (hidratar + persistir)
  // ---------------------------------------------------------------------

  /// Curso visible -> materia backend (match por nombre, insensible a caso).
  AcademicSubject? _matchSubject(
    List<AcademicSubject> subjects,
    String course,
  ) {
    final want = course.trim().toLowerCase();
    for (final s in subjects) {
      if (s.name.trim().toLowerCase() == want) return s;
    }
    for (final s in subjects) {
      final name = s.name.trim().toLowerCase();
      if (name.contains(want) || want.contains(name)) return s;
    }
    return null;
  }

  _GradeItem _itemFromGrade(AcademicGrade g, String id) {
    final item = _GradeItem(id: id)
      ..backendName = g.name
      ..backendId = g.id
      ..backendStatus = g.status;
    // La nota guardada (10–70) se muestra en la escala vigente sin
    // cambiar su valor: 40 → "4.0" (o "40" si la calculadora usa 10–70).
    final raw = g.score;
    if (raw != null) {
      item.scoreController.text = formatGradeRaw(raw, _displayScale);
    }
    item.weightController.text = _formatWeight(fractionToPercent(g.weight));
    return item;
  }

  /// Hidrata el estado desde GET grades anidados + average. Sin match o sin
  /// sesión: modo local (comportamiento previo).
  ///
  /// Con [manual] (botón "Cargar Notas" en embebida): recarga bajo demanda
  /// que descarta cambios locales; reutiliza el mismo path post-guardado
  /// (entries + lista + promedio vía `onSaved`). Vacío backend → SnackBar
  /// [reloadEmptyMessage] sin tocar lo local. Error (sin sesión/red) →
  /// error visible + SnackBar (el botón reintenta, patrón existente).
  Future<void> _loadFromBackend({bool manual = false}) async {
    if (_selectedCourse.isEmpty) return;
    if (manual) {
      if (_isReloading) return;
      setState(() {
        _isReloading = true;
      });
    }
    AcademicSubject? match;
    List<AcademicGradeNode> nodes = const [];
    AcademicAverage? avg;
    try {
      final malla = await _academicApi.ensureCurriculum();
      final subjects = await _academicApi.listSubjects(malla.id);
      match = _matchSubject(subjects, _selectedCourse);
      if (match == null) {
        if (!mounted) return;
        if (manual) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(reloadEmptyMessage),
              backgroundColor: AppColors.border,
            ),
          );
          return;
        }
        setState(() {
          _backendMode = false;
          _backendSubjectId = null;
          _backendAverage = null;
          _backendAverageStatus = null;
          _backendError = null;
        });
        return;
      }
      nodes = await _academicApi.listGrades(match.id);
      try {
        avg = await _academicApi.getAverage(match.id);
      } catch (_) {
        avg = null;
      }
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      if (manual) {
        setState(() {
          _backendMode = false;
          _backendSubjectId = null;
          _backendAverage = null;
          _backendAverageStatus = null;
          _backendError = e.message;
        });
        showAppErrorDialog(context, message: e.message);
        return;
      }
      setState(() {
        _backendMode = false;
        _backendSubjectId = null;
        _backendAverage = null;
        _backendAverageStatus = null;
        // Sin sesión es el modo local esperado: sin error visible.
        _backendError = e.code == 'no_session' ? null : e.message;
      });
      return;
    } finally {
      if (manual && mounted) {
        setState(() {
          _isReloading = false;
        });
      }
    }
    if (!mounted) return;
    if (manual) {
      if (!hasSavedNotes(nodes)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(reloadEmptyMessage),
            backgroundColor: AppColors.border,
          ),
        );
        return;
      }
      final subjectId = match.id;
      final average = avg;
      setState(() => _hydrate(nodes, subjectId, average));
      // Mismo path post-guardado: recarga lista + promedio en el padre para
      // no desincronizar (recarga fresca, sin duplicados ni IDs viejos).
      final cb = widget.onSaved;
      if (cb != null) cb();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(reloadSuccessMessage),
          backgroundColor: AppColors.border,
        ),
      );
      return;
    }
    final subjectId = match.id;
    setState(() => _hydrate(nodes, subjectId, avg));
  }

  /// Estado al guardar: con nota es graded; sin nota se conserva el estado
  /// guardado (pending/excused/missing) y una fila nueva queda pending.
  String _statusFor(_GradeItem item, int? score) {
    if (score != null) return 'graded';
    final saved = item.backendStatus;
    if (saved == 'excused' || saved == 'missing') return saved!;
    return 'pending';
  }

  /// Estado local -> borradores (pesos %→fracción, notas UI→10–70).
  /// Omite filas nuevas totalmente vacías (sin nota, sin peso y sin hijas);
  /// una fila que ya existe en Academic nunca se omite (sería borrarla sin
  /// que el usuario la quitara).
  List<GradeDraft> _normalDrafts() {
    final out = <GradeDraft>[];
    for (var i = 0; i < _normalGrades.length; i++) {
      final item = _normalGrades[i];
      final score = _rawOf(item.scoreController);
      final weight = percentToFraction(_readWeight(item)) ?? 0;
      final children = <GradeDraft>[];
      for (var j = 0; j < item.children.length; j++) {
        final ch = item.children[j];
        final cs = _rawOf(ch.scoreController);
        final cw = percentToFraction(_readWeight(ch)) ?? 0;
        if (cs == null && cw == 0 && ch.backendId == null) continue;
        children.add(
          GradeDraft(
            id: ch.backendId,
            name: ch.backendName ?? 'SUBNOTA ${j + 1}',
            score: cs,
            weight: cw,
            status: _statusFor(ch, cs),
          ),
        );
      }
      if (score == null &&
          weight == 0 &&
          children.isEmpty &&
          item.backendId == null) {
        continue;
      }
      out.add(
        GradeDraft(
          id: item.backendId,
          name: item.backendName ?? 'NOTA ${i + 1}',
          score: score,
          weight: weight,
          status: _statusFor(item, score),
          children: children,
        ),
      );
    }
    return out;
  }

  /// Ponderación total (en %) de un grupo de filas.
  double _sumWeights(Iterable<_GradeItem> items) =>
      items.fold<double>(0, (sum, item) => sum + _readWeight(item));

  /// Error de ponderaciones que impide guardar: ningún grupo (notas del
  /// ramo o subnotas de una nota) puede superar el 100 %. Un total menor se
  /// permite: hay ramos con evaluaciones todavía sin definir.
  String? _weightErrorForSave() {
    if (_finalExamMode) {
      final items = [?_finalGrade, ?_exam];
      if (_sumWeights(items) > 100.5) {
        return 'Nota final y examen suman más de 100%.';
      }
      return null;
    }
    final total = _sumWeights(_normalGrades);
    if (total > 100.5) {
      return 'Las ponderaciones suman ${_formatWeight(total)}%: no pueden '
          'superar el 100%.';
    }
    for (var i = 0; i < _normalGrades.length; i++) {
      final item = _normalGrades[i];
      if (item.children.isEmpty) continue;
      final sub = _sumWeights(item.children);
      if (sub > 100.5) {
        return 'Las subnotas de ${item.backendName ?? 'NOTA ${i + 1}'} '
            'suman ${_formatWeight(sub)}%: no pueden superar el 100%.';
      }
    }
    return null;
  }

  void _showSaveSnack(String message, {bool error = false}) {
    if (!mounted) return;
    if (error) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.border),
    );
  }

  /// Guarda en Academic actualizando cada nota por su ID (ver
  /// [AcademicApi.syncGradeTree]): una evaluación conserva su fecha, su
  /// estado y su identidad aunque todavía no tenga nota. Después recarga
  /// para quedar con los IDs reales (evita duplicar al volver a guardar).
  Future<void> _saveToBackend() async {
    final subjectId = _backendSubjectId;
    if (!_backendMode || subjectId == null || _isSavingBackend) return;
    setState(_commitPending);
    // Nunca se guarda una nota inválida o a medias (antes se recortaba en
    // silencio a 10–70: un "80" se guardaba como 70).
    final scoreError = _scoreError();
    if (scoreError != null) {
      setState(() => _backendError = scoreError);
      _showSaveSnack('No se guardó: $scoreError', error: true);
      return;
    }
    final weightError = _weightErrorForSave();
    if (weightError != null) {
      setState(() => _backendError = weightError);
      _showSaveSnack('No se guardó: $weightError', error: true);
      return;
    }
    setState(() {
      _isSavingBackend = true;
      _backendError = null;
    });
    try {
      final List<GradeDraft> tops;
      if (_finalExamMode && _finalGrade != null && _exam != null) {
        // Cambiar a «nota final + examen» reemplaza las notas del ramo:
        // es una decisión explícita del usuario al cambiar de modo.
        final fs = _rawOf(_finalGrade!.scoreController);
        final es = _rawOf(_exam!.scoreController);
        tops = [
          GradeDraft(
            id: _finalGrade!.backendId,
            name: _finalGrade!.backendName ?? 'Final',
            score: fs,
            weight: (percentToFraction(_readWeight(_finalGrade!)) ?? 0.7),
            status: _statusFor(_finalGrade!, fs),
          ),
          GradeDraft(
            id: _exam!.backendId,
            name: _exam!.backendName ?? 'Examen',
            score: es,
            weight: (percentToFraction(_readWeight(_exam!)) ?? 0.3),
            status: _statusFor(_exam!, es),
            isFinalExam: true,
          ),
        ];
      } else {
        tops = _normalDrafts();
      }
      final res = await _academicApi.syncGradeTree(
        subjectId: subjectId,
        tops: tops,
        knownIds: _knownIds,
      );
      if (!mounted) return;
      if (res.conflict) {
        // Otra pantalla cambió las evaluaciones del ramo: no se pisa nada.
        await _loadFromBackend();
        _showSaveSnack(
          'Las evaluaciones del ramo cambiaron en otra sección. Se '
          'recargaron: revisa la calculadora y vuelve a guardar.',
        );
        return;
      }
      // Recarga: filas nuevas toman su ID y el promedio oficial se actualiza.
      await _loadFromBackend();
      final problems = res.failed.entries
          .map((e) => '${e.key}: ${e.value}')
          .toList();
      final cb = widget.onSaved;
      if (cb != null) cb();
      _showSaveSnack(
        problems.isEmpty
            ? 'Notas guardadas correctamente'
            : 'Guardado parcial: ${problems.join(' · ')}',
        error: problems.isNotEmpty,
      );
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      setState(() => _backendError = e.message);
      _showSaveSnack('No se pudo guardar: ${e.message}', error: true);
    } finally {
      if (mounted) setState(() => _isSavingBackend = false);
    }
  }

  /// Estado de la fuente oficial. En la versión embebida el promedio oficial
  /// ya lo muestra el encabezado de la pestaña, así que aquí solo se muestran
  /// errores (evita duplicar el mismo valor).
  Widget _buildSourceStatus() {
    if (_backendError != null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
        child: Text(
          'No se pudieron cargar tus notas oficiales: $_backendError',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 11.5,
            color: AppColors.errorDeep,
          ),
        ),
      );
    }
    if (widget.embedded) return const SizedBox.shrink();
    final value = _backendAverage;
    if (value == null) {
      if (!_backendMode) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(bottom: AppDimens.spaceMd),
        child: Text(
          'SIN NOTAS OFICIALES REGISTRADAS',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 11,
            letterSpacing: 0.4,
            color: AppColors.mutedStrong,
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
      child: Row(
        children: [
          NeobrutalistBadge(
            label: 'Promedio oficial ${value.toStringAsFixed(1)}',
            tone: NeobrutalistTone.accent,
            icon: Icons.fact_check_rounded,
          ),
          if (_backendAverageStatus != null) ...[
            const SizedBox(width: AppDimens.spaceSm),
            NeobrutalistBadge(
              label: _formatAverageStatus(_backendAverageStatus!),
              tone: NeobrutalistTone.neutral,
            ),
          ],
        ],
      ),
    );
  }

  /// Traduce estados del backend a etiquetas comprensibles.
  String _formatAverageStatus(String raw) {
    final key = raw.trim().toLowerCase();
    return switch (key) {
      'approved' || 'aprobado' => 'Aprobado',
      'in_progress' || 'en curso' || 'cursando' => 'En curso',
      'pending' || 'pendiente' => 'Pendiente',
      'failed' || 'reprobado' => 'Reprobado',
      _ => raw,
    };
  }

  /// Sección de resultado: visible de inmediato, con pista cuando aún no hay.
  Widget _buildResultSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'RESULTADO DE LA SIMULACIÓN',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 12,
            letterSpacing: 0.6,
            color: AppColors.text,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        if (_resultState == _ResultState.none)
          Container(
            padding: const EdgeInsets.all(AppDimens.spaceLg),
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radius),
            ),
            child: Text(
              'Completa tus notas y presiona Calcular para ver el resultado aquí.',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 12,
                color: AppColors.mutedStrong,
                height: 1.35,
              ),
            ),
          )
        else
          _buildResult(),
      ],
    );
  }

  // ---------------------------------------------------------------------
  // MODE SWITCH
  // ---------------------------------------------------------------------

  void _setFinalExamMode(bool enabled) {
    if (_finalExamMode == enabled) return;

    setState(() {
      _finalExamMode = enabled;
      _resetResult();

      if (enabled) {
        _disposeNormalGrades();
        _finalGrade?.dispose();
        _exam?.dispose();

        _finalGrade = _newItem('final', weight: 70);
        _exam = _newItem('exam', weight: 30);
      } else {
        _finalGrade?.dispose();
        _exam?.dispose();
        _finalGrade = null;
        _exam = null;
        _initializeNormalGrades();
      }
      _applyScale();
    });
  }

  // ---------------------------------------------------------------------
  // WEIGHT DISTRIBUTION
  // ---------------------------------------------------------------------

  String _formatWeight(double value) {
    final rounded = roundHalfUp(value, 1);
    if (rounded == rounded.roundToDouble()) {
      return rounded.toStringAsFixed(0);
    }
    return rounded.toStringAsFixed(1);
  }

  double _readWeight(_GradeItem item) {
    return (_parseNumber(item.weightController.text) ?? 0)
        .clamp(0.0, 100.0)
        .toDouble();
  }

  /// La última nota del grupo es la única que se recalcula cuando se edita
  /// el peso de otra. Se resuelve con `.last` para que agregar/eliminar
  /// notas mueva el rol dinámicamente.
  _GradeItem? get _lastNormalGrade =>
      _normalGrades.isEmpty ? null : _normalGrades.last;

  _GradeItem? _lastChildOf(_GradeItem parent) =>
      parent.children.isEmpty ? null : parent.children.last;

  void _setWeightText(_GradeItem item, double value) {
    final text = _formatWeight(value);
    item.weightController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// Deja fijo el peso de una nota y asigna al resto del grupo únicamente
  /// el peso residual de la última nota.
  double _residualForLast(
    List<_GradeItem> items,
    _GradeItem changed,
    _GradeItem last,
  ) {
    final fixed = items
        .where((item) => item != changed && item != last)
        .fold<double>(0, (sum, item) => sum + _readWeight(item));
    return (100 - _readWeight(changed) - fixed).clamp(0.0, 100.0).toDouble();
  }

  /// Recalcula solo la última nota del grupo a partir del resto.
  void _applyResidualWeight(List<_GradeItem> items) {
    if (items.isEmpty) return;
    final last = items.last;
    final fixed = items
        .where((item) => item != last)
        .fold<double>(0, (sum, item) => sum + _readWeight(item));
    _setWeightText(last, (100 - fixed).clamp(0.0, 100.0).toDouble());
  }

  /// Nota final + examen: el examen es la última nota, así que absorbe el
  /// cambio cuando se edita la nota final. Editar el examen no reescribe la
  /// nota final, de modo que se pueden fijar ambos porcentajes libremente.
  void _changeFinalWeight() {
    final finalItem = _finalGrade;
    final examItem = _exam;
    if (_isRedistributing || finalItem == null || examItem == null) return;

    setState(() {
      _isRedistributing = true;
      try {
        final finalWeight = _readWeight(finalItem);
        _setWeightText(finalItem, finalWeight);
        _setWeightText(examItem, 100 - finalWeight);
      } finally {
        _isRedistributing = false;
      }
      _resetResult();
    });
  }

  void _changeExamWeight() {
    final examItem = _exam;
    if (_isRedistributing || examItem == null) return;

    setState(() {
      _isRedistributing = true;
      try {
        _setWeightText(examItem, _readWeight(examItem));
      } finally {
        _isRedistributing = false;
      }
      _resetResult();
    });
  }

  /// El elemento editado queda fijo; solo la última nota normal se recalcula.
  void _changeNormalWeight(_GradeItem changed) {
    if (_isRedistributing) return;
    final last = _lastNormalGrade;
    if (last == null) return;

    setState(() {
      _isRedistributing = true;
      try {
        _setWeightText(changed, _readWeight(changed));
        if (!identical(changed, last)) {
          _setWeightText(last, _residualForLast(_normalGrades, changed, last));
        }
      } finally {
        _isRedistributing = false;
      }
      _resetResult();
    });
  }

  /// Pesos dentro de una nota subdividida: la última subnota es la residual.
  void _changeChildWeight(_GradeItem parent, _GradeItem changed) {
    if (_isRedistributing || parent.children.isEmpty) return;
    final last = _lastChildOf(parent);
    if (last == null) return;

    setState(() {
      _isRedistributing = true;
      try {
        _setWeightText(changed, _readWeight(changed));
        if (!identical(changed, last)) {
          _setWeightText(
            last,
            _residualForLast(parent.children, changed, last),
          );
        }
      } finally {
        _isRedistributing = false;
      }
      _resetResult();
    });
  }

  // ---------------------------------------------------------------------
  // NORMAL GRADES / SUBDIVISION
  // ---------------------------------------------------------------------

  void _addNormalGrade() {
    if (_finalExamMode) return;

    setState(() {
      final newItem = _newItem(
        'normal-${DateTime.now().microsecondsSinceEpoch}',
      );
      _normalGrades.add(newItem);
      _applyResidualWeight(_normalGrades);
      _resetResult();
    });
  }

  void _removeLastNormalGrade() {
    if (_finalExamMode || _normalGrades.length <= 1) return;

    setState(() {
      _normalGrades.removeLast().dispose();
      _pendingCommit = null;
      _applyResidualWeight(_normalGrades);
      _applyScale();
      _resetResult();
    });
  }

  void _subdivideNormalGrade(_GradeItem parent) {
    if (_finalExamMode || parent.isSubdivided) return;

    setState(() {
      final firstChild = _newItem('${parent.id}-child-1', weight: 50);
      final secondChild = _newItem('${parent.id}-child-2', weight: 50);

      parent.children = [firstChild, secondChild];
      _resetResult();
    });
  }

  void _addChild(_GradeItem parent) {
    if (_finalExamMode) return;

    setState(() {
      parent.children.add(
        _newItem('${parent.id}-child-${DateTime.now().microsecondsSinceEpoch}'),
      );
      _applyResidualWeight(parent.children);
      _resetResult();
    });
  }

  /// Al quedar una sola subnota, la nota vuelve al formato normal.
  void _removeChild(_GradeItem parent) {
    if (_finalExamMode || parent.children.length <= 1) return;

    setState(() {
      parent.children.removeLast().dispose();
      _pendingCommit = null;

      if (parent.children.length == 1) {
        final survivor = parent.children.single;
        parent.scoreController.text = survivor.scoreController.text;
        survivor.dispose();
        parent.children = [];
      } else {
        _applyResidualWeight(parent.children);
      }

      _applyScale();
      _resetResult();
    });
  }

  // ---------------------------------------------------------------------
  // CALCULATION
  // ---------------------------------------------------------------------

  // ---------------------------------------------------------------------
  // ESCALA 1.0–7.0 / 10–70 (5_4_2)
  // ---------------------------------------------------------------------

  GradeScale get _displayScale => _scale ?? GradeScale.oneToSeven;

  /// Valor 1–7 escrito en un campo (rellenos de la calculadora) en la
  /// escala de los campos, para no mezclar escalas entre las entradas.
  String _fmt(double ui) => formatGradeValue(ui, _displayScale);

  /// Resultado calculado: siempre en 1.0–7.0 (regla de la Fase 17).
  String _res(double ui) => formatGradeResult(ui);

  /// Campos de nota visibles, en orden de pantalla y con su etiqueta (la
  /// nota propia de un padre subdividido no se ve ni cuenta).
  List<({String label, TextEditingController controller})> _visibleScores() {
    final out = <({String label, TextEditingController controller})>[];
    if (_finalExamMode && _finalGrade != null && _exam != null) {
      out.add((label: 'NOTA FINAL', controller: _finalGrade!.scoreController));
      out.add((label: 'EXAMEN', controller: _exam!.scoreController));
      return out;
    }
    for (var i = 0; i < _normalGrades.length; i++) {
      final item = _normalGrades[i];
      final label = gradeRowLabel(item.backendName, 'NOTA ${i + 1}');
      if (!item.isSubdivided) {
        out.add((label: label, controller: item.scoreController));
        continue;
      }
      for (var j = 0; j < item.children.length; j++) {
        final ch = item.children[j];
        out.add((
          label:
              '$label · ${gradeRowLabel(ch.backendName, 'SUBNOTA ${j + 1}')}',
          controller: ch.scoreController,
        ));
      }
    }
    return out;
  }

  /// Todos los controladores que muestran una nota (incluida la meta y la
  /// nota oculta de un padre subdividido), para normalizarlos juntos.
  Iterable<TextEditingController> _allGradeControllers() sync* {
    for (final item in [..._normalGrades, ?_finalGrade, ?_exam]) {
      yield item.scoreController;
      for (final ch in item.children) {
        yield ch.scoreController;
      }
    }
    yield _targetController;
  }

  /// Primer error de nota (con su etiqueta) o null si todas son válidas o
  /// están vacías.
  String? _scoreError() {
    for (final f in _visibleScores()) {
      final p = parseGradeInput(f.controller.text);
      if (p.blocks) return '${f.label}: ${p.error}';
    }
    return null;
  }

  /// Recalcula la escala ([resolveGradeScale]) y reescribe en ella los
  /// campos escritos en la otra. No llama a setState: lo hace quien llama.
  void _applyScale({TextEditingController? committed}) {
    _scale = resolveGradeScale(
      current: _scale,
      committed: committed?.text ?? '',
      // Los demás campos (por identidad: dos campos pueden tener el mismo
      // texto). Si el confirmado es la única nota válida, decide la escala.
      others: _visibleScores()
          .where((f) => !identical(f.controller, committed))
          .map((f) => f.controller.text),
      pinned: _scalePinned,
    );
    _normalizeFields(force: committed);
  }

  /// Solo toca campos válidos escritos en la otra escala: lo ya normalizado
  /// (o escrito por el usuario en la escala vigente) no se reconvierte.
  /// El campo que el usuario está editando (con foco) no se reescribe: se
  /// normaliza al confirmarlo ([force]), para no transformarlo a medio
  /// escribir ni moverle el cursor.
  void _normalizeFields({TextEditingController? force}) {
    final scale = _scale;
    if (scale == null) return;
    for (final c in _allGradeControllers()) {
      if (!identical(c, force) && (_gradeFocus[c]?.hasFocus ?? false)) {
        continue;
      }
      final text = normalizeGradeText(c.text, scale);
      if (text == null) continue;
      c.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
  }

  void _onGradeEdited(TextEditingController c) => _pendingCommit = c;

  /// Foco de cada campo de nota (lo registran los propios campos) para no
  /// normalizar el que se está editando.
  final Map<TextEditingController, FocusNode> _gradeFocus = {};

  void _registerGradeFocus(TextEditingController c, FocusNode node) =>
      _gradeFocus[c] = node;

  void _unregisterGradeFocus(TextEditingController c, FocusNode node) {
    if (identical(_gradeFocus[c], node)) _gradeFocus.remove(c);
  }

  /// Un campo se confirmó (perdió el foco o Enter). La meta no decide la
  /// escala: solo se adapta a ella.
  void _onGradeCommitted(TextEditingController c) {
    if (!mounted) return;
    if (identical(_pendingCommit, c)) _pendingCommit = null;
    final isTarget = identical(c, _targetController);
    if (!isTarget && !_visibleScores().any((f) => identical(f.controller, c))) {
      return; // fila ya eliminada o recargada
    }
    setState(() => _applyScale(committed: isTarget ? null : c));
  }

  void _commitPending() {
    final c = _pendingCommit;
    _pendingCommit = null;
    final isGrade =
        c != null && _visibleScores().any((f) => identical(f.controller, c));
    _applyScale(committed: isGrade ? c : null);
  }

  /// Indicador de escala: cambia la visualización (mismos valores).
  void _toggleScale() {
    setState(() {
      _scale = _displayScale == GradeScale.oneToSeven
          ? GradeScale.tenToSeventy
          : GradeScale.oneToSeven;
      _scalePinned = true;
      _normalizeFields();
    });
  }

  List<_CalcEntry> _buildEntries() {
    final entries = <_CalcEntry>[];

    void flatten(_GradeItem item, String label, double globalWeight) {
      if (item.isSubdivided) {
        var sumScore = 0.0;
        var sumWeight = 0.0;
        for (final child in item.children) {
          final childScore = _scoreOf(child.scoreController);
          final childWeight = _readWeight(child);
          if (childScore != null) {
            sumScore += childScore * childWeight;
            sumWeight += childWeight;
          }
        }
        entries.add(
          _CalcEntry(
            label: label,
            score: sumWeight > 0 ? sumScore / sumWeight : null,
            weight: globalWeight,
          ),
        );
        return;
      }

      entries.add(
        _CalcEntry(
          label: label,
          score: _scoreOf(item.scoreController),
          weight: globalWeight,
        ),
      );
    }

    if (_finalExamMode && _finalGrade != null && _exam != null) {
      flatten(_finalGrade!, 'Nota final', _readWeight(_finalGrade!) / 100);
      flatten(_exam!, 'Examen', _readWeight(_exam!) / 100);
    } else {
      for (var index = 0; index < _normalGrades.length; index++) {
        final item = _normalGrades[index];
        flatten(item, 'Nota ${index + 1}', _readWeight(item) / 100);
      }
    }

    return entries;
  }

  double _totalWeight() {
    return _buildEntries().fold<double>(0, (sum, entry) => sum + entry.weight);
  }

  /// Hojas para el reparto por confianza: tops simples, examen/final o
  /// hijas con peso efectivo (padre × hija) antes del promedio al padre.
  List<_ConfidenceLeaf> _buildConfidenceLeaves() {
    final out = <_ConfidenceLeaf>[];
    if (_finalExamMode && _finalGrade != null && _exam != null) {
      for (final item in <_GradeItem>[_finalGrade!, _exam!]) {
        out.add(
          _ConfidenceLeaf(
            item: item,
            entry: ConfidenceEntry(
              score: _scoreOf(item.scoreController),
              weight: _readWeight(item) / 100,
              confidence: item.confidence,
            ),
          ),
        );
      }
      return out;
    }
    for (final top in _normalGrades) {
      final parentFrac = _readWeight(top) / 100;
      if (top.isSubdivided) {
        for (final child in top.children) {
          final eff = parentFrac * (_readWeight(child) / 100);
          out.add(
            _ConfidenceLeaf(
              item: child,
              entry: ConfidenceEntry(
                score: _scoreOf(child.scoreController),
                weight: eff,
                confidence: child.confidence,
              ),
            ),
          );
        }
      } else {
        out.add(
          _ConfidenceLeaf(
            item: top,
            entry: ConfidenceEntry(
              score: _scoreOf(top.scoreController),
              weight: parentFrac,
              confidence: top.confidence,
            ),
          ),
        );
      }
    }
    return out;
  }

  void _calculate() {
    FocusManager.instance.primaryFocus?.unfocus();
    _commitPending();

    final targetInput = parseGradeInput(_targetController.text);
    if (!targetInput.isValid) {
      _showError('La meta debe estar entre 1.0 y 7.0 (o entre 10 y 70).');
      return;
    }
    final target = targetInput.ui!;

    final totalWeight = _totalWeight();
    if ((totalWeight - 1).abs() > 0.005) {
      _showError('La ponderación total debe sumar 100%.');
      return;
    }

    // Toda nota escrita (tops, hijas, examen/final) debe ser válida en
    // alguna de las dos escalas. Se valida cada campo: las hijas se
    // promedian al aplanar y un 80 podría esconderse en el promedio.
    final scoreError = _scoreError();
    if (scoreError != null) {
      _showError(scoreError);
      return;
    }

    final leaves = _buildConfidenceLeaves();
    double weightedKnown = 0;
    double pendingWeight = 0;
    for (final leaf in leaves) {
      if (leaf.entry.score != null) {
        weightedKnown += leaf.entry.score! * leaf.entry.weight;
      } else if (leaf.entry.weight > 0) {
        pendingWeight += leaf.entry.weight;
      }
    }

    setState(() {
      _calculatedIds.clear();
      _error = null;

      if (pendingWeight == 0) {
        _average = roundHalfUp(weightedKnown, 1);
        _neededPendingGrade = null;
        _resultState = _ResultState.success;
        _isReachable = weightedKnown >= target;
        _calcReached = true;
      } else {
        final res = computeNeeded(
          target: target,
          weightedKnown: weightedKnown,
          pendingWeight: pendingWeight,
        );
        if (res.status == NeededStatus.reached) {
          for (final leaf in leaves) {
            if (leaf.entry.score == null && leaf.entry.weight > 0) {
              leaf.item.scoreController.text = formatGradeRaw(
                10,
                _displayScale,
              );
              _calculatedIds.add(leaf.item.id);
            }
          }
          _calcReached = true;
          _average = roundHalfUp(weightedKnown + pendingWeight * 1.0, 1);
          _neededPendingGrade = null;
          _resultState = _ResultState.reached;
          _isReachable = true;
        } else {
          final dist = distributeNeeded(
            target: target,
            entries: leaves.map((l) => l.entry).toList(),
          );
          _calcReached = dist.reached;
          for (var i = 0; i < leaves.length; i++) {
            final orig = leaves[i].entry.score;
            final a = dist.assigned[i];
            if (orig == null && a != null && leaves[i].entry.weight > 0) {
              leaves[i].item.scoreController.text = _fmt(a);
              _calculatedIds.add(leaves[i].item.id);
            }
          }
          _average = roundHalfUp(weightedKnown, 1);
          if (dist.reached) {
            _neededPendingGrade = roundHalfUp(res.needed!, 1);
            _resultState = _ResultState.success;
            _isReachable = true;
          } else {
            _neededPendingGrade = null;
            _resultState = _ResultState.success;
            _isReachable = false;
          }
        }
      }
    });
  }

  void _showError(String message) {
    setState(() {
      _error = message;
      _average = null;
      _neededPendingGrade = null;
      _resultState = _ResultState.invalid;
      _calculatedIds.clear();
      _calcReached = true;
    });
    showAppErrorDialog(context, message: message);
  }

  // ---------------------------------------------------------------------
  // SCREEN LAYOUT
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final isDesktop =
        MediaQuery.of(context).size.width > AppDimens.breakpointMedium;

    if (!widget.embedded && _scoreScaleMode) {
      return _wrapStandalone(
        isDesktop,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(),
            const SizedBox(height: AppDimens.spaceLg),
            _buildCalculatorTypeSelector(),
            const SizedBox(height: AppDimens.spaceXl),
            const ScoreScaleCalculator(),
          ],
        ),
      );
    }

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.embedded) _buildHeader(),
        if (!widget.embedded) const SizedBox(height: AppDimens.spaceLg),
        if (!widget.embedded) _buildCalculatorTypeSelector(),
        if (!widget.embedded) const SizedBox(height: AppDimens.spaceXl),
        if (widget.embedded && _selectedCourse.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
            child: Text(
              _selectedCourse.toUpperCase(),
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 11,
                letterSpacing: 0.5,
                color: AppColors.mutedStrong,
              ),
            ),
          ),
        _buildConfiguration(isDesktop),
        const SizedBox(height: AppDimens.spaceLg),
        _buildSourceStatus(),
        _buildReloadAction(),
        _finalExamMode ? _buildFinalExamMode() : _buildNormalMode(isDesktop),
        const SizedBox(height: AppDimens.spaceLg),
        _buildWeightSummary(),
        const SizedBox(height: AppDimens.spaceXl),
        _buildActions(),
        const SizedBox(height: AppDimens.spaceLg),
        _buildResultSection(),
      ],
    );

    final scoped = _GradeFieldScope(
      onCommit: _onGradeCommitted,
      onEdit: _onGradeEdited,
      register: _registerGradeFocus,
      unregister: _unregisterGradeFocus,
      child: content,
    );

    // Embebida: el padre provee Scaffold + scroll; se conserva el ancho.
    if (widget.embedded) return scoped;

    return _wrapStandalone(isDesktop, scoped);
  }

  /// Selector entre la calculadora por ponderación (simulador) y la escala
  /// de notas por puntaje. Solo en la pantalla standalone.
  Widget _buildCalculatorTypeSelector() {
    NeobrutalistButton option(String label, IconData icon, bool scoreMode) {
      final selected = _scoreScaleMode == scoreMode;
      return NeobrutalistButton(
        key: ValueKey('calc-type-${scoreMode ? 'score' : 'weighted'}'),
        label: label,
        icon: icon,
        variant: selected
            ? NeobrutalistButtonVariant.accent
            : NeobrutalistButtonVariant.secondary,
        selected: selected,
        onPressed: () => setState(() => _scoreScaleMode = scoreMode),
      );
    }

    return NeobrutalistButtonGroup.tabs(
      fill: true,
      spacing: AppDimens.spaceMd,
      children: [
        option('Por ponderación', Icons.percent_rounded, false),
        option('Por puntaje', Icons.scoreboard_rounded, true),
      ],
    );
  }

  Widget _wrapStandalone(bool isDesktop, Widget content) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: isDesktop ? AppDimens.spaceXxl : AppDimens.spaceLg,
            vertical: AppDimens.spaceXl,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: content,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final canPop = Navigator.of(context).canPop();
    final evaluations = _visibleScores().length;
    return SectionHeroHeader(
      tag: 'MÓDULO ACADÉMICO',
      title: 'CALCULADORA DE NOTAS',
      leading: canPop
          ? _SquareIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Volver',
              onPressed: () => Navigator.of(context).pop(),
            )
          : null,
      stats: [
        if (_selectedCourse.isNotEmpty)
          SectionHeroStat(
            icon: Icons.book_rounded,
            label: _selectedCourse,
          ),
        SectionHeroStat(
          icon: _scoreScaleMode
              ? Icons.scoreboard_rounded
              : Icons.percent_rounded,
          label: _scoreScaleMode
              ? 'Escala por puntaje'
              : 'Simulador por ponderación',
        ),
        SectionHeroStat(
          icon: Icons.fact_check_outlined,
          label: evaluations == 1
              ? '1 evaluación'
              : '$evaluations evaluaciones',
        ),
      ],
    );
  }

  Widget _buildConfiguration(bool isDesktop) {
    final targetCard = _TargetCard(
      controller: _targetController,
      hint: formatGradeRaw(40, _displayScale),
      scaleLabel: _scale == null
          ? 'Escala automática: 1.0 – 7.0 o 10 – 70'
          : 'Escala ${gradeScaleLabel(_scale!)} · cambiar',
      onToggleScale: _toggleScale,
      onChanged: () {
        setState(_resetResult);
      },
    );

    final modeCard = _ModeSwitchCard(
      enabled: _finalExamMode,
      onChanged: _setFinalExamMode,
    );

    if (isDesktop) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 120),
              child: targetCard,
            ),
          ),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 120),
              child: modeCard,
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        targetCard,
        const SizedBox(height: AppDimens.spaceMd),
        modeCard,
      ],
    );
  }

  Widget _buildFinalExamMode() {
    final finalItem = _finalGrade!;
    final examItem = _exam!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'NOTA FINAL Y EXAMEN',
          style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
        ),
        const SizedBox(height: 10),
        _FinalGradeCard(
          item: finalItem,
          onScoreChanged: () => setState(_resetResult),
          onWeightChanged: _changeFinalWeight,
          onConfidenceChanged: (v) => _changeConfidence(finalItem, v),
          scoreColor: _scoreColor(finalItem.id),
          weightFieldKey: const ValueKey('weight-final'),
        ),
        const SizedBox(height: 12),
        _ExamCard(
          item: examItem,
          onScoreChanged: () => setState(_resetResult),
          onWeightChanged: _changeExamWeight,
          onConfidenceChanged: (v) => _changeConfidence(examItem, v),
          scoreColor: _scoreColor(examItem.id),
          weightFieldKey: const ValueKey('weight-exam'),
        ),
      ],
    );
  }

  Widget _buildNormalMode(bool isDesktop) {
    final columns = isDesktop ? 2 : 1;
    final canRemove = !_finalExamMode && _normalGrades.length > 1;

    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'NOTAS DEL SIMULADOR',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 13,
            letterSpacing: 0.4,
            color: AppColors.text,
          ),
        ),
        SizedBox(height: AppDimens.spaceXs),
        Text(
          'Agrega, subdivide o ajusta ponderaciones para simular.',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 11.5,
            color: AppColors.mutedStrong,
          ),
        ),
      ],
    );

    final addButton = NeobrutalistButton(
      label: 'Agregar nota',
      icon: Icons.add_rounded,
      variant: NeobrutalistButtonVariant.secondary,
      onPressed: _addNormalGrade,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (context.isCompact)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              const SizedBox(height: AppDimens.spaceSm),
              addButton,
            ],
          )
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: header),
              const SizedBox(width: AppDimens.spaceMd),
              addButton,
            ],
          ),
        const SizedBox(height: AppDimens.spaceMd),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = columns == 1
                ? constraints.maxWidth
                : (constraints.maxWidth - AppDimens.spaceMd) / 2;

            return Wrap(
              spacing: AppDimens.spaceMd,
              runSpacing: AppDimens.spaceMd,
              children: _normalGrades.map((item) {
                final index = _normalGrades.indexOf(item);

                return SizedBox(
                  width: width,
                  child: _NormalGradeCard(
                    key: ValueKey(item.id),
                    item: item,
                    weightFieldKey: ValueKey('weight-${item.id}'),
                    label: gradeRowLabel(item.backendName, 'NOTA ${index + 1}'),
                    onScoreChanged: () => setState(_resetResult),
                    onWeightChanged: () => _changeNormalWeight(item),
                    onSubdivide: () => _subdivideNormalGrade(item),
                    onChildScoreChanged: () => setState(_resetResult),
                    onChildWeightChanged: (child) =>
                        _changeChildWeight(item, child),
                    onAddChild: () => _addChild(item),
                    onRemoveChild: () => _removeChild(item),
                    onConfidenceChanged: (v) => _changeConfidence(item, v),
                    formatGrade: _res,
                    scoreColor: _scoreColor(item.id),
                    onChildConfidenceChanged: (child, v) =>
                        _changeConfidence(child, v),
                    childScoreColor: (child) => _scoreColor(child.id),
                  ),
                );
              }).toList(),
            );
          },
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Align(
          alignment: Alignment.centerLeft,
          child: NeobrutalistButton(
            label: 'Eliminar última',
            icon: Icons.delete_outline_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: canRemove ? _removeLastNormalGrade : null,
          ),
        ),
      ],
    );
  }

  Widget _buildWeightSummary() {
    final value = _totalWeight() * 100;

    return _WeightSummary(
      label: 'PONDERACIÓN TOTAL DEL SIMULADOR',
      value: value,
      isComplete: (value - 100).abs() <= 0.5,
    );
  }

  Widget _buildActions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'ACCIONES',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 12,
            letterSpacing: 0.6,
            color: AppColors.text,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        NeobrutalistButton(
          label: 'Calcular promedio',
          icon: Icons.calculate_rounded,
          variant: NeobrutalistButtonVariant.accent,
          expand: true,
          onPressed: _calculate,
        ),
        if (_backendMode) ...[
          const SizedBox(height: AppDimens.spaceSm),
          NeobrutalistButton(
            label: _isSavingBackend ? 'Guardando…' : 'Guardar cambios',
            icon: Icons.cloud_upload_rounded,
            variant: NeobrutalistButtonVariant.primary,
            expand: true,
            onPressed: _isSavingBackend ? null : _saveToBackend,
          ),
        ],
        const SizedBox(height: AppDimens.spaceSm),
        Align(
          alignment: Alignment.centerLeft,
          child: NeobrutalistButton(
            label: 'Reset',
            icon: Icons.restart_alt_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: _resetCalculator,
          ),
        ),
      ],
    );
  }

  /// Botón "Cargar Notas" visible siempre en la calculadora embebida.
  /// Recarga entries + lista + promedio (mismo path post-guardado).
  Widget _buildReloadAction() {
    if (!widget.embedded) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimens.spaceLg),
      child: NeobrutalistButton(
        label: _isReloading ? 'Cargando…' : 'Cargar notas',
        icon: Icons.cloud_download_rounded,
        variant: NeobrutalistButtonVariant.secondary,
        onPressed: _isReloading ? null : () => _loadFromBackend(manual: true),
      ),
    );
  }

  Widget _buildResult() {
    final targetValue = parseGradeInput(_targetController.text).ui;
    final stats = (
      simulated: _average != null ? _res(_average!) : '—',
      target: targetValue != null ? _res(targetValue) : '—',
      official: _backendAverage != null ? _res(_backendAverage!) : '—',
    );

    if (_resultState == _ResultState.invalid) {
      return _ResultCard(
        background: AppColors.errorDeep,
        foreground: AppColors.surface,
        title: 'ERROR',
        message: _error ?? 'Revisa los datos.',
        simulated: stats.simulated,
        target: stats.target,
        official: stats.official,
      );
    }

    if (_resultState == _ResultState.reached) {
      final current = _res(_average ?? 0);
      final filled = _calculatedIds.isNotEmpty;
      return _ResultCard(
        background: AppColors.accentYellow,
        foreground: AppColors.text,
        title: 'META YA ALCANZADA',
        value: current,
        message: filled
            ? 'Meta alcanzada: se rellenó la nota mínima (${_res(1)}) en las pendientes. Promedio calculado con esas notas.'
            : 'Tu promedio actual ya cubre la meta. Las evaluaciones pendientes solo pueden mantenerlo.',
        simulated: stats.simulated,
        target: stats.target,
        official: stats.official,
      );
    }

    if (_neededPendingGrade != null) {
      if (_isReachable) {
        return _ResultCard(
          background: AppColors.accentYellow,
          foreground: AppColors.text,
          title: 'NOTA NECESARIA PARA ALCANZAR TU META',
          value: _res(_neededPendingGrade!),
          message:
              'Necesitas aproximadamente esta nota en las evaluaciones pendientes.',
          simulated: stats.simulated,
          target: stats.target,
          official: stats.official,
        );
      }

      return _ResultCard(
        background: AppColors.errorDeep,
        foreground: AppColors.surface,
        title: 'META NO ALCANZABLE',
        message: 'La nota necesaria supera ${_res(7)}.',
        simulated: stats.simulated,
        target: stats.target,
        official: stats.official,
      );
    }

    if (_resultState == _ResultState.success &&
        !_isReachable &&
        _calculatedIds.isNotEmpty) {
      return _ResultCard(
        background: AppColors.errorDeep,
        foreground: AppColors.surface,
        title: 'META NO ALCANZABLE',
        message: 'La nota necesaria supera ${_res(7)}.',
        simulated: stats.simulated,
        target: stats.target,
        official: stats.official,
      );
    }

    final average = _average ?? 0;
    final passed = average >= _passingGrade;

    return _ResultCard(
      background: passed ? AppColors.accentYellow : AppColors.errorDeep,
      foreground: passed ? AppColors.text : AppColors.surface,
      title: passed ? 'PROMEDIO CALCULADO' : 'REPROBASTE EL RAMO',
      value: _res(average),
      message: passed
          ? 'Aprobado con promedio igual o superior a ${_res(_passingGrade)}.'
          : 'Promedio inferior a ${_res(_passingGrade)}.',
      simulated: stats.simulated,
      target: stats.target,
      official: stats.official,
    );
  }
}

// -------------------------------------------------------------------------
// WIDGETS PEQUEÑOS Y REUTILIZABLES
// -------------------------------------------------------------------------

class _TargetCard extends StatelessWidget {
  const _TargetCard({
    required this.controller,
    required this.onChanged,
    required this.hint,
    required this.scaleLabel,
    required this.onToggleScale,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;
  final String hint;
  final String scaleLabel;
  final VoidCallback onToggleScale;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      decoration: _cardDecoration(
        color: AppColors.surface,
        shadow: const Offset(4, 4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            'NOTA OBJETIVO',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 11,
              letterSpacing: 0.6,
              color: AppColors.mutedStrong,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Quiero un',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                    color: AppColors.text,
                  ),
                ),
              ),
              SizedBox(
                width: 110,
                child: _NumericInput(
                  controller: controller,
                  hint: hint,
                  grade: true,
                  onChanged: onChanged,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceXs),
          // 5_4_2: escala detectada (discreta); al tocarla se cambia la
          // visualización sin alterar los valores.
          Tooltip(
            message:
                'Puedes escribir notas de 1.0 a 7.0 o de 10 a 70, '
                'con punto o coma. Toca para cambiar la escala visible.',
            child: InkWell(
              key: const ValueKey('grade-scale-indicator'),
              onTap: onToggleScale,
              child: Text(
                scaleLabel,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 11,
                  color: AppColors.mutedStrong,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeSwitchCard extends StatelessWidget {
  const _ModeSwitchCard({required this.enabled, required this.onChanged});

  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      decoration: _cardDecoration(
        color: AppColors.accentYellow,
        shadow: const Offset(3, 3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            'MODO DE CÁLCULO',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 11,
              letterSpacing: 0.6,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Solo nota final y examen',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                        color: AppColors.text,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Oculta las notas parciales del simulador.',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                        color: AppColors.text,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: enabled,
                activeThumbColor: AppColors.text,
                onChanged: onChanged,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Nota final/promedio: es simple, no admite subdivisión, pero conserva el
/// selector de confianza solicitado por el usuario.
class _FinalGradeCard extends StatelessWidget {
  const _FinalGradeCard({
    required this.item,
    required this.onScoreChanged,
    required this.onWeightChanged,
    required this.onConfidenceChanged,
    required this.scoreColor,
    this.weightFieldKey,
  });

  final _GradeItem item;
  final VoidCallback onScoreChanged;
  final VoidCallback onWeightChanged;
  final ValueChanged<int> onConfidenceChanged;
  final Color scoreColor;
  final Key? weightFieldKey;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _cardDecoration(
        color: AppColors.surface,
        shadow: const Offset(3, 3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'NOTA FINAL / PROMEDIO GENERAL',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
          ),
          const SizedBox(height: 8),
          _ScoreAndWeightRow(
            scoreController: item.scoreController,
            weightController: item.weightController,
            scoreHint: 'Promedio',
            onScoreChanged: onScoreChanged,
            onWeightChanged: onWeightChanged,
            confidence: item.confidence,
            onConfidenceChanged: onConfidenceChanged,
            scoreColor: scoreColor,
            weightFieldKey: weightFieldKey,
          ),
        ],
      ),
    );
  }
}

class _ExamCard extends StatelessWidget {
  const _ExamCard({
    required this.item,
    required this.onScoreChanged,
    required this.onWeightChanged,
    required this.onConfidenceChanged,
    required this.scoreColor,
    this.weightFieldKey,
  });

  final _GradeItem item;
  final VoidCallback onScoreChanged;
  final VoidCallback onWeightChanged;
  final ValueChanged<int> onConfidenceChanged;
  final Color scoreColor;
  final Key? weightFieldKey;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _cardDecoration(
        color: AppColors.accentYellow,
        shadow: const Offset(3, 3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'EXAMEN',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
          ),
          const SizedBox(height: 8),
          _ScoreAndWeightRow(
            scoreController: item.scoreController,
            weightController: item.weightController,
            scoreHint: 'Nota examen',
            onScoreChanged: onScoreChanged,
            onWeightChanged: onWeightChanged,
            confidence: item.confidence,
            onConfidenceChanged: onConfidenceChanged,
            scoreColor: scoreColor,
            weightFieldKey: weightFieldKey,
          ),
        ],
      ),
    );
  }
}

class _NormalGradeCard extends StatelessWidget {
  const _NormalGradeCard({
    super.key,
    required this.item,
    required this.label,
    required this.onScoreChanged,
    required this.onWeightChanged,
    required this.onSubdivide,
    required this.onChildScoreChanged,
    required this.onChildWeightChanged,
    required this.onAddChild,
    required this.onRemoveChild,
    required this.onConfidenceChanged,
    required this.scoreColor,
    required this.onChildConfidenceChanged,
    required this.childScoreColor,
    required this.formatGrade,
    this.weightFieldKey,
  });

  final _GradeItem item;
  final String label;
  final String Function(double ui) formatGrade;
  final VoidCallback onScoreChanged;
  final VoidCallback onWeightChanged;
  final VoidCallback onSubdivide;
  final VoidCallback onChildScoreChanged;
  final ValueChanged<_GradeItem> onChildWeightChanged;
  final VoidCallback onAddChild;
  final VoidCallback onRemoveChild;
  final ValueChanged<int> onConfidenceChanged;
  final Color scoreColor;
  final void Function(_GradeItem child, int value) onChildConfidenceChanged;
  final Color Function(_GradeItem child) childScoreColor;
  final Key? weightFieldKey;

  @override
  Widget build(BuildContext context) {
    final parentNote = item.isSubdivided ? _computedParentNote(item) : null;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: _cardDecoration(
        color: item.isSubdivided ? AppColors.subjectBlue : AppColors.surface,
        shadow: Offset.zero,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                  ),
                ),
              ),
              if (item.isSubdivided)
                const NeobrutalistBadge(
                  label: 'Subdividida',
                  tone: NeobrutalistTone.info,
                  compact: true,
                ),
            ],
          ),
          const SizedBox(height: 7),
          if (!item.isSubdivided) ...[
            _ScoreAndWeightRow(
              scoreController: item.scoreController,
              weightController: item.weightController,
              scoreHint: 'Nota opcional',
              onScoreChanged: onScoreChanged,
              onWeightChanged: onWeightChanged,
              confidence: item.confidence,
              onConfidenceChanged: onConfidenceChanged,
              scoreColor: scoreColor,
              weightFieldKey: weightFieldKey,
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: _MiniActionButton(
                label: 'SUBDIVIDIR NOTA',
                icon: Icons.call_split_rounded,
                onPressed: onSubdivide,
              ),
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: Text('PESO EN EL RAMO', style: _fieldLabelStyle),
                ),
                SizedBox(
                  width: 68,
                  child: _NumericInput(
                    controller: item.weightController,
                    hint: '%',
                    integer: true,
                    onChanged: onWeightChanged,
                    fieldKey: weightFieldKey,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text('NOTA PADRE (AUTO)', style: _fieldLabelStyle),
                ),
                Text(
                  parentNote == null ? '—' : formatGrade(parentNote),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    color: AppColors.accentBlue,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (var index = 0; index < item.children.length; index++) ...[
              if (index != 0) const SizedBox(height: 6),
              _ChildGradeRow(
                key: ValueKey(item.children[index].id),
                label: gradeRowLabel(
                  item.children[index].backendName,
                  'SUBNOTA ${index + 1}',
                ),
                item: item.children[index],
                weightFieldKey: ValueKey('weight-${item.children[index].id}'),
                onScoreChanged: onChildScoreChanged,
                onWeightChanged: () {
                  onChildWeightChanged(item.children[index]);
                },
                onConfidenceChanged: (v) {
                  onChildConfidenceChanged(item.children[index], v);
                },
                scoreColor: childScoreColor(item.children[index]),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _MiniActionButton(
                  label: 'AGREGAR SUBNOTA',
                  icon: Icons.add_rounded,
                  onPressed: onAddChild,
                ),
                _MiniActionButton(
                  label: 'ELIMINAR',
                  icon: Icons.remove_rounded,
                  onPressed: onRemoveChild,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _ConfidenceSwitch extends StatelessWidget {
  const _ConfidenceSwitch({required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    // 26 px de ancho son muy pocos para acertar con el dedo.
    final compact = context.isCompact;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [1, 2, 3].map((v) {
        final selected = v == value;
        return Padding(
          padding: EdgeInsets.only(left: v == 1 ? 0 : (compact ? 6 : 3)),
          child: InkWell(
            onTap: () => onChanged(v),
            borderRadius: BorderRadius.circular(4),
            child: Container(
              width: compact ? 40 : 26,
              height: compact ? 40 : 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? AppColors.text : AppColors.surface,
                border: Border.all(color: AppColors.outline, width: 1.5),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '$v',
                style: TextStyle(
                  fontSize: compact ? 13 : 11,
                  fontWeight: FontWeight.w900,
                  color: selected ? AppColors.surface : AppColors.text,
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

class _ChildGradeRow extends StatelessWidget {
  const _ChildGradeRow({
    super.key,
    required this.label,
    required this.item,
    required this.onScoreChanged,
    required this.onWeightChanged,
    required this.onConfidenceChanged,
    required this.scoreColor,
    this.weightFieldKey,
  });

  final String label;
  final _GradeItem item;
  final VoidCallback onScoreChanged;
  final VoidCallback onWeightChanged;
  final ValueChanged<int> onConfidenceChanged;
  final Color scoreColor;
  final Key? weightFieldKey;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            _ConfidenceSwitch(
              value: item.confidence,
              onChanged: onConfidenceChanged,
            ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceXs),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('NOTA', style: _fieldLabelStyle),
                  const SizedBox(height: AppDimens.spaceXs),
                  _NumericInput(
                    controller: item.scoreController,
                    hint: 'Nota',
                    grade: true,
                    onChanged: onScoreChanged,
                    textColor: scoreColor,
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppDimens.spaceSm),
            SizedBox(
              width: 80,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('PESO %', style: _fieldLabelStyle),
                  const SizedBox(height: AppDimens.spaceXs),
                  _NumericInput(
                    controller: item.weightController,
                    hint: '%',
                    integer: true,
                    onChanged: onWeightChanged,
                    fieldKey: weightFieldKey,
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ScoreAndWeightRow extends StatelessWidget {
  const _ScoreAndWeightRow({
    required this.scoreController,
    required this.weightController,
    required this.scoreHint,
    required this.onScoreChanged,
    required this.onWeightChanged,
    required this.confidence,
    required this.onConfidenceChanged,
    required this.scoreColor,
    this.weightFieldKey,
  });

  final TextEditingController scoreController;
  final TextEditingController weightController;
  final String scoreHint;
  final VoidCallback onScoreChanged;
  final VoidCallback onWeightChanged;
  final int confidence;
  final ValueChanged<int> onConfidenceChanged;
  final Color scoreColor;
  final Key? weightFieldKey;

  @override
  Widget build(BuildContext context) {
    final labelStyle = TextStyle(
      fontSize: 9.5,
      fontWeight: FontWeight.w900,
      letterSpacing: 0.4,
      color: AppColors.mutedStrong,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('NOTA', style: labelStyle),
                  const SizedBox(height: AppDimens.spaceXs),
                  _NumericInput(
                    controller: scoreController,
                    hint: scoreHint,
                    grade: true,
                    onChanged: onScoreChanged,
                    textColor: scoreColor,
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppDimens.spaceSm),
            SizedBox(
              width: 120,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Con texto ampliado se partía en «PONDERACI / ÓN (%)».
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('PONDERACIÓN (%)', style: labelStyle),
                  ),
                  const SizedBox(height: AppDimens.spaceXs),
                  _NumericInput(
                    controller: weightController,
                    hint: '%',
                    integer: true,
                    onChanged: onWeightChanged,
                    fieldKey: weightFieldKey,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Row(
          children: [
            Expanded(child: Text('CONFIANZA', style: labelStyle)),
            _ConfidenceSwitch(
              value: confidence,
              onChanged: onConfidenceChanged,
            ),
          ],
        ),
      ],
    );
  }
}

class _NumericInput extends StatefulWidget {
  const _NumericInput({
    required this.controller,
    required this.hint,
    required this.onChanged,
    this.integer = false,
    this.grade = false,
    this.textColor,
    this.fieldKey,
  });

  final TextEditingController controller;
  final String hint;
  final VoidCallback onChanged;
  final bool integer;

  /// Campo de nota (1.0–7.0 o 10–70): valida con [parseGradeInput], muestra
  /// el error bajo el campo y avisa a la calculadora al confirmarse.
  final bool grade;
  final Color? textColor;
  final Key? fieldKey;

  @override
  State<_NumericInput> createState() => _NumericInputState();
}

class _NumericInputState extends State<_NumericInput> {
  final FocusNode _focus = FocusNode();

  /// Ámbito de la calculadora (guardado para poder darse de baja en
  /// dispose sin buscar ancestros).
  _GradeFieldScope? _scope;

  @override
  void didUpdateWidget(covariant _NumericInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _scope?.unregister(oldWidget.controller, _focus);
    }
  }

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    if (widget.grade) _scope?.unregister(widget.controller, _focus);
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!widget.grade || !mounted) return;
    // Rebuild para mostrar (o no) el aviso de nota incompleta.
    setState(() {});
    if (!_focus.hasFocus) {
      _GradeFieldScope.maybeOf(context)?.onCommit(widget.controller);
    }
  }

  @override
  Widget build(BuildContext context) {
    String? error;
    if (widget.grade) {
      _scope = _GradeFieldScope.maybeOf(context);
      _scope?.register(widget.controller, _focus);
      final parsed = parseGradeInput(widget.controller.text);
      // Lo inválido se avisa al escribir; lo incompleto ("4,") solo al
      // salir del campo, para no molestar mientras se escribe el decimal.
      if (parsed.status == GradeInputStatus.invalid ||
          (parsed.status == GradeInputStatus.incomplete && !_focus.hasFocus)) {
        error = parsed.error;
      }
    }
    return TextField(
      key: widget.fieldKey,
      controller: widget.controller,
      focusNode: _focus,
      keyboardType: widget.integer
          ? TextInputType.number
          : const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [
        FilteringTextInputFormatter.allow(
          widget.grade ? _gradeCharsRegex : _numberRegex,
        ),
      ],
      style: TextStyle(
        fontWeight: FontWeight.w800,
        fontSize: 13,
        color: (widget.textColor ?? AppColors.text),
      ),
      decoration: appInputDecoration(widget.hint).copyWith(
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
        errorText: error,
        errorMaxLines: 3,
        errorStyle: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: AppColors.errorDeep,
        ),
      ),
      onChanged: (_) {
        if (widget.grade) {
          _GradeFieldScope.maybeOf(context)?.onEdit(widget.controller);
        }
        widget.onChanged();
      },
      onSubmitted: widget.grade
          ? (_) =>
                _GradeFieldScope.maybeOf(context)?.onCommit(widget.controller)
          : null,
    );
  }
}

class _WeightSummary extends StatelessWidget {
  const _WeightSummary({
    required this.label,
    required this.value,
    required this.isComplete,
  });

  final String label;
  final double value;
  final bool isComplete;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: isComplete ? AppColors.bg : AppColors.surfaceLow,
        border: Border.all(
          color: isComplete ? AppColors.border : AppColors.error,
          width: 2,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Row(
        children: [
          Icon(
            isComplete
                ? Icons.check_circle_rounded
                : Icons.warning_amber_rounded,
            size: 18,
            color: isComplete ? AppColors.text : AppColors.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Text(
            '${value.toStringAsFixed(0)}%',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              color: isComplete ? AppColors.text : AppColors.error,
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniActionButton extends StatelessWidget {
  const _MiniActionButton({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.spaceSm,
            vertical: AppDimens.spaceSm,
          ),
          decoration: BoxDecoration(
            color: AppColors.bg,
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            boxShadow: AppShadows.badge,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: AppColors.text),
              const SizedBox(width: AppDimens.spaceXs),
              Text(
                label,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

TextStyle get _fieldLabelStyle => TextStyle(
  fontSize: 9.5,
  fontWeight: FontWeight.w900,
  letterSpacing: 0.4,
  color: AppColors.mutedStrong,
);

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    required this.background,
    required this.foreground,
    required this.title,
    required this.message,
    this.value,
    this.simulated,
    this.target,
    this.official,
  });

  final Color background;
  final Color foreground;
  final String title;
  final String message;
  final String? value;
  final String? simulated;
  final String? target;
  final String? official;

  @override
  Widget build(BuildContext context) {
    final stats = <Widget>[
      if (simulated != null) _ResultStat(label: 'Simulado', value: simulated!),
      if (target != null) _ResultStat(label: 'Meta', value: target!),
      if (official != null) _ResultStat(label: 'Oficial', value: official!),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppDimens.spaceXl),
      decoration: BoxDecoration(
        color: background,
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
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.6,
              color: foreground,
            ),
          ),
          if (value != null) ...[
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              value!,
              style: TextStyle(
                fontSize: 52,
                fontWeight: FontWeight.w900,
                height: 1,
                color: foreground,
              ),
            ),
          ],
          if (stats.isNotEmpty) ...[
            const SizedBox(height: AppDimens.spaceLg),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceSm,
              children: stats,
            ),
          ],
          const SizedBox(height: AppDimens.spaceMd),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: foreground,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}

class _ResultStat extends StatelessWidget {
  const _ResultStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd,
        vertical: AppDimens.spaceSm,
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label ',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.4,
              color: AppColors.mutedStrong,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
        ],
      ),
    );
  }
}

class _SquareIconButton extends StatelessWidget {
  const _SquareIconButton({
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final button = InkWell(
      borderRadius: BorderRadius.circular(AppDimens.radius),
      onTap: onPressed,
      child: Container(
        width: 42,
        height: 42,
        alignment: Alignment.center,
        decoration: _cardDecoration(
          color: AppColors.surface,
          shadow: const Offset(2, 2),
        ),
        child: Icon(icon, size: 18, color: AppColors.text),
      ),
    );

    if (tooltip == null) return button;
    return Tooltip(message: tooltip!, child: button);
  }
}

BoxDecoration _cardDecoration({required Color color, required Offset shadow}) {
  return BoxDecoration(
    color: color,
    border: Border.all(color: AppColors.outline, width: AppDimens.borderWidth),
    borderRadius: BorderRadius.circular(AppDimens.radius),
    boxShadow: [
      BoxShadow(color: AppColors.shadow, offset: shadow, blurRadius: 0),
    ],
  );
}

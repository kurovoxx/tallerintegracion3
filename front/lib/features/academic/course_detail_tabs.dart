import 'package:flutter/material.dart';

import '../../core/common_widgets.dart';
import '../../core/database/app_database.dart';
import '../../core/database/app_database_manager.dart';
import '../../core/database/local_unit_grades_repository.dart';
import '../../core/database/local_notes_repository.dart';
import '../../core/services/session_manager.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../notes/all_notes_screen.dart';
import 'academic_api.dart';
import 'academic_mappers.dart';
import 'academic_models.dart';
import 'grade_scale.dart';
import 'course_evaluations_calendar.dart';
import 'evaluation_dates.dart';
import 'grade_calculator_screen.dart';

/// Tab Unidades (UX-05b): checklist simple con check persistente (done),
/// crear/editar/borrar. Sin reorden: el orden lo da position al crear.
class ContentsTab extends StatefulWidget {
  const ContentsTab({
    super.key,
    required this.subjectId,
    this.subjectCode = '',
    this.subjectName = '',
    this.api,
    this.database,
  });

  final String subjectId;
  final String subjectCode;
  final String subjectName;
  final AcademicApi? api;
  final AppDatabase? database;

  @override
  State<ContentsTab> createState() => _ContentsTabState();
}

class _UnitNoteSelection {
  const _UnitNoteSelection.link(this.noteId) : create = false;
  const _UnitNoteSelection.create() : noteId = null, create = true;

  final String? noteId;
  final bool create;
}

class _UnitGradeScoreDialog extends StatefulWidget {
  const _UnitGradeScoreDialog({required this.grade});

  final AcademicGrade grade;

  @override
  State<_UnitGradeScoreDialog> createState() => _UnitGradeScoreDialogState();
}

class _UnitGradeScoreDialogState extends State<_UnitGradeScoreDialog> {
  late final TextEditingController _controller;

  GradeInput get _parsedInput => parseGradeInput(_controller.text);

  bool get _canSave =>
      _parsedInput.isEmpty || _parsedInput.status == GradeInputStatus.valid;

  @override
  void initState() {
    super.initState();
    final score = widget.grade.score;
    _controller = TextEditingController(
      text: score == null ? '' : gradeRawToUi(score)?.toStringAsFixed(1) ?? '',
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final parsed = _parsedInput;
    final scale = parsed.scale;
    return NeobrutalistDialog(
      title: 'NOTA · ${widget.grade.name}',
      content: Builder(
        builder: (dialogContext) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Ingresa una nota entre 1.0 y 7.0 o entre 10 y 70. Puedes usar coma o punto.',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: AppDimens.spaceMd),
            TextField(
              key: const ValueKey('unit-grade-score-input'),
              controller: _controller,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: appInputDecoration('Ej: 5,5'),
              style: TextStyle(
                color: AppColors.text,
                fontWeight: FontWeight.w700,
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (parsed.status == GradeInputStatus.invalid ||
                parsed.status == GradeInputStatus.incomplete)
              Padding(
                padding: const EdgeInsets.only(top: AppDimens.spaceSm),
                child: Text(
                  parsed.error ?? gradeFormatMessage,
                  style: TextStyle(
                    color: AppColors.errorDeep,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              )
            else if (scale != null)
              Padding(
                padding: const EdgeInsets.only(top: AppDimens.spaceSm),
                child: Text(
                  'Escala detectada: ${gradeScaleLabel(scale)}',
                  style: TextStyle(
                    color: AppColors.successDeep,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            const SizedBox(height: AppDimens.spaceLg),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                NeobrutalistButton(
                  label: 'Cancelar',
                  variant: NeobrutalistButtonVariant.secondary,
                  onPressed: () => Navigator.of(dialogContext).pop(),
                ),
                const SizedBox(width: AppDimens.spaceSm),
                NeobrutalistButton(
                  label: 'Guardar',
                  variant: NeobrutalistButtonVariant.accent,
                  onPressed: _canSave
                      ? () => Navigator.of(dialogContext).pop(_controller.text)
                      : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ContentsTabState extends State<ContentsTab> {
  late final AcademicApi _api;
  bool _isLoading = true;
  String? _error;
  List<AcademicContent> _items = const [];
  AppDatabase? _notesDatabase;
  LocalNotesRepository? _notesRepository;
  Future<LocalNotesRepository>? _notesRepositoryFuture;
  bool _ownsNotesDatabase = false;
  final Map<String, List<LocalNote>> _unitNotes = {};
  final Map<String, List<AcademicGrade>> _unitGrades = {};
  final Set<String> _loadingUnitNotes = {};
  final Set<String> _loadingUnitGrades = {};
  final Map<String, String> _unitNotesErrors = {};
  final Map<String, String> _unitGradesErrors = {};
  LocalUnitGradesRepository? _unitGradesRepository;

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? AcademicApi();
    _load();
  }

  @override
  void dispose() {
    if (widget.api == null) _api.dispose();
    if (_ownsNotesDatabase) AppDatabaseManager.instance.release();
    super.dispose();
  }

  Future<LocalNotesRepository> _getNotesRepository() async {
    final existing = _notesRepository;
    if (existing != null) return existing;
    final pending = _notesRepositoryFuture;
    if (pending != null) return pending;

    final opening = _openNotesRepository();
    _notesRepositoryFuture = opening;
    try {
      return await opening;
    } catch (_) {
      if (identical(_notesRepositoryFuture, opening)) {
        _notesRepositoryFuture = null;
      }
      rethrow;
    }
  }

  Future<LocalNotesRepository> _openNotesRepository() async {
    final injectedDatabase = widget.database;
    if (injectedDatabase != null) {
      _notesDatabase = injectedDatabase;
      return _notesRepository = LocalNotesRepository(injectedDatabase);
    }
    final db = await AppDatabaseManager.instance.acquire();
    if (!mounted) {
      AppDatabaseManager.instance.release();
      throw StateError('La pantalla de unidades ya no está disponible.');
    }
    _notesDatabase = db;
    _ownsNotesDatabase = true;
    return _notesRepository = LocalNotesRepository(db);
  }

  Future<LocalUnitGradesRepository> _getUnitGradesRepository() async {
    final existing = _unitGradesRepository;
    if (existing != null) return existing;
    final notesRepository = await _getNotesRepository();
    return _unitGradesRepository = LocalUnitGradesRepository(
      _notesDatabase ?? notesRepository.db,
    );
  }

  Future<void> _loadUnitNotes(AcademicContent unit) async {
    if (!mounted) return;
    setState(() {
      _loadingUnitNotes.add(unit.id);
      _unitNotesErrors.remove(unit.id);
    });
    try {
      final repo = await _getNotesRepository();
      final notes = await AppDatabaseManager.instance.guard(
        () => repo.getNotesForUnit(
          unit.id,
          ownerId: SessionManager.currentUserId,
        ),
      );
      if (!mounted) return;
      setState(() {
        _unitNotes[unit.id] = notes;
        _loadingUnitNotes.remove(unit.id);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _unitNotesErrors[unit.id] = error.toString();
        _loadingUnitNotes.remove(unit.id);
      });
    }
  }

  Future<void> _manageUnitNotes(AcademicContent unit) async {
    try {
      final repo = await _getNotesRepository();
      final ownerId = SessionManager.currentUserId;
      final linkedNotes = await AppDatabaseManager.instance.guard(
        () => repo.getNotesForUnit(unit.id, ownerId: ownerId),
      );
      final linkedIds = linkedNotes.map((note) => note.id).toSet();
      final availableNotes = (await AppDatabaseManager.instance.guard(
        () => repo.getAllNotes(ownerId: ownerId),
      )).where((note) => !linkedIds.contains(note.id)).toList();
      if (!mounted) return;

      final selection = await showNeobrutalistDialog<_UnitNoteSelection>(
        context: context,
        dialog: NeobrutalistDialog(
          title: 'APUNTES · ${unit.title}',
          content: Builder(
            builder: (dialogContext) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Asocia un apunte existente o crea uno para esta unidad.',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceMd),
                if (availableNotes.isEmpty)
                  Text(
                    'No hay apuntes disponibles para asociar.',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.mutedStrong,
                    ),
                  )
                else
                  for (final note in availableNotes)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
                      child: ClickCursor(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => Navigator.of(
                            dialogContext,
                          ).pop(_UnitNoteSelection.link(note.id)),
                          child: Container(
                            padding: const EdgeInsets.all(AppDimens.spaceMd),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              border: Border.all(
                                color: AppColors.border,
                                width: AppDimens.borderWidth,
                              ),
                              boxShadow: [AppShadows.hard2],
                            ),
                            child: Text(
                              note.title,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: AppColors.text,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                const SizedBox(height: AppDimens.spaceSm),
                NeobrutalistButton(
                  label: 'Crear apunte para esta unidad',
                  icon: Icons.add_rounded,
                  variant: NeobrutalistButtonVariant.accent,
                  expand: true,
                  onPressed: () => Navigator.of(
                    dialogContext,
                  ).pop(const _UnitNoteSelection.create()),
                ),
              ],
            ),
          ),
          cancelLabel: 'Cancelar',
        ),
      );
      if (selection == null || !mounted) return;

      if (selection.create) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute<void>(
            builder: (_) => AllNotesScreen(
              database: _notesDatabase,
              initialSubjectCode: widget.subjectCode.trim().isEmpty
                  ? null
                  : widget.subjectCode.trim(),
              initialSubjectId: widget.subjectId,
              initialSubjectName: widget.subjectName,
              autoOpenCreate: true,
              showBackButton: true,
              onNoteCreated: (noteId) => AppDatabaseManager.instance.guard(
                () =>
                    repo.linkNoteToUnit(unitContentId: unit.id, noteId: noteId),
              ),
            ),
          ),
        );
      } else {
        await AppDatabaseManager.instance.guard(
          () => repo.linkNoteToUnit(
            unitContentId: unit.id,
            noteId: selection.noteId!,
          ),
        );
      }
      if (mounted) await _loadUnitNotes(unit);
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudieron actualizar los apuntes: $error',
      );
    }
  }

  Future<void> _loadUnitGrades(AcademicContent unit) async {
    if (!mounted) return;
    setState(() {
      _loadingUnitGrades.add(unit.id);
      _unitGradesErrors.remove(unit.id);
    });
    try {
      final repository = await _getUnitGradesRepository();
      final grades = await _api.listGrades(widget.subjectId);
      final linkedIds = await AppDatabaseManager.instance.guard(
        () => repository.getGradeIdsForUnit(unit.id),
      );
      final linkedIdSet = linkedIds.toSet();
      if (!mounted) return;
      setState(() {
        _unitGrades[unit.id] = grades
            .map((node) => node.grade)
            .where((grade) => linkedIdSet.contains(grade.id))
            .toList();
        _loadingUnitGrades.remove(unit.id);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _unitGradesErrors[unit.id] = error.toString();
        _loadingUnitGrades.remove(unit.id);
      });
    }
  }

  Future<void> _manageUnitGrades(AcademicContent unit) async {
    try {
      final repository = await _getUnitGradesRepository();
      final grades = await _api.listGrades(widget.subjectId);
      final linkedIds = (await AppDatabaseManager.instance.guard(
        () => repository.getGradeIdsForUnit(unit.id),
      )).toSet();
      final availableGrades = grades
          .map((node) => node.grade)
          .where((grade) => !linkedIds.contains(grade.id))
          .toList();
      if (!mounted) return;

      final gradeId = await showNeobrutalistDialog<String>(
        context: context,
        dialog: NeobrutalistDialog(
          title: 'EVALUACIONES · ${unit.title}',
          content: Builder(
            builder: (dialogContext) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Selecciona una evaluación del curso para asociarla a esta unidad.',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceMd),
                if (availableGrades.isEmpty)
                  Text(
                    grades.isEmpty
                        ? 'Este curso todavía no tiene evaluaciones.'
                        : 'Todas las evaluaciones del curso ya están asociadas.',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.mutedStrong,
                    ),
                  )
                else
                  for (final grade in availableGrades)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
                      child: ClickCursor(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () =>
                              Navigator.of(dialogContext).pop(grade.id),
                          child: Container(
                            padding: const EdgeInsets.all(AppDimens.spaceMd),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              border: Border.all(
                                color: AppColors.border,
                                width: AppDimens.borderWidth,
                              ),
                              boxShadow: [AppShadows.hard2],
                            ),
                            child: Text(
                              grade.name,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: AppColors.text,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            ),
          ),
          cancelLabel: 'CERRAR',
        ),
      );
      if (gradeId == null || !mounted) return;
      await AppDatabaseManager.instance.guard(
        () => repository.linkGradeToUnit(
          unitContentId: unit.id,
          gradeId: gradeId,
        ),
      );
      await _loadUnitGrades(unit);
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo asociar la evaluación: $error',
      );
    }
  }

  Future<void> _unlinkUnitGrade(
    AcademicContent unit,
    AcademicGrade grade,
  ) async {
    try {
      final repository = await _getUnitGradesRepository();
      await AppDatabaseManager.instance.guard(
        () => repository.unlinkGradeFromUnit(
          unitContentId: unit.id,
          gradeId: grade.id,
        ),
      );
      await _loadUnitGrades(unit);
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo quitar la evaluación: $error',
      );
    }
  }

  Future<void> _editUnitGradeScore(
    AcademicContent unit,
    AcademicGrade grade,
  ) async {
    final submitted = await showNeobrutalistDialog<String>(
      context: context,
      dialog: _UnitGradeScoreDialog(grade: grade),
    );
    if (submitted == null || !mounted) return;
    final parsed = parseGradeInput(submitted);
    if (parsed.blocks) {
      showAppErrorDialog(
        context,
        message: parsed.error ?? gradeFormatMessage,
      );
      return;
    }
    final rawScore = parsed.isEmpty ? null : parsed.raw;

    try {
      await _api.patchGrade(grade.id, {
        'score': rawScore,
        'status': rawScore == null ? 'pending' : 'graded',
      });
      if (!mounted) return;
      await _loadUnitGrades(unit);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            rawScore == null ? 'Nota quitada.' : 'Nota actualizada.',
          ),
          backgroundColor: AppColors.border,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo actualizar la nota: $error',
      );
    }
  }

  Future<void> _unlinkUnitNote(AcademicContent unit, LocalNote note) async {
    try {
      final repo = await _getNotesRepository();
      await AppDatabaseManager.instance.guard(
        () => repo.unlinkNoteFromUnit(unitContentId: unit.id, noteId: note.id),
      );
      await _loadUnitNotes(unit);
    } catch (error) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo quitar el apunte: $error',
      );
    }
  }

  Future<void> _openUnitNote(AcademicContent unit, LocalNote note) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AllNotesScreen(
          database: _notesDatabase,
          initialSubjectName: widget.subjectName,
          noteToOpen: note,
          showBackButton: true,
        ),
      ),
    );
    if (mounted) await _loadUnitNotes(unit);
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final items = await _api.listContents(widget.subjectId);
      if (!mounted) return;
      setState(() {
        _items = items;
        _isLoading = false;
      });
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Error inesperado. Reintenta.';
      });
    }
  }

  Future<void> _showEditDialog({AcademicContent? current}) async {
    final titleCtrl = TextEditingController(text: current?.title ?? '');
    final bodyCtrl = TextEditingController(text: current?.body ?? '');
    Map<String, String?>? result;
    await showNeobrutalistDialog<void>(
      context: context,
      controllers: [titleCtrl, bodyCtrl],
      dialog: NeobrutalistDialog(
        title: current == null ? 'Nueva unidad' : 'Editar unidad',
        confirmLabel: current == null ? 'Crear unidad' : 'Guardar cambios',
        cancelLabel: 'Cancelar',
        confirmVariant: NeobrutalistButtonVariant.accent,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AppFieldLabel('TÍTULO'),
            const SizedBox(height: 6),
            TextField(
              controller: titleCtrl,
              style: TextStyle(
                color: AppColors.text,
                fontWeight: FontWeight.w700,
              ),
              decoration: appInputDecoration('Ej. Unidad 1: Introducción'),
            ),
            const SizedBox(height: AppDimens.spaceLg),
            const AppFieldLabel('CUERPO (OPCIONAL)'),
            const SizedBox(height: 6),
            TextField(
              controller: bodyCtrl,
              maxLines: 4,
              minLines: 3,
              style: TextStyle(
                color: AppColors.text,
                fontWeight: FontWeight.w700,
              ),
              decoration: appInputDecoration('Resumen del contenido...'),
            ),
          ],
        ),
        onConfirm: () {
          final title = titleCtrl.text.trim();
          if (title.isEmpty) return;
          result = {'title': title, 'body': bodyCtrl.text.trim()};
        },
      ),
    );
    if (result == null || !mounted) return;
    try {
      if (current == null) {
        final position = _items.isEmpty
            ? 0
            : _items.map((c) => c.position).reduce((a, b) => a > b ? a : b) + 1;
        await _api.createContent(
          subjectId: widget.subjectId,
          title: (result!)['title']!,
          body: (result!)['body'],
          position: position,
        );
      } else {
        await _api.patchContent(current.id, {
          'title': (result!)['title'],
          'body': ((result!)['body'] ?? '').isEmpty ? '' : (result!)['body'],
        });
      }
      await _load();
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, message: 'No se pudo guardar: ${e.message}');
    } catch (_) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo guardar: error inesperado',
      );
    }
  }

  Future<void> _delete(AcademicContent unit) async {
    await showNeobrutalistDialog<void>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Eliminar unidad',
        content: Text(
          '¿Eliminar "${unit.title}"? Esta acción no se puede deshacer.',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: AppColors.text,
          ),
        ),
        cancelLabel: 'Cancelar',
        confirmLabel: 'Eliminar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        onConfirm: () => _deleteConfirmed(unit.id),
      ),
    );
  }

  Future<void> _deleteConfirmed(String id) async {
    try {
      await _api.deleteContent(id);
      await _load();
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(context, message: 'No se pudo eliminar: ${e.message}');
    } catch (_) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo eliminar: error inesperado',
      );
    }
  }

  /// Toggle del check persistente (PATCH done). Sin sesión: error visible.
  Future<void> _toggleDone(AcademicContent c, bool value) async {
    try {
      await _api.patchContent(c.id, {'done': value});
      await _load();
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo actualizar: ${e.message}',
      );
    } catch (_) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo actualizar: error inesperado',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return NeobrutalistCard(
        padding: const EdgeInsets.all(AppDimens.spaceXxl),
        child: const SizedBox(
          height: 96,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (_error != null) {
      return NeobrutalistCard(
        title: 'No se pudieron cargar las unidades',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _error!,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.mutedStrong,
              ),
            ),
            const SizedBox(height: AppDimens.spaceLg),
            NeobrutalistButton(
              label: 'Reintentar',
              icon: Icons.refresh_rounded,
              variant: NeobrutalistButtonVariant.accent,
              onPressed: _load,
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(
            AppDimens.spaceLg,
            AppDimens.spaceMd,
            AppDimens.spaceLg,
            AppDimens.spaceMd,
          ),
          decoration: BoxDecoration(
            color: AppColors.accentYellow,
            border: Border.all(
              color: AppColors.border,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.card,
          ),
          child: NeobrutalistTitleRow(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'CONTENIDO DEL CURSO',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.8,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceXs),
                Text(
                  'Unidades',
                  style: TextStyle(
                    fontSize: context.isCompact ? 22 : 24,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.5,
                    color: AppColors.text,
                  ),
                ),
              ],
            ),
            trailing: NeobrutalistButton(
              label: 'Agregar',
              icon: Icons.add_rounded,
              variant: NeobrutalistButtonVariant.primary,
              onPressed: () => _showEditDialog(),
            ),
          ),
        ),
        const SizedBox(height: AppDimens.spaceXl),
        if (_items.isEmpty)
          NeobrutalistCard(
            title: 'Sin unidades',
            child: Column(
              children: [
                Text(
                  'Agrega la primera unidad para comenzar a organizar el curso.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: AppColors.mutedStrong,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceLg),
                NeobrutalistButton(
                  label: 'Crear primera unidad',
                  icon: Icons.add_rounded,
                  variant: NeobrutalistButtonVariant.accent,
                  onPressed: () => _showEditDialog(),
                ),
              ],
            ),
          ),
        for (final c in _items) _checkRow(c),
      ],
    );
  }

  /// Título y acciones de una sección de la unidad. En el celular las acciones
  /// van debajo: al lado, «EVALUACIONES» se partía en dos líneas.
  Widget _unitSectionHeader(
    String title, {
    required Widget add,
    Widget? refresh,
  }) {
    if (!context.isCompact) {
      return Row(
        children: [
          Expanded(child: _sectionTitle(title)),
          const SizedBox(width: AppDimens.spaceSm),
          if (refresh != null) ...[
            refresh,
            const SizedBox(width: AppDimens.spaceSm),
          ],
          add,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(alignment: Alignment.centerLeft, child: _sectionTitle(title)),
        const SizedBox(height: AppDimens.spaceSm),
        Row(
          children: [
            Expanded(child: add),
            if (refresh != null) ...[
              const SizedBox(width: AppDimens.spaceSm),
              refresh,
            ],
          ],
        ),
      ],
    );
  }

  Widget _unitNotesSection(AcademicContent unit) {
    final notes = _unitNotes[unit.id];
    final error = _unitNotesErrors[unit.id];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _unitSectionHeader(
          'APUNTES',
          add: NeobrutalistButton(
            key: ValueKey('add-unit-note-${unit.id}'),
            label: 'Apuntes',
            icon: Icons.add_rounded,
            variant: NeobrutalistButtonVariant.accent,
            semanticLabel: 'Asociar o crear apunte para ${unit.title}',
            onPressed: () => _manageUnitNotes(unit),
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        if (_loadingUnitNotes.contains(unit.id))
          const Center(
            child: Padding(
              padding: EdgeInsets.all(AppDimens.spaceSm),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (error != null)
          Row(
            children: [
              Expanded(
                child: Text(
                  'No se pudieron cargar los apuntes asociados.',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.error,
                  ),
                ),
              ),
              NeobrutalistIconButton(
                icon: Icons.refresh_rounded,
                tooltip: 'Reintentar carga de apuntes',
                onPressed: () => _loadUnitNotes(unit),
              ),
            ],
          )
        else if (notes == null || notes.isEmpty)
          _emptyState('Sin apuntes asociados aún')
        else
          for (final note in notes) _unitNoteRow(unit, note),
      ],
    );
  }

  Widget _unitNoteRow(AcademicContent unit, LocalNote note) {
    return Container(
      margin: const EdgeInsets.only(bottom: AppDimens.spaceSm),
      padding: const EdgeInsets.all(AppDimens.spaceSm),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.border,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        children: [
          Expanded(
            child: ClickCursor(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _openUnitNote(unit, note),
                child: Text(
                  note.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                  ),
                ),
              ),
            ),
          ),
          NeobrutalistIconButton(
            icon: Icons.link_off_rounded,
            tooltip: 'Quitar apunte de esta unidad',
            size: 44,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: () => _unlinkUnitNote(unit, note),
          ),
        ],
      ),
    );
  }

  Widget _unitEvaluationsSection(AcademicContent unit) {
    final grades = _unitGrades[unit.id];
    final error = _unitGradesErrors[unit.id];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _unitSectionHeader(
          'EVALUACIONES',
          refresh: NeobrutalistIconButton(
            key: ValueKey('refresh-unit-grades-${unit.id}'),
            icon: Icons.refresh_rounded,
            tooltip: 'Actualizar evaluaciones',
            onPressed: () => _loadUnitGrades(unit),
          ),
          add: NeobrutalistButton(
            key: ValueKey('add-unit-grade-${unit.id}'),
            label: 'Evaluación',
            icon: Icons.add_rounded,
            variant: NeobrutalistButtonVariant.accent,
            semanticLabel: 'Asociar evaluación a ${unit.title}',
            onPressed: () => _manageUnitGrades(unit),
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        if (_loadingUnitGrades.contains(unit.id))
          const Center(
            child: Padding(
              padding: EdgeInsets.all(AppDimens.spaceSm),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        else if (error != null)
          Row(
            children: [
              Expanded(
                child: Text(
                  'No se pudieron cargar las evaluaciones de esta unidad.',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.error,
                  ),
                ),
              ),
              NeobrutalistIconButton(
                icon: Icons.refresh_rounded,
                tooltip: 'Reintentar carga de evaluaciones',
                onPressed: () => _loadUnitGrades(unit),
              ),
            ],
          )
        else if (grades == null || grades.isEmpty)
          _emptyState('Sin evaluaciones asociadas aún')
        else
          for (final grade in grades) _unitGradeRow(unit, grade),
      ],
    );
  }

  Widget _unitGradeRow(AcademicContent unit, AcademicGrade grade) {
    final score = grade.score;
    final convertedScore = score == null ? null : gradeRawToUi(score);
    final scoreLabel = score == null
        ? '-'
        : convertedScore?.toStringAsFixed(1) ?? score.toString();
    final percent = fractionToPercent(grade.weight);
    final percentLabel =
        '${percent.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}%';
    final graded = score != null;
    // En el celular (o con texto ampliado) los datos y botones van debajo:
    // junto al nombre casi no le dejaban ancho.
    final stacked = _stackedRows;
    final name = Text(
      grade.name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w800,
        color: AppColors.text,
      ),
    );
    final details = <Widget>[
      Text(
        percentLabel,
        key: ValueKey('unit-grade-percent-${grade.id}'),
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w900,
          color: AppColors.text,
        ),
      ),
      const SizedBox(width: AppDimens.spaceSm),
      ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 32),
        child: Text(
          scoreLabel,
          key: ValueKey('unit-grade-score-${grade.id}'),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w900,
            color: AppColors.text,
          ),
        ),
      ),
      Tooltip(
        message: graded ? 'Evaluación calificada' : 'Evaluación pendiente',
        child: Icon(
          graded
              ? Icons.check_circle_rounded
              : Icons.radio_button_unchecked_rounded,
          key: ValueKey('unit-grade-check-${grade.id}'),
          size: 20,
          color: graded ? AppColors.successDeep : AppColors.muted,
        ),
      ),
      stacked ? const Spacer() : const SizedBox(width: AppDimens.spaceSm),
      NeobrutalistIconButton(
        key: ValueKey('edit-unit-grade-${grade.id}'),
        icon: Icons.edit_rounded,
        tooltip: 'Ingresar o cambiar nota',
        size: 44,
        variant: NeobrutalistButtonVariant.secondary,
        onPressed: () => _editUnitGradeScore(unit, grade),
      ),
      const SizedBox(width: AppDimens.spaceSm),
      NeobrutalistIconButton(
        icon: Icons.link_off_rounded,
        tooltip: 'Quitar evaluación de esta unidad',
        size: 44,
        variant: NeobrutalistButtonVariant.secondary,
        onPressed: () => _unlinkUnitGrade(unit, grade),
      ),
    ];

    return Container(
      key: ValueKey('unit-grade-row-${grade.id}'),
      margin: const EdgeInsets.only(bottom: AppDimens.spaceSm),
      padding: const EdgeInsets.all(AppDimens.spaceSm),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.border,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                name,
                const SizedBox(height: AppDimens.spaceSm),
                Row(children: details),
              ],
            )
          : Row(
              children: [
                Expanded(child: name),
                const SizedBox(width: AppDimens.spaceSm),
                ...details,
              ],
            ),
    );
  }

  /// Estado y botones en una segunda línea: el nombre usa todo el ancho.
  bool get _stackedRows => context.isCompact || context.hasLargeText;

  /// Fila acordeón: check persistente + título/cuerpo + editar + borrar.
  /// Al expandirse muestra la descripción completa y las secciones de
  /// apuntes y evaluaciones asociadas.
  Widget _checkRow(AcademicContent c) {
    final stacked = _stackedRows;
    final badge = NeobrutalistBadge(
      label: c.done ? 'Completada' : 'Pendiente',
      compact: true,
      tone: c.done ? NeobrutalistTone.success : NeobrutalistTone.pending,
    );
    final buttons = <Widget>[
      NeobrutalistIconButton(
        tooltip: 'Editar',
        icon: Icons.edit_rounded,
        variant: NeobrutalistButtonVariant.secondary,
        onPressed: () => _showEditDialog(current: c),
      ),
      const SizedBox(width: AppDimens.spaceSm),
      NeobrutalistIconButton(
        tooltip: 'Eliminar',
        icon: Icons.delete_rounded,
        variant: NeobrutalistButtonVariant.secondary,
        onPressed: () => _delete(c),
      ),
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: AppDimens.spaceLg),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.border,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.card,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ExpansionTile(
          initiallyExpanded: false,
          tilePadding: stacked
              ? const EdgeInsets.fromLTRB(
                  AppDimens.spaceXs,
                  AppDimens.spaceSm,
                  AppDimens.spaceMd,
                  AppDimens.spaceSm,
                )
              : null,
          onExpansionChanged: (expanded) {
            if (expanded) {
              if (!_unitNotes.containsKey(c.id) &&
                  !_loadingUnitNotes.contains(c.id)) {
                _loadUnitNotes(c);
              }
              if (!_loadingUnitGrades.contains(c.id)) {
                _loadUnitGrades(c);
              }
            }
          },
          title: Row(
            children: [
              Checkbox(
                value: c.done,
                activeColor: AppColors.accentYellow,
                checkColor: AppColors.text,
                side: BorderSide(color: AppColors.border, width: 2),
                onChanged: (v) => _toggleDone(c, v ?? false),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            c.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 16,
                              letterSpacing: -0.2,
                              color: c.done ? AppColors.muted : AppColors.text,
                              decoration: c.done
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                        ),
                        if (!stacked) ...[
                          const SizedBox(width: AppDimens.spaceSm),
                          badge,
                        ],
                      ],
                    ),
                    if (c.body != null && c.body!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          c.body!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 11,
                            color: AppColors.mutedStrong,
                          ),
                        ),
                      ),
                    if (stacked)
                      Padding(
                        padding: const EdgeInsets.only(top: AppDimens.spaceSm),
                        child: Row(
                          children: [
                            Expanded(
                              child: FittedBox(
                                alignment: Alignment.centerLeft,
                                fit: BoxFit.scaleDown,
                                child: badge,
                              ),
                            ),
                            const SizedBox(width: AppDimens.spaceSm),
                            ...buttons,
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              if (!stacked) ...buttons,
            ],
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Descripción completa
                  if (c.body != null && c.body!.isNotEmpty) ...[
                    const AppFieldLabel('DESCRIPCIÓN'),
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceLow,
                        border: Border.all(
                          color: AppColors.border,
                          width: AppDimens.borderWidth,
                        ),
                        borderRadius: BorderRadius.circular(AppDimens.radius),
                      ),
                      child: Text(
                        c.body!,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                          color: AppColors.text,
                          height: 1.4,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  _unitNotesSection(c),
                  const SizedBox(height: 16),
                  _unitEvaluationsSection(c),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Título de sección dentro del acordeón: llamativo, con fondo amarillo
  /// neobrutalista y borde negro.
  Widget _sectionTitle(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border.all(
          color: AppColors.border,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          fontWeight: FontWeight.w900,
          fontSize: 11,
          letterSpacing: 0.8,
          color: AppColors.text,
        ),
      ),
    );
  }

  /// Estado vacío dentro de una sección del acordeón: llamativo y evidente.
  Widget _emptyState(String text) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(
          color: AppColors.border,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontWeight: FontWeight.w900,
          fontSize: 13,
          color: AppColors.text,
        ),
      ),
    );
  }
}

/// Tab Evaluaciones (UX-05): notas backend con renombrar por PATCH y
/// calculadora embebida (simulación local).
class EvaluationsTab extends StatefulWidget {
  const EvaluationsTab({
    super.key,
    required this.subjectId,
    this.subjectName = '',
  });

  final String subjectId;
  final String subjectName;

  @override
  State<EvaluationsTab> createState() => _EvaluationsTabState();
}

class _EvaluationsTabState extends State<EvaluationsTab> {
  final AcademicApi _api = AcademicApi();
  bool _isLoading = true;
  String? _error;
  List<AcademicGradeNode> _nodes = const [];
  double? _average;
  String? _averageStatus;
  // Sube cuando el calendario cambia evaluaciones (crear/programar/quitar
  // fecha) sin desmontar la calculadora, para que esta se recargue y
  // muestre las mismas evaluaciones que el calendario.
  int _gradesVersion = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _api.dispose();
    super.dispose();
  }

  /// Recarga notas + promedio. En [silent] no toca el spinner para no
  /// resetear la calculadora embebida (caso onSaved tras guardar).
  Future<void> _load({bool silent = false}) async {
    if (mounted && !silent) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final nodes = await _api.listGrades(widget.subjectId);
      AcademicAverage? avg;
      try {
        avg = await _api.getAverage(widget.subjectId);
      } catch (_) {
        avg = null;
      }
      if (!mounted) return;
      setState(() {
        _nodes = nodes;
        _average = avg?.average;
        _averageStatus = avg?.status;
        _isLoading = false;
      });
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Error inesperado. Reintenta.';
      });
    }
  }

  void _showSnack(String message, {bool error = false}) {
    if (!mounted) return;
    if (error) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.border),
    );
  }

  /// Ejecuta un cambio de fecha y recarga en silencio (sin spinner) para no
  /// desmontar el calendario ni perder el mes que se está viendo.
  Future<void> _persistDateChange(
    Future<void> Function() action, {
    required String success,
    required String failure,
  }) async {
    try {
      await action();
      await _load(silent: true);
      if (mounted) setState(() => _gradesVersion++);
      _showSnack(success);
    } on AcademicApiException catch (e) {
      _showSnack('$failure: ${e.message}', error: true);
    } catch (_) {
      _showSnack('$failure: error inesperado', error: true);
    }
  }

  Future<void> _scheduleOnDay(DateTime day) async {
    final usedWeight = _nodes.fold<double>(0, (sum, n) => sum + n.grade.weight);
    final result = await showDialog<ScheduleEvaluationResult>(
      context: context,
      builder: (_) => ScheduleEvaluationDialog(
        day: day,
        undated: undatedEvaluations(_nodes),
        usedWeight: usedWeight,
      ),
    );
    if (result == null || !mounted) return;
    final existing = result.existing;
    if (existing != null) {
      await _persistDateChange(
        () => _api.setGradeScheduledDate(existing.id, day),
        success: 'Evaluación programada',
        failure: 'No se pudo programar',
      );
      return;
    }
    await _persistDateChange(
      () => _api.createGrade(
        subjectId: widget.subjectId,
        name: result.name!,
        weight: result.weight!,
        scheduledDate: formatIsoDate(day),
      ),
      success: 'Evaluación creada',
      failure: 'No se pudo crear la evaluación',
    );
  }

  Future<void> _editDate(AcademicGrade grade) async {
    final current = parseScheduledDate(grade.scheduledDate) ?? DateTime.now();
    // Selector con la identidad visual de Sigma Academy (mismo helper que
    // el editor de sprints); solo cambia la fecha de esta misma evaluación.
    final picked = await showNeobrutalistDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(current.year - 2),
      lastDate: DateTime(current.year + 3),
      helpText: 'NUEVA FECHA · ${grade.name.toUpperCase()}',
      confirmText: 'CONFIRMAR',
      cancelText: 'CANCELAR',
    );
    if (picked == null || !mounted) return;
    await _persistDateChange(
      () => _api.setGradeScheduledDate(grade.id, picked),
      success: 'Fecha actualizada',
      failure: 'No se pudo cambiar la fecha',
    );
  }

  Future<void> _clearDate(AcademicGrade grade) {
    return _persistDateChange(
      () => _api.setGradeScheduledDate(grade.id, null),
      success: 'La evaluación quedó sin fecha',
      failure: 'No se pudo quitar la fecha',
    );
  }

  Future<void> _rename(AcademicGrade grade) async {
    final ctrl = TextEditingController(text: grade.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => NeobrutalistFormDialog(
        title: Text(
          'RENOMBRAR NOTA',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 14,
            color: AppColors.text,
          ),
        ),
        content: DialogControllers(
          controllers: [ctrl],
          child: TextField(
            controller: ctrl,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: AppColors.text,
            ),
            decoration: appInputDecoration('Nombre de la evaluación'),
          ),
        ),
        actions: [
          NeobrutalistButton(
            label: 'Cancelar',
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: () => Navigator.of(ctx).pop(),
          ),
          NeobrutalistButton(
            label: 'Guardar',
            icon: Icons.check_rounded,
            variant: NeobrutalistButtonVariant.accent,
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
          ),
        ],
      ),
    );
    if (name == null || !mounted) return;
    if (name.isEmpty) {
      showAppErrorDialog(
        context,
        message: 'El nombre no puede estar vacío',
      );
      return;
    }
    try {
      await _api.renameGrade(grade.id, name);
      await _load();
    } on AcademicApiException catch (e) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo renombrar: ${e.message}',
      );
    } catch (_) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo renombrar: error inesperado',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Container(
        height: 160,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radius),
        ),
        child: CircularProgressIndicator(color: AppColors.text),
      );
    }
    if (_error != null) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          borderRadius: BorderRadius.circular(AppDimens.radius),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _error!,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: AppColors.muted,
              ),
            ),
            const SizedBox(height: 12),
            NeobrutalistButton(
              label: 'Reintentar',
              icon: Icons.refresh_rounded,
              variant: NeobrutalistButtonVariant.secondary,
              onPressed: _load,
            ),
          ],
        ),
      );
    }
    final hasOfficial = _average != null;
    final officialValue = hasOfficial ? _average!.toStringAsFixed(1) : null;

    return MaxWidthContainer(
      padding: EdgeInsets.zero,
      maxWidth: 1100,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A. Encabezado del curso: nombre + promedio oficial guardado.
          NeobrutalistCard(
            title: widget.subjectName.isEmpty ? 'Curso' : widget.subjectName,
            trailing: NeobrutalistBadge(
              label: hasOfficial ? 'Oficial $officialValue' : 'Sin promedio',
              tone: hasOfficial
                  ? NeobrutalistTone.accent
                  : NeobrutalistTone.pending,
              icon: Icons.fact_check_rounded,
            ),
            child: Text(
              hasOfficial
                  ? 'Promedio oficial guardado${_averageStatusLabel != null ? ' · $_averageStatusLabel' : ''}.'
                  : 'Aún no hay promedio oficial.',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
                color: AppColors.mutedStrong,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(height: AppDimens.spaceXl),

          // B. Evaluaciones registradas (datos reales del backend).
          _sectionHeader('EVALUACIONES REGISTRADAS', '${_nodes.length}'),
          const SizedBox(height: AppDimens.spaceMd),
          if (_nodes.isEmpty)
            _emptyGrades()
          else
            for (final node in _nodes) _gradeNode(node),

          const SizedBox(height: AppDimens.spaceXl),

          // C. Calendario de evaluaciones del curso (scheduled_date).
          _sectionHeader('CALENDARIO DE EVALUACIONES'),
          const SizedBox(height: AppDimens.spaceMd),
          CourseEvaluationsCalendar(
            nodes: _nodes,
            onScheduleOnDay: _scheduleOnDay,
            onEditDate: _editDate,
            onClearDate: _clearDate,
          ),

          const SizedBox(height: AppDimens.spaceXl),

          // D. Calculadora / simulador (separado de lo oficial).
          _sectionHeader('CALCULADORA · SIMULADOR'),
          const SizedBox(height: AppDimens.spaceMd),
          GradeCalculatorScreen(
            // Un estado por ramo: la escala detectada (1.0–7.0 / 10–70) y
            // las ediciones no pasan de un ramo a otro.
            key: ValueKey('grade-calculator-${widget.subjectName}'),
            embedded: true,
            initialCourse: widget.subjectName.isEmpty
                ? null
                : widget.subjectName,
            onSaved: () => _load(silent: true),
            dataVersion: _gradesVersion,
          ),
        ],
      ),
    );
  }

  /// Encabezado de sección: label UPPERCASE + contador opcional + divider.
  Widget _sectionHeader(String label, [String? count]) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                  letterSpacing: 0.6,
                  color: AppColors.text,
                ),
              ),
            ),
            if (count != null)
              NeobrutalistBadge(label: count, tone: NeobrutalistTone.neutral),
          ],
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Divider(
          color: AppColors.border,
          thickness: AppDimens.borderWidth,
          height: 1,
        ),
      ],
    );
  }

  Widget _emptyGrades() {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceXl),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Column(
        children: [
          Icon(Icons.assignment_outlined, size: 32, color: AppColors.muted),
          SizedBox(height: AppDimens.spaceSm),
          Text(
            'AÚN NO HAY EVALUACIONES REGISTRADAS',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 12,
              letterSpacing: 0.4,
              color: AppColors.text,
            ),
          ),
        ],
      ),
    );
  }

  /// Top + hijas con sangría, cada una con su rename (hijas incluidas).
  Widget _gradeNode(AcademicGradeNode node) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _gradeRow(node.grade),
        for (final child in node.children)
          Padding(
            padding: const EdgeInsets.only(left: 24),
            child: _gradeRow(child, prefix: '↳ '),
          ),
      ],
    );
  }

  /// Etiqueta comprensible para los estados que entrega el backend.
  String? get _averageStatusLabel {
    final raw = _averageStatus?.trim();
    if (raw == null || raw.isEmpty) return null;
    return switch (raw.toLowerCase()) {
      'approved' || 'aprobado' => 'Aprobado',
      'in_progress' || 'en curso' || 'cursando' => 'En curso',
      'pending' || 'pendiente' => 'Pendiente',
      'failed' || 'reprobado' => 'Reprobado',
      _ => raw,
    };
  }

  Widget _gradeRow(AcademicGrade grade, {String prefix = ''}) {
    final hasScore = grade.score != null;
    final score = hasScore ? (grade.score! / 10.0).toStringAsFixed(1) : '–';
    final weightPct = '${(grade.weight * 100).toStringAsFixed(0)}%';
    final scheduled = parseScheduledDate(grade.scheduledDate);

    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
      child: NeobrutalistCard(
        padding: const EdgeInsets.all(AppDimens.spaceMd),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$prefix${grade.name}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13.5,
                      color: AppColors.text,
                    ),
                  ),
                  const SizedBox(height: AppDimens.spaceXs),
                  Wrap(
                    spacing: AppDimens.spaceSm,
                    runSpacing: AppDimens.spaceXs,
                    children: [
                      NeobrutalistBadge(
                        // Con texto ampliado se partía a mitad de palabra.
                        label: context.isCompact && context.hasLargeText
                            ? 'Pond. $weightPct'
                            : 'Ponderación $weightPct',
                        tone: NeobrutalistTone.neutral,
                      ),
                      NeobrutalistBadge(
                        label: hasScore ? 'Registrada' : 'Pendiente',
                        tone: hasScore
                            ? NeobrutalistTone.success
                            : NeobrutalistTone.pending,
                      ),
                      if (scheduled != null)
                        NeobrutalistBadge(
                          label:
                              '${scheduled.day.toString().padLeft(2, '0')}/'
                              '${scheduled.month.toString().padLeft(2, '0')}/'
                              '${scheduled.year}',
                          tone: NeobrutalistTone.info,
                          icon: Icons.event_rounded,
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppDimens.spaceSm),
            Text(
              score,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 26,
                color: hasScore ? AppColors.text : AppColors.muted,
              ),
            ),
            const SizedBox(width: AppDimens.spaceXs),
            NeobrutalistIconButton(
              icon: Icons.edit_rounded,
              tooltip: 'Renombrar',
              onPressed: () => _rename(grade),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opción de renombrado aplanada: tops + hijas con nombre compuesto.
class RenameOption {
  const RenameOption({required this.id, required this.label});

  final String id;
  final String label;
}

/// Tops + hijas (sangría ›) para el menú de rename. Incluye todo lo
/// renombrable; renombrar hija persiste igual que tops.
List<RenameOption> flattenRenameOptions(List<AcademicGradeNode> nodes) {
  final out = <RenameOption>[];
  for (final n in nodes) {
    out.add(RenameOption(id: n.grade.id, label: n.grade.name));
    for (final c in n.children) {
      out.add(RenameOption(id: c.id, label: '${n.grade.name} › ${c.name}'));
    }
  }
  return out;
}

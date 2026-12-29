import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/common_widgets.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/public_link_dialog.dart';
import '../../core/widgets/section_header.dart';
import '../academic/academic_api.dart';
import '../academic/academic_models.dart';
import '../notes/note_file_picker.dart';
import '../notes/note_live_editor.dart';
import '../notes/note_markdown_body.dart';
import 'study_api.dart';
import 'study_models.dart';

class StudyZoneScreen extends StatefulWidget {
  const StudyZoneScreen({super.key, this.api, this.academicApi});

  final StudyApi? api;
  final AcademicApi? academicApi;

  @override
  State<StudyZoneScreen> createState() => _StudyZoneScreenState();
}

class _StudyZoneScreenState extends State<StudyZoneScreen> {
  late final StudyApi _api;
  late final AcademicApi _academic;
  late final bool _ownsApi;
  late final bool _ownsAcademic;

  int _tab = 0;

  List<StudyTimer> _timers = const [];
  List<StudySession> _sessions = const [];
  bool _loadingTimers = true;
  String? _timersError;

  List<StudySet> _sets = const [];
  StudySet? _reviewSet;
  bool _loadingSets = true;
  String? _setsError;
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String? _filterSubjectId;
  String _filterQuery = '';

  List<AcademicSubject> _subjects = const [];
  final Map<String, String> _subjectNames = <String, String>{};

  StudyTimer? _activeTimer;
  DateTime? _sessionStartedAt;
  bool _running = false;
  bool _onBreak = false;
  int _remainingSeconds = 0;
  int _focusSeconds = 0;
  int _breakCount = 0;
  bool _focusMode = false;
  bool _expressSession = false;
  final OverlayPortalController _focusOverlayController =
      OverlayPortalController();
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ownsApi = widget.api == null;
    _ownsAcademic = widget.academicApi == null;
    _api = widget.api ?? StudyApi();
    _academic = widget.academicApi ?? AcademicApi();
    _loadSubjects();
    _loadTimers();
    _loadSets();
  }

  @override
  void dispose() {
    if (_focusOverlayController.isShowing) {
      _focusOverlayController.hide();
    }
    _ticker?.cancel();
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    if (_ownsApi) _api.dispose();
    if (_ownsAcademic) _academic.dispose();
    super.dispose();
  }

  Future<void> _loadSubjects() async {
    try {
      final curricula = await _academic.listCurricula();
      final lists = await Future.wait(
        curricula.map((c) => _academic.listSubjects(c.id)),
      );
      final seen = <String>{};
      final all = <AcademicSubject>[];
      for (final list in lists) {
        for (final s in list) {
          if (seen.add(s.id)) all.add(s);
        }
      }
      all.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (!mounted) return;
      setState(() {
        _subjects = all;
        _subjectNames
          ..clear()
          ..addEntries(all.map((s) => MapEntry(s.id, s.name)));
      });
    } catch (_) {
      // El curso es opcional; si academic no responde, se puede seguir usando
      // "Sin curso".
    }
  }

  Future<void> _loadTimers() async {
    setState(() {
      _loadingTimers = true;
      _timersError = null;
    });
    try {
      final results = await Future.wait([
        _api.listTimers(),
        _api.listSessions(days: 7),
      ]);
      if (!mounted) return;
      setState(() {
        _timers = results[0] as List<StudyTimer>;
        _sessions = results[1] as List<StudySession>;
        _loadingTimers = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _timersError = e is StudyApiException
            ? e.message
            : 'No se pudieron cargar los temporizadores.';
        _loadingTimers = false;
      });
    }
  }

  Future<void> _refreshSessions() async {
    try {
      final sessions = await _api.listSessions(days: 7);
      if (!mounted) return;
      setState(() => _sessions = sessions);
    } catch (_) {}
  }

  Future<void> _loadSets() async {
    setState(() {
      _loadingSets = true;
      _setsError = null;
    });
    try {
      final sets = await _api.listSets(
        subjectId: _filterSubjectId,
        query: _filterQuery,
      );
      if (!mounted) return;
      setState(() {
        _sets = sets;
        _loadingSets = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _setsError = e is StudyApiException
            ? e.message
            : 'No se pudieron cargar los sets de flashcards.';
        _loadingSets = false;
      });
    }
  }

  void _onSearchChanged(String value) {
    _filterQuery = value;
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), _loadSets);
  }

  String _subjectLabel(String? id, {String empty = 'Sin curso'}) {
    if (id == null || id.trim().isEmpty) return empty;
    return _subjectNames[id] ?? 'Curso';
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.error),
    );
  }

  void _toastOk(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.successDeep),
    );
  }

  // ------------------------------ Timer run ------------------------------

  void _startTimer(StudyTimer timer) {
    if (_activeTimer != null) {
      _toast('Ya hay una sesión de estudio activa.');
      return;
    }
    _ticker?.cancel();
    setState(() {
      _activeTimer = timer;
      _sessionStartedAt = DateTime.now();
      _running = true;
      _onBreak = false;
      _remainingSeconds = timer.focusMinutes * 60;
      _focusSeconds = 0;
      _breakCount = 0;
      _focusMode = true;
      _expressSession = false;
    });
    _focusOverlayController.show();
    _ticker = Timer.periodic(const Duration(seconds: 1), _tick);
  }

  void _startExpress(int minutes) {
    if (_activeTimer != null) {
      _toast('Ya hay una sesión de estudio activa.');
      return;
    }
    _ticker?.cancel();
    final now = DateTime.now();
    setState(() {
      _activeTimer = StudyTimer(
        id: 'express',
        name: 'Sesión express',
        focusMinutes: minutes,
        breakMinutes: 0,
        createdAt: now,
        updatedAt: now,
      );
      _sessionStartedAt = now;
      _running = true;
      _onBreak = false;
      _remainingSeconds = minutes * 60;
      _focusSeconds = 0;
      _breakCount = 0;
      _focusMode = true;
      _expressSession = true;
    });
    _focusOverlayController.show();
    _ticker = Timer.periodic(const Duration(seconds: 1), _tick);
  }

  void _setFocusMode(bool value) {
    if (_focusMode == value) return;
    setState(() => _focusMode = value);
    if (value) {
      _focusOverlayController.show();
    } else {
      _focusOverlayController.hide();
    }
  }

  void _tick(Timer timer) {
    if (!mounted || !_running || _activeTimer == null) return;
    if (_remainingSeconds <= 1) {
      if (!_onBreak) {
        final active = _activeTimer!;
        final nextFocus = _focusSeconds + 1;
        if (active.breakMinutes > 0) {
          setState(() {
            _focusSeconds = nextFocus;
            _onBreak = true;
            _remainingSeconds = active.breakMinutes * 60;
          });
        } else {
          setState(() => _focusSeconds = nextFocus);
          _finishSession(completed: true);
        }
      } else {
        final active = _activeTimer!;
        setState(() {
          _breakCount += 1;
          _onBreak = false;
          _remainingSeconds = active.focusMinutes * 60;
        });
      }
      return;
    }
    setState(() {
      _remainingSeconds -= 1;
      if (!_onBreak) _focusSeconds += 1;
    });
  }

  void _togglePause() {
    if (_activeTimer == null) return;
    if (_running) {
      _ticker?.cancel();
      setState(() => _running = false);
    } else {
      setState(() => _running = true);
      _ticker?.cancel();
      _ticker = Timer.periodic(const Duration(seconds: 1), _tick);
    }
  }

  Future<void> _finishSession({required bool completed}) async {
    final timer = _activeTimer;
    final started = _sessionStartedAt;
    if (timer == null || started == null) return;
    _ticker?.cancel();
    final focusSeconds = _focusSeconds;
    final breaks = _breakCount;
    final wasOnBreak = _onBreak;
    final wasExpress = _expressSession;
    setState(() {
      _activeTimer = null;
      _sessionStartedAt = null;
      _running = false;
      _onBreak = false;
      _remainingSeconds = 0;
      _focusSeconds = 0;
      _breakCount = 0;
      _focusMode = false;
      _expressSession = false;
    });
    if (_focusOverlayController.isShowing) {
      _focusOverlayController.hide();
    }
    if (wasExpress) {
      if (completed && focusSeconds > 0) {
        _toastOk('Sesión express finalizada.');
      }
      return;
    }
    if (focusSeconds <= 0 && !wasOnBreak && breaks == 0) {
      return;
    }
    try {
      await _api.createSession(
        subjectId: null,
        timerName: timer.name,
        focusMinutes: timer.focusMinutes,
        breakMinutes: timer.breakMinutes,
        startedAt: started,
        endedAt: DateTime.now(),
        completedFocusSeconds: focusSeconds,
        completedBreaks: breaks,
        status: completed ? 'completed' : 'abandoned',
      );
      await _refreshSessions();
      if (completed) {
        _toastOk('Sesión de estudio guardada.');
      }
    } on StudyApiException catch (e) {
      _toast('No se pudo guardar la sesión: ${e.message}');
    } catch (_) {
      _toast('No se pudo guardar la sesión de estudio.');
    }
  }

  void _confirmFinish() {
    showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Finalizar sesión',
        content: Text(
          _expressSession
              ? '¿Quieres terminar la sesión express actual? No se guardará en el historial.'
              : '¿Quieres terminar la sesión actual? Se guardará como sesión abandonada con el tiempo de foco ya completado.',
        ),
        confirmLabel: 'Finalizar',
        cancelLabel: 'Seguir',
        confirmVariant: NeobrutalistButtonVariant.danger,
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
      ),
    ).then((ok) {
      if (ok == true) _finishSession(completed: false);
    });
  }

  String _fmtClock(int seconds) {
    final s = seconds < 0 ? 0 : seconds;
    final m = s ~/ 60;
    final r = s % 60;
    return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
  }

  // ------------------------------ Handlers ------------------------------

  Future<void> _openExpressDialog() async {
    if (_activeTimer != null) {
      _toast('Ya hay una sesión de estudio activa.');
      return;
    }
    final minutes = await showNeobrutalistDialog<int>(
      context: context,
      dialog: const _ExpressTimerDialog(),
    );
    if (minutes == null) return;
    _startExpress(minutes);
  }

  Future<void> _openTimerEditor([StudyTimer? existing]) async {
    final draft = await showNeobrutalistDialog<_TimerDraft>(
      context: context,
      dialog: _TimerEditDialog(existing: existing),
    );
    if (draft == null) return;
    try {
      if (existing == null) {
        await _api.createTimer(
          name: draft.name,
          focusMinutes: draft.focusMinutes,
          breakMinutes: draft.breakMinutes,
        );
      } else {
        await _api.updateTimer(
          id: existing.id,
          name: draft.name,
          focusMinutes: draft.focusMinutes,
          breakMinutes: draft.breakMinutes,
        );
      }
      await _loadTimers();
      _toastOk('Temporizador guardado.');
    } catch (e) {
      _toast(
        e is StudyApiException
            ? e.message
            : 'No se pudo guardar el temporizador.',
      );
    }
  }

  Future<void> _deleteTimer(StudyTimer timer) async {
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Eliminar temporizador',
        content: Text('¿Eliminar "${timer.name}"?'),
        confirmLabel: 'Eliminar',
        cancelLabel: 'Cancelar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
      ),
    );
    if (ok != true) return;
    try {
      await _api.deleteTimer(timer.id);
      await _loadTimers();
      _toastOk('Temporizador eliminado.');
    } catch (e) {
      _toast(
        e is StudyApiException
            ? e.message
            : 'No se pudo eliminar el temporizador.',
      );
    }
  }

  Future<void> _pickFilterSubject() async {
    final picked = await _showSubjectPicker(
      context,
      _subjects,
      selectedId: _filterSubjectId,
      allowAll: true,
    );
    if (picked == null) return;
    setState(() {
      _filterSubjectId = picked == '__all__' || picked.isEmpty ? null : picked;
    });
    await _loadSets();
  }

  Future<void> _openSetEditor([StudySet? existing]) async {
    StudySet? full = existing;
    if (existing != null) {
      try {
        full = await _api.getSet(existing.id);
      } catch (e) {
        _toast(
          e is StudyApiException ? e.message : 'No se pudo cargar el set.',
        );
        return;
      }
    }
    if (!mounted) return;
    final draft = await showNeobrutalistDialog<_SetDraft>(
      context: context,
      dialog: _SetEditorDialog(
        api: _api,
        existing: full,
        subjects: _subjects,
        subjectName: _subjectLabel,
      ),
    );
    if (draft == null) return;
    try {
      await _api.saveSet(
        id: existing?.id,
        name: draft.name,
        subjectId: draft.subjectId,
        cards: draft.cards.map((c) => c.toInput()).toList(),
      );
      await _loadSets();
      _toastOk('Set guardado.');
    } catch (e) {
      _toast(e is StudyApiException ? e.message : 'No se pudo guardar el set.');
    }
  }

  Future<void> _deleteSet(StudySet set) async {
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Eliminar set',
        content: Text(
          '¿Eliminar "${set.name}" y sus ${set.cardCount} tarjetas? Esta acción no se puede deshacer.',
        ),
        confirmLabel: 'Eliminar',
        cancelLabel: 'Cancelar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
      ),
    );
    if (ok != true) return;
    try {
      await _api.deleteSet(set.id);
      await _loadSets();
      _toastOk('Set eliminado.');
    } catch (e) {
      _toast(
        e is StudyApiException ? e.message : 'No se pudo eliminar el set.',
      );
    }
  }

  Future<void> _shareSet(StudySet set) async {
    try {
      final link = await _api.createShareLink(set.id);
      if (!mounted) return;
      final copied = await showPublicLinkDialog(
        context: context,
        url: link.url.isEmpty ? '/f/${link.token}' : link.url,
        description:
            'Cualquier persona con este enlace puede ver una copia congelada '
            'de este set de flashcards. Los cambios posteriores del set no '
            'afectarán al enlace.',
      );
      if (copied == true) {
        _toastOk('Enlace público copiado.');
      }
    } catch (e) {
      _toast(
        e is StudyApiException
            ? e.message
            : 'No se pudo crear el enlace público.',
      );
    }
  }

  void _openReview(StudySet set) {
    setState(() => _reviewSet = set);
  }

  Future<void> _closeReview() async {
    setState(() => _reviewSet = null);
    if (!mounted) return;
    await _loadSets();
    if (!mounted) return;
    await _refreshSessions();
  }

  // ------------------------------- Build -------------------------------

  @override
  Widget build(BuildContext context) {
    return OverlayPortal(
      controller: _focusOverlayController,
      overlayChildBuilder: (context) => _buildFocusOverlay(),
      child: ColoredBox(
        color: AppColors.bg,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // La cabecera se desplaza con cada pestaña en todos los
              // tamaños; la sesión en curso sigue a la vista.
              if (_activeTimer != null) _buildSessionBar(),
              Expanded(
                child: IndexedStack(
                  index: _tab,
                  children: <Widget>[_buildTimerTab(), _buildFlashcardsTab()],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  double get _sideMargin =>
      context.isCompact ? AppDimens.spaceLg : AppDimens.spaceXl;

  Widget _buildHeader() {
    final compact = context.isCompact;
    final timers = _timers.length;
    final sets = _sets.length;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _sideMargin,
        compact ? AppDimens.spaceLg : AppDimens.spaceXl,
        _sideMargin,
        AppDimens.spaceMd,
      ),
      child: SectionHeroHeader(
        tag: 'ESPACIO DE TRABAJO',
        title: 'ZONA DE ESTUDIO',
        stats: [
          SectionHeroStat(
            icon: Icons.timer_rounded,
            label: _loadingTimers
                ? '— temporizadores'
                : timers == 1
                ? '1 temporizador'
                : '$timers temporizadores',
          ),
          SectionHeroStat(
            icon: Icons.style_rounded,
            label: _loadingSets
                ? '— sets'
                : sets == 1
                ? '1 set'
                : '$sets sets',
          ),
        ],
        actions: [
          NeobrutalistButton(
            label: 'Temporizador',
            icon: Icons.timer_rounded,
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: AppDimens.spaceSm,
            ),
            variant: _tab == 0
                ? NeobrutalistButtonVariant.primary
                : NeobrutalistButtonVariant.secondary,
            selected: _tab == 0,
            onPressed: () => setState(() => _tab = 0),
          ),
          NeobrutalistButton(
            label: 'Flashcards',
            icon: Icons.style_rounded,
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: AppDimens.spaceSm,
            ),
            variant: _tab == 1
                ? NeobrutalistButtonVariant.primary
                : NeobrutalistButtonVariant.secondary,
            selected: _tab == 1,
            onPressed: () => setState(() => _tab = 1),
          ),
        ],
      ),
    );
  }

  Widget _buildSessionBar() {
    final timer = _activeTimer!;
    final phase = _expressSession
        ? 'Sesión express'
        : (_onBreak ? 'Descanso' : 'Concentración');
    return Container(
      margin: EdgeInsets.fromLTRB(
        _sideMargin,
        context.isCompact ? AppDimens.spaceMd : 0,
        _sideMargin,
        AppDimens.spaceMd,
      ),
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: _onBreak ? AppColors.subjectMint : AppColors.accentYellow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runSpacing: AppDimens.spaceSm,
        spacing: AppDimens.spaceMd,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                _onBreak ? Icons.coffee_rounded : Icons.psychology_rounded,
                color: AppColors.text,
              ),
              const SizedBox(width: AppDimens.spaceSm),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'SESIÓN EN CURSO · ${timer.name}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.7,
                      color: AppColors.text,
                    ),
                  ),
                  Text(
                    '$phase · ${_fmtClock(_remainingSeconds)}',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: AppColors.text,
                    ),
                  ),
                ],
              ),
            ],
          ),
          NeobrutalistButtonGroup(
            children: <NeobrutalistButton>[
              NeobrutalistButton(
                label: _running ? 'Pausar' : 'Reanudar',
                icon: _running ? Icons.pause_rounded : Icons.play_arrow_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                ),
                onPressed: _togglePause,
              ),
              NeobrutalistButton(
                label: 'Concentración',
                icon: Icons.fullscreen_rounded,
                variant: NeobrutalistButtonVariant.primary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                ),
                onPressed: () => _setFocusMode(true),
              ),
              NeobrutalistButton(
                label: 'Finalizar',
                icon: Icons.stop_rounded,
                variant: NeobrutalistButtonVariant.danger,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceSm,
                ),
                onPressed: _confirmFinish,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFocusOverlay() {
    final timer = _activeTimer;
    if (timer == null) return const SizedBox.shrink();
    return Positioned.fill(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: ColoredBox(
          color: AppColors.scrim.withValues(alpha: 0.45),
          child: Material(
            type: MaterialType.transparency,
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(AppDimens.spaceXl),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Text(
                        _expressSession
                            ? 'SESIÓN EXPRESS'
                            : (_onBreak ? 'DESCANSO' : 'CONCENTRACIÓN'),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 2,
                          color: _expressSession
                              ? AppColors.accentBlueDeep
                              : (_onBreak
                                    ? AppColors.successDeep
                                    : AppColors.accentBlueDeep),
                        ),
                      ),
                      const SizedBox(height: AppDimens.spaceMd),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          _fmtClock(_remainingSeconds),
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 96,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 2,
                            color: AppColors.text,
                            height: 1,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppDimens.spaceMd),
                      Text(
                        timer.name,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: AppColors.text,
                        ),
                      ),
                      const SizedBox(height: AppDimens.spaceSm),
                      Text(
                        _expressSession
                            ? '${_focusSeconds ~/ 60} min transcurridos'
                            : '${_focusSeconds ~/ 60} min de foco',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.muted,
                        ),
                      ),
                      const SizedBox(height: AppDimens.spaceXl),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: AppDimens.spaceMd,
                        runSpacing: AppDimens.spaceSm,
                        children: <Widget>[
                          NeobrutalistIconButton(
                            icon: _running
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            tooltip: _running ? 'Pausar' : 'Reanudar',
                            size: 56,
                            iconSize: 26,
                            variant: NeobrutalistButtonVariant.accent,
                            onPressed: _togglePause,
                          ),
                          NeobrutalistIconButton(
                            icon: Icons.stop_rounded,
                            tooltip: 'Finalizar sesión',
                            size: 56,
                            iconSize: 26,
                            variant: NeobrutalistButtonVariant.danger,
                            onPressed: _confirmFinish,
                          ),
                          NeobrutalistIconButton(
                            icon: Icons.logout_rounded,
                            tooltip: 'Salir del modo concentración',
                            size: 56,
                            iconSize: 26,
                            variant: NeobrutalistButtonVariant.secondary,
                            onPressed: () => _setFocusMode(false),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTimerTab() {
    if (_loadingTimers && _timers.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final today = DateTime.now();
    final todaySessions = _sessions.where((s) {
      final d = s.startedAt?.toLocal();
      return d != null &&
          d.year == today.year &&
          d.month == today.month &&
          d.day == today.day;
    }).toList();
    final todaySeconds = todaySessions.fold<int>(
      0,
      (sum, s) => sum + s.completedFocusSeconds,
    );
    final weekSeconds = _sessions.fold<int>(
      0,
      (sum, s) => sum + s.completedFocusSeconds,
    );
    final content = Padding(
      padding: EdgeInsets.fromLTRB(
        _sideMargin,
        0,
        _sideMargin,
        AppDimens.spaceXl,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_timersError != null) ...<Widget>[
            _ErrorBox(message: _timersError!, onRetry: _loadTimers),
            const SizedBox(height: AppDimens.spaceLg),
          ],
          NeobrutalistTitleRow(
            title: Text(
              'TEMPORIZADORES',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.7,
                color: AppColors.text,
              ),
            ),
            trailing: NeobrutalistButton(
              label: 'Nuevo',
              icon: Icons.add_rounded,
              variant: NeobrutalistButtonVariant.accent,
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceMd,
                vertical: AppDimens.spaceSm,
              ),
              onPressed: () => _openTimerEditor(),
            ),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final columns = w >= 960
                  ? 3
                  : w >= 620
                  ? 2
                  : 1;
              final cardWidth =
                  (w - AppDimens.spaceLg * (columns - 1)) / columns;
              final cards = <Widget>[
                _ExpressTimerCard(
                  enabled: _activeTimer == null,
                  onPressed: _openExpressDialog,
                ),
                ..._timers.map(
                  (t) => _TimerCard(
                    timer: t,
                    enabled: _activeTimer == null,
                    onStart: () => _startTimer(t),
                    onEdit: () => _openTimerEditor(t),
                    onDelete: () => _deleteTimer(t),
                  ),
                ),
              ];
              final rows = <Widget>[];
              for (var i = 0; i < cards.length; i += columns) {
                final end = i + columns < cards.length
                    ? i + columns
                    : cards.length;
                final rowCards = cards.sublist(i, end);
                rows.add(
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        for (var j = 0; j < rowCards.length; j++) ...<Widget>[
                          if (j > 0) const SizedBox(width: AppDimens.spaceLg),
                          SizedBox(width: cardWidth, child: rowCards[j]),
                        ],
                      ],
                    ),
                  ),
                );
                if (end < cards.length) {
                  rows.add(const SizedBox(height: AppDimens.spaceLg));
                }
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              );
            },
          ),
          const SizedBox(height: AppDimens.spaceXl),
          NeobrutalistCard(
            backgroundColor: AppColors.surface,
            child: NeobrutalistTileGrid(
              spacing: AppDimens.spaceXl,
              children: <Widget>[
                _StatBlock(
                  label: 'HOY',
                  value: '${todaySeconds ~/ 60} min',
                  hint: '${todaySessions.length} sesión(es)',
                  color: AppColors.accentYellow,
                ),
                _StatBlock(
                  label: 'ÚLTIMOS 7 DÍAS',
                  value: '${weekSeconds ~/ 60} min',
                  hint: '${_sessions.length} sesión(es)',
                  color: AppColors.subjectMint,
                ),
                _StatBlock(
                  label: 'FOCO ACTUAL',
                  value: _activeTimer == null
                      ? 'Sin sesión'
                      : _fmtClock(_remainingSeconds),
                  hint: _activeTimer == null
                      ? 'Elige un temporizador'
                      : _activeTimer!.name,
                  color: AppColors.subjectBlue,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppDimens.spaceXl),
          if (_sessions.isNotEmpty) ...<Widget>[
            Text(
              'SESIONES RECIENTES',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.7,
                color: AppColors.text,
              ),
            ),
            const SizedBox(height: AppDimens.spaceSm),
            NeobrutalistCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: _sessions.take(8).map((s) {
                  final started = s.startedAt?.toLocal();
                  final date = started == null
                      ? ''
                      : '${started.day.toString().padLeft(2, '0')}/${started.month.toString().padLeft(2, '0')} ${started.hour.toString().padLeft(2, '0')}:${started.minute.toString().padLeft(2, '0')}';
                  return Column(
                    children: [
                      ListTile(
                        dense: true,
                        leading: Icon(
                          s.status == 'completed'
                              ? Icons.check_circle_rounded
                              : Icons.cancel_rounded,
                          color: s.status == 'completed'
                              ? AppColors.successDeep
                              : AppColors.error,
                        ),
                        title: Text(
                          s.timerName,
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                        subtitle: Text(
                          '${date.isEmpty ? 'Sesión' : date} · ${s.completedFocusSeconds ~/ 60} min de foco · ${s.completedBreaks} descanso(s)',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      Divider(height: 1, thickness: 1),
                    ],
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
    return SingleChildScrollView(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: AppDimens.contentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[_buildHeader(), content],
          ),
        ),
      ),
    );
  }

  Widget _centeredSliver(Widget sliver) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.crossAxisExtent;
        if (available <= AppDimens.contentMaxWidth) return sliver;
        return SliverPadding(
          padding: EdgeInsets.symmetric(
            horizontal: (available - AppDimens.contentMaxWidth) / 2,
          ),
          sliver: sliver,
        );
      },
    );
  }

  Widget _buildFlashcardsTab() {
    final reviewSet = _reviewSet;
    if (reviewSet != null) {
      return _ReviewPanel(
        key: ValueKey<String>('study-review-${reviewSet.id}'),
        api: _api,
        set: reviewSet,
        onExit: _closeReview,
      );
    }
    final filters = Padding(
      padding: EdgeInsets.fromLTRB(
        _sideMargin,
        AppDimens.spaceSm,
        _sideMargin,
        AppDimens.spaceMd,
      ),
      child: Wrap(
        spacing: AppDimens.spaceMd,
        runSpacing: AppDimens.spaceSm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          SizedBox(
            width: context.isCompact ? double.infinity : 280,
            child: TextField(
              controller: _searchCtrl,
              onChanged: _onSearchChanged,
              decoration: appInputDecoration('Buscar set…'),
            ),
          ),
          NeobrutalistButtonGroup(
            spacing: AppDimens.spaceMd,
            children: <NeobrutalistButton>[
              NeobrutalistButton(
                label: _filterSubjectId == null
                    ? 'Todos los cursos'
                    : _subjectLabel(_filterSubjectId),
                icon: Icons.filter_alt_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _pickFilterSubject,
              ),
              NeobrutalistButton(
                label: 'Nuevo set',
                icon: Icons.add_rounded,
                variant: NeobrutalistButtonVariant.accent,
                onPressed: () => _openSetEditor(),
              ),
            ],
          ),
        ],
      ),
    );
    return RefreshIndicator(
      onRefresh: _loadSets,
      child: CustomScrollView(
        slivers: <Widget>[
          _centeredSliver(SliverToBoxAdapter(child: _buildHeader())),
          _centeredSliver(SliverToBoxAdapter(child: filters)),
          _centeredSliver(_buildSetsSliver()),
        ],
      ),
    );
  }

  Widget _buildSetsSliver() {
    if (_loadingSets && _sets.isEmpty) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_setsError != null && _sets.isEmpty) {
      return SliverPadding(
        padding: EdgeInsets.all(_sideMargin),
        sliver: SliverToBoxAdapter(
          child: _ErrorBox(message: _setsError!, onRetry: _loadSets),
        ),
      );
    }
    if (_sets.isEmpty) {
      return SliverPadding(
        padding: EdgeInsets.all(_sideMargin),
        sliver: const SliverToBoxAdapter(
          child: _EmptyBox(
            icon: Icons.style_rounded,
            title: 'Aún no tienes sets de flashcards',
            message:
                'Crea un set, agrega tarjetas con Markdown o LaTeX y estudia con repetición espaciada.',
          ),
        ),
      );
    }
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        _sideMargin,
        0,
        _sideMargin,
        AppDimens.spaceXl,
      ),
      sliver: SliverList.separated(
        itemCount: _sets.length,
        separatorBuilder: (_, _) => const SizedBox(height: AppDimens.spaceLg),
        itemBuilder: (context, index) {
          final set = _sets[index];
          return _SetCard(
            set: set,
            subjectName: _subjectLabel(set.subjectId),
            onStudy: set.cardCount == 0 ? null : () => _openReview(set),
            onShare: set.cardCount == 0 ? null : () => _shareSet(set),
            onEdit: () => _openSetEditor(set),
            onDelete: () => _deleteSet(set),
          );
        },
      ),
    );
  }
}

// =========================================================================
// Timer UI
// =========================================================================

class _TimerDraft {
  const _TimerDraft(this.name, this.focusMinutes, this.breakMinutes);
  final String name;
  final int focusMinutes;
  final int breakMinutes;
}

class _ExpressTimerDialog extends StatefulWidget {
  const _ExpressTimerDialog();

  @override
  State<_ExpressTimerDialog> createState() => _ExpressTimerDialogState();
}

class _ExpressTimerDialogState extends State<_ExpressTimerDialog> {
  final TextEditingController _minutes = TextEditingController(text: '15');
  String? _error;

  @override
  void dispose() {
    _minutes.dispose();
    super.dispose();
  }

  void _submit() {
    final minutes = int.tryParse(_minutes.text.trim());
    if (minutes == null || minutes < 1 || minutes > 720) {
      setState(() => _error = 'El tiempo debe estar entre 1 y 720 minutos.');
      return;
    }
    Navigator.of(context).pop(minutes);
  }

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Sesión express',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'Elige cuánto tiempo quieres estudiar. No tiene foco ni descanso y no se guarda en el historial.',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.muted,
            ),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          const AppFieldLabel('TIEMPO (MIN)'),
          const SizedBox(height: 4),
          TextField(
            controller: _minutes,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: appInputDecoration('15'),
            onSubmitted: (_) => _submit(),
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: AppDimens.spaceMd),
            Text(
              _error!,
              style: TextStyle(
                color: AppColors.error,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ],
        ],
      ),
      confirmLabel: 'Comenzar',
      cancelLabel: 'Cancelar',
      closeOnConfirm: false,
      onConfirm: _submit,
    );
  }
}

class _TimerEditDialog extends StatefulWidget {
  const _TimerEditDialog({this.existing});
  final StudyTimer? existing;

  @override
  State<_TimerEditDialog> createState() => _TimerEditDialogState();
}

class _TimerEditDialogState extends State<_TimerEditDialog> {
  late final TextEditingController _name;
  late final TextEditingController _focus;
  late final TextEditingController _break;
  String? _error;

  @override
  void initState() {
    super.initState();
    final t = widget.existing;
    _name = TextEditingController(text: t?.name ?? '');
    _focus = TextEditingController(text: '${t?.focusMinutes ?? 25}');
    _break = TextEditingController(text: '${t?.breakMinutes ?? 5}');
  }

  @override
  void dispose() {
    _name.dispose();
    _focus.dispose();
    _break.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    final focus = int.tryParse(_focus.text.trim());
    final brk = int.tryParse(_break.text.trim());
    if (name.isEmpty) {
      setState(() => _error = 'Escribe un nombre para el temporizador.');
      return;
    }
    if (focus == null || focus < 1 || focus > 720) {
      setState(() => _error = 'El foco debe estar entre 1 y 720 minutos.');
      return;
    }
    if (brk == null || brk < 0 || brk > 180) {
      setState(() => _error = 'El descanso debe estar entre 0 y 180 minutos.');
      return;
    }
    Navigator.of(context).pop(_TimerDraft(name, focus, brk));
  }

  Widget _minutesField(
    String label,
    TextEditingController controller,
    String hint,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AppFieldLabel(label),
        const SizedBox(height: 4),
        TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: appInputDecoration(hint),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: widget.existing == null
          ? 'Nuevo temporizador'
          : 'Editar temporizador',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const AppFieldLabel('NOMBRE'),
          const SizedBox(height: 4),
          TextField(
            controller: _name,
            autofocus: true,
            decoration: appInputDecoration('Ej. Pomodoro de tarde'),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          if (context.isCompact && context.hasLargeText) ...<Widget>[
            _minutesField('FOCO (MIN)', _focus, '25'),
            const SizedBox(height: AppDimens.spaceMd),
            _minutesField('DESCANSO (MIN)', _break, '5'),
          ] else
            Row(
              children: <Widget>[
                Expanded(child: _minutesField('FOCO (MIN)', _focus, '25')),
                const SizedBox(width: AppDimens.spaceMd),
                Expanded(child: _minutesField('DESCANSO (MIN)', _break, '5')),
              ],
            ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: AppDimens.spaceMd),
            Text(
              _error!,
              style: TextStyle(
                color: AppColors.error,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ],
        ],
      ),
      confirmLabel: 'Guardar',
      cancelLabel: 'Cancelar',
      closeOnConfirm: false,
      onConfirm: _submit,
    );
  }
}

class _ExpressTimerCard extends StatelessWidget {
  const _ExpressTimerCard({required this.enabled, required this.onPressed});

  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final foreground = enabled ? AppColors.onAccent : AppColors.muted;
    final foregroundMuted = enabled ? AppColors.onAccent : AppColors.muted;
    return NeobrutalistCard(
      backgroundColor: enabled ? AppColors.accentYellow : AppColors.surfaceLow,
      padding: EdgeInsets.zero,
      onTap: enabled ? onPressed : null,
      semanticLabel: 'Iniciar sesión express',
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.spaceLg),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(AppDimens.spaceSm),
                decoration: BoxDecoration(
                  color: enabled ? AppColors.onAccent : AppColors.muted,
                  border: Border.all(
                    color: AppColors.outline,
                    width: AppDimens.borderWidth,
                  ),
                ),
                child: Icon(
                  Icons.bolt_rounded,
                  size: 32,
                  color: enabled
                      ? AppColors.accentYellow
                      : AppColors.surfaceLow,
                ),
              ),
              const SizedBox(height: AppDimens.spaceMd),
              Text(
                'SESIÓN EXPRESS',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.7,
                  color: foreground,
                ),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              Text(
                'Elige tu tiempo y empieza',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: foregroundMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TimerCard extends StatelessWidget {
  const _TimerCard({
    required this.timer,
    required this.enabled,
    required this.onStart,
    required this.onEdit,
    required this.onDelete,
  });

  final StudyTimer timer;
  final bool enabled;
  final VoidCallback onStart;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return NeobrutalistCard(
      backgroundColor: AppColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(AppDimens.spaceSm),
                decoration: BoxDecoration(
                  color: AppColors.accentYellow,
                  border: Border.all(
                    color: AppColors.outline,
                    width: AppDimens.borderWidth,
                  ),
                ),
                child: Icon(Icons.timer_rounded, color: AppColors.text),
              ),
              const SizedBox(width: AppDimens.spaceSm),
              Expanded(
                child: Text(
                  timer.name,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceMd),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: <Widget>[
              _SmallPill(label: 'FOCO ${timer.focusMinutes} MIN'),
              _SmallPill(label: 'DESCANSO ${timer.breakMinutes} MIN'),
            ],
          ),
          const SizedBox(height: AppDimens.spaceLg),
          Row(
            children: <Widget>[
              Expanded(
                child: NeobrutalistButton(
                  label: 'Iniciar',
                  icon: Icons.play_arrow_rounded,
                  variant: NeobrutalistButtonVariant.accent,
                  expand: true,
                  onPressed: enabled ? onStart : null,
                ),
              ),
              const SizedBox(width: AppDimens.spaceSm),
              NeobrutalistIconButton(
                icon: Icons.edit_rounded,
                tooltip: 'Editar',
                onPressed: onEdit,
              ),
              const SizedBox(width: AppDimens.spaceSm),
              NeobrutalistIconButton(
                icon: Icons.delete_rounded,
                tooltip: 'Eliminar',
                onPressed: onDelete,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// =========================================================================
// Flashcards UI
// =========================================================================

class _CardDraft {
  _CardDraft({
    this.id,
    this.frontContent = '',
    this.backContent = '',
    this.frontImageFileId,
    this.frontImageUrl,
    this.backImageFileId,
    this.backImageUrl,
    this.cardType = StudyCardTypes.standard,
    List<DiagramHotspot> hotspots = const <DiagramHotspot>[],
    this.frontLocalBytes,
    this.backLocalBytes,
  }) : hotspots = List<DiagramHotspot>.of(hotspots);

  final String? id;
  String frontContent;
  String backContent;
  String? frontImageFileId;
  String? frontImageUrl;
  String? backImageFileId;
  String? backImageUrl;
  String cardType;
  List<DiagramHotspot> hotspots;
  Uint8List? frontLocalBytes;
  Uint8List? backLocalBytes;

  bool get hasFrontImage => (frontImageFileId ?? '').trim().isNotEmpty;
  bool get hasBackImage => (backImageFileId ?? '').trim().isNotEmpty;
  bool get isDiagram => cardType == StudyCardTypes.diagram;

  bool get isEmpty {
    if (isDiagram) {
      return !hasFrontImage || !hotspots.any((h) => h.text.trim().isNotEmpty);
    }
    return frontContent.trim().isEmpty &&
        backContent.trim().isEmpty &&
        !hasFrontImage &&
        !hasBackImage;
  }

  StudyCardInput toInput() => StudyCardInput(
    id: id,
    frontContent: frontContent,
    backContent: backContent,
    frontImageFileId: frontImageFileId,
    frontImageUrl: frontImageUrl,
    backImageFileId: backImageFileId,
    backImageUrl: backImageUrl,
    cardType: cardType,
    hotspots: isDiagram ? hotspots : const <DiagramHotspot>[],
  );

  factory _CardDraft.fromCard(StudyCard c) => _CardDraft(
    id: c.id,
    frontContent: c.frontContent,
    backContent: c.backContent,
    frontImageFileId: c.frontImageFileId,
    frontImageUrl: c.frontImageUrl,
    backImageFileId: c.backImageFileId,
    backImageUrl: c.backImageUrl,
    cardType: c.cardType,
    hotspots: c.hotspots,
  );

  _CardDraft copy() => _CardDraft(
    id: id,
    frontContent: frontContent,
    backContent: backContent,
    frontImageFileId: frontImageFileId,
    frontImageUrl: frontImageUrl,
    backImageFileId: backImageFileId,
    backImageUrl: backImageUrl,
    cardType: cardType,
    hotspots: hotspots,
    frontLocalBytes: frontLocalBytes,
    backLocalBytes: backLocalBytes,
  );
}

class _SetDraft {
  const _SetDraft(this.name, this.subjectId, this.cards);
  final String name;
  final String? subjectId;
  final List<_CardDraft> cards;
}

class _SetEditorDialog extends StatefulWidget {
  const _SetEditorDialog({
    required this.api,
    required this.subjects,
    required this.subjectName,
    this.existing,
  });

  final StudyApi api;
  final List<AcademicSubject> subjects;
  final String Function(String?, {String empty}) subjectName;
  final StudySet? existing;

  @override
  State<_SetEditorDialog> createState() => _SetEditorDialogState();
}

class _SetEditorDialogState extends State<_SetEditorDialog> {
  late final TextEditingController _name;
  String? _subjectId;
  late final List<_CardDraft> _cards;
  String? _error;

  @override
  void initState() {
    super.initState();
    final s = widget.existing;
    _name = TextEditingController(text: s?.name ?? '');
    _subjectId = s?.subjectId;
    _cards = (s?.cards ?? const <StudyCard>[])
        .map(_CardDraft.fromCard)
        .toList();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickSubject() async {
    final picked = await _showSubjectPicker(
      context,
      widget.subjects,
      selectedId: _subjectId,
      allowAll: false,
    );
    if (picked == null) return;
    setState(() => _subjectId = picked.isEmpty ? null : picked);
  }

  Future<void> _editCard([int? index]) async {
    final seed = index == null ? _CardDraft() : _cards[index].copy();
    final result = await showNeobrutalistDialog<_CardDraft>(
      context: context,
      dialog: _CardEditorDialog(
        api: widget.api,
        draft: seed,
        diagramTitle: _name.text.trim().isEmpty
            ? 'Diagrama'
            : _name.text.trim(),
      ),
    );
    if (result == null) return;
    setState(() {
      if (index == null) {
        _cards.add(result);
      } else {
        _cards[index] = result;
      }
    });
  }

  void _removeCard(int index) {
    setState(() => _cards.removeAt(index));
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Escribe un nombre para el set.');
      return;
    }
    Navigator.of(context).pop(_SetDraft(name, _subjectId, _cards));
  }

  Widget _buildCard(int i) => _CardDraftTile(
    index: i,
    card: _cards[i],
    onEdit: () => _editCard(i),
    onDelete: () => _removeCard(i),
  );

  @override
  Widget build(BuildContext context) {
    // En el celular se desplaza todo el formulario: con el teclado abierto no
    // queda alto para una lista con su propio scroll.
    final scrollsAll = context.scrollsWholePage;
    return NeobrutalistDialog(
      title: widget.existing == null ? 'Nuevo set' : 'Editar set',
      maxWidth: 860,
      expandContent: !scrollsAll,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const AppFieldLabel('NOMBRE DEL SET'),
          const SizedBox(height: 4),
          TextField(
            controller: _name,
            decoration: appInputDecoration('Ej. Anatomía · Sistema óseo'),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          NeobrutalistTitleRow(
            title: Text(
              'Curso: ${widget.subjectName(_subjectId)}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
            trailing: NeobrutalistButton(
              label: 'Elegir curso',
              icon: Icons.school_rounded,
              variant: NeobrutalistButtonVariant.secondary,
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceMd,
                vertical: AppDimens.spaceSm,
              ),
              onPressed: _pickSubject,
            ),
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              _error!,
              style: TextStyle(
                color: AppColors.error,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ],
          const SizedBox(height: AppDimens.spaceLg),
          NeobrutalistTitleRow(
            title: Text(
              'TARJETAS (${_cards.length})',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.6,
                color: AppColors.text,
              ),
            ),
            trailing: NeobrutalistButton(
              label: 'Agregar tarjeta',
              icon: Icons.add_rounded,
              variant: NeobrutalistButtonVariant.accent,
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceMd,
                vertical: AppDimens.spaceSm,
              ),
              onPressed: () => _editCard(),
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          if (_cards.isEmpty)
            const _EmptyBox(
              icon: Icons.style_rounded,
              title: 'Set vacío',
              message:
                  'Agrega tu primera tarjeta con texto Markdown/LaTeX y hasta una imagen por lado.',
            )
          else if (scrollsAll)
            for (var i = 0; i < _cards.length; i++)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : AppDimens.spaceSm),
                child: _buildCard(i),
              )
          else
            Expanded(
              child: ListView.separated(
                itemCount: _cards.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: AppDimens.spaceSm),
                itemBuilder: (context, i) => _buildCard(i),
              ),
            ),
        ],
      ),
      confirmLabel: 'Guardar set',
      cancelLabel: 'Cancelar',
      closeOnConfirm: false,
      onConfirm: _submit,
    );
  }
}

class _CardDraftTile extends StatelessWidget {
  const _CardDraftTile({
    required this.index,
    required this.card,
    required this.onEdit,
    required this.onDelete,
  });

  final int index;
  final _CardDraft card;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  String _preview(String text) {
    final t = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (t.isEmpty) return 'Sin texto';
    return t.length > 120 ? '${t.substring(0, 120)}…' : t;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.accentYellow,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
            ),
            child: Text(
              '${index + 1}',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
          const SizedBox(width: AppDimens.spaceSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  card.isDiagram
                      ? 'Diagrama: ${card.hotspots.length} zona(s)${card.hasFrontImage ? ' · [imagen]' : ' · sin imagen'}'
                      : 'Anverso: ${_preview(card.frontContent)}${card.hasFrontImage ? ' [imagen]' : ''}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  card.isDiagram
                      ? 'Las respuestas se revelan al tocar cada zona.'
                      : 'Reverso: ${_preview(card.backContent)}${card.hasBackImage ? ' [imagen]' : ''}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.muted,
                  ),
                ),
              ],
            ),
          ),
          NeobrutalistIconButton(
            icon: Icons.edit_rounded,
            tooltip: 'Editar tarjeta',
            size: 34,
            iconSize: 17,
            onPressed: onEdit,
          ),
          const SizedBox(width: AppDimens.spaceXs),
          NeobrutalistIconButton(
            icon: Icons.delete_rounded,
            tooltip: 'Eliminar tarjeta',
            size: 34,
            iconSize: 17,
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

class _CardEditorDialog extends StatefulWidget {
  const _CardEditorDialog({
    required this.api,
    required this.draft,
    required this.diagramTitle,
  });
  final StudyApi api;
  final _CardDraft draft;
  final String diagramTitle;

  @override
  State<_CardEditorDialog> createState() => _CardEditorDialogState();
}

class _CardEditorDialogState extends State<_CardEditorDialog> {
  late final TextEditingController _front;
  late final TextEditingController _back;
  late _CardDraft _draft;
  String? _error;
  String? _uploadingSide;

  @override
  void initState() {
    super.initState();
    _draft = widget.draft;
    _front = TextEditingController(text: _draft.frontContent);
    _back = TextEditingController(text: _draft.backContent);
  }

  @override
  void dispose() {
    _front.dispose();
    _back.dispose();
    super.dispose();
  }

  void _setCardType(String type) {
    if (_draft.cardType == type) return;
    setState(() {
      _draft.cardType = type;
      _error = null;
    });
  }

  Future<void> _pickImage(String side) async {
    try {
      final file = await NoteFilePicker.pick(image: true);
      if (file == null) return;
      setState(() {
        _uploadingSide = side;
        _error = null;
      });
      final up = await widget.api.uploadImage(file);
      if (!mounted) return;
      setState(() {
        if (side == 'front') {
          _draft.frontImageFileId = up.externalFileId;
          _draft.frontImageUrl = up.fileUrl;
          _draft.frontLocalBytes = file.bytes;
        } else {
          _draft.backImageFileId = up.externalFileId;
          _draft.backImageUrl = up.fileUrl;
          _draft.backLocalBytes = file.bytes;
        }
        _uploadingSide = null;
      });
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _uploadingSide = null;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _uploadingSide = null;
        _error = e is StudyApiException
            ? e.message
            : 'No se pudo subir la imagen a Drive.';
      });
    }
  }

  void _removeImage(String side) {
    setState(() {
      if (side == 'front') {
        _draft.frontImageFileId = null;
        _draft.frontImageUrl = null;
        _draft.frontLocalBytes = null;
      } else {
        _draft.backImageFileId = null;
        _draft.backImageUrl = null;
        _draft.backLocalBytes = null;
      }
    });
  }

  void _submit() {
    if (_draft.isDiagram) {
      if (!_draft.hasFrontImage) {
        setState(() => _error = 'Agrega una imagen para la tarjeta diagrama.');
        return;
      }
      if (_draft.hotspots.isEmpty) {
        setState(
          () => _error = 'Toca la imagen para agregar al menos una zona.',
        );
        return;
      }
      if (_draft.hotspots.any((h) => h.text.trim().isEmpty)) {
        setState(
          () => _error = 'Escribe la respuesta de cada zona interactiva.',
        );
        return;
      }
      if (_draft.hotspots.any((h) => h.text.trim().runes.length > 2000)) {
        setState(
          () => _error = 'El texto de una zona es demasiado largo (máx. 2000).',
        );
        return;
      }
      // El diagrama usa solo la imagen frontal y sus zonas; el texto y la
      // imagen del reverso pertenecen a las tarjetas normales.
      _draft.frontContent = '';
      _draft.backContent = '';
      _draft.backImageFileId = null;
      _draft.backImageUrl = null;
      _draft.backLocalBytes = null;
    } else {
      _draft.frontContent = _front.text;
      _draft.backContent = _back.text;
      if (_draft.isEmpty) {
        setState(
          () => _error = 'Agrega texto o una imagen en al menos un lado.',
        );
        return;
      }
    }
    Navigator.of(context).pop(_draft.copy());
  }

  @override
  Widget build(BuildContext context) {
    // En el celular se desplaza todo el formulario: con el teclado abierto no
    // queda alto para que el texto estire su propia área.
    final scrollsAll = context.scrollsWholePage;
    final typeSelector = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const AppFieldLabel('TIPO DE TARJETA'),
        const SizedBox(height: 6),
        NeobrutalistButtonGroup(
          children: <NeobrutalistButton>[
            NeobrutalistButton(
              key: const ValueKey<String>('card-type-standard'),
              label: 'Normal',
              icon: Icons.style_rounded,
              variant: !_draft.isDiagram
                  ? NeobrutalistButtonVariant.primary
                  : NeobrutalistButtonVariant.secondary,
              selected: !_draft.isDiagram,
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceMd,
                vertical: AppDimens.spaceXs + 2,
              ),
              onPressed: () => _setCardType(StudyCardTypes.standard),
            ),
            NeobrutalistButton(
              key: const ValueKey<String>('card-type-diagram'),
              label: 'Diagrama',
              icon: Icons.account_tree_rounded,
              variant: _draft.isDiagram
                  ? NeobrutalistButtonVariant.primary
                  : NeobrutalistButtonVariant.secondary,
              selected: _draft.isDiagram,
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceMd,
                vertical: AppDimens.spaceXs + 2,
              ),
              onPressed: () => _setCardType(StudyCardTypes.diagram),
            ),
          ],
        ),
      ],
    );
    final errorBanner = _error == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: AppDimens.spaceSm),
            child: Text(
              _error!,
              style: TextStyle(
                color: AppColors.error,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          );

    Widget body;
    if (_draft.isDiagram) {
      final editor = _DiagramCardEditor(
        api: widget.api,
        draft: _draft,
        title: widget.diagramTitle,
        cardId: _draft.id,
        hasImage: _draft.hasFrontImage,
        localBytes: _draft.frontLocalBytes,
        uploading: _uploadingSide == 'front',
        expanded: !scrollsAll,
        onPickImage: () => _pickImage('front'),
        onRemoveImage: () => _removeImage('front'),
        onChanged: () {
          if (mounted) setState(() {});
        },
      );
      body = scrollsAll ? editor : Expanded(child: editor);
    } else {
      final sides = <Widget>[
        _buildSide(
          side: 'front',
          controller: _front,
          hint: 'Anverso (Markdown / LaTeX)',
          hasImage: _draft.hasFrontImage,
          localBytes: _draft.frontLocalBytes,
        ),
        _buildSide(
          side: 'back',
          controller: _back,
          hint: 'Reverso (Markdown / LaTeX)',
          hasImage: _draft.hasBackImage,
          localBytes: _draft.backLocalBytes,
        ),
      ];
      final tabs = DefaultTabController(
        length: 2,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TabBar(
              labelColor: AppColors.text,
              unselectedLabelColor: AppColors.muted,
              indicatorColor: AppColors.accentYellow,
              indicatorWeight: 4,
              labelStyle: TextStyle(fontWeight: FontWeight.w900),
              // Con texto ampliado se achican: cortados no se distinguían.
              tabs: const <Widget>[
                Tab(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('ANVERSO'),
                  ),
                ),
                Tab(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('REVERSO'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppDimens.spaceSm),
            if (scrollsAll)
              Builder(
                builder: (context) {
                  final controller = DefaultTabController.of(context);
                  return AnimatedBuilder(
                    animation: controller,
                    builder: (_, _) => sides[controller.index],
                  );
                },
              )
            else
              Expanded(child: TabBarView(children: sides)),
          ],
        ),
      );
      body = scrollsAll ? tabs : Expanded(child: tabs);
    }

    return NeobrutalistDialog(
      title: _draft.id == null ? 'Nueva tarjeta' : 'Editar tarjeta',
      maxWidth: 940,
      expandContent: !scrollsAll,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          typeSelector,
          ?errorBanner,
          const SizedBox(height: AppDimens.spaceSm),
          body,
        ],
      ),
      confirmLabel: 'Guardar tarjeta',
      cancelLabel: 'Cancelar',
      closeOnConfirm: false,
      onConfirm: _submit,
    );
  }

  Widget _buildSide({
    required String side,
    required TextEditingController controller,
    required String hint,
    required bool hasImage,
    required Uint8List? localBytes,
  }) {
    final uploading = _uploadingSide == side;
    final scrollsAll = context.scrollsWholePage;
    final status = Text(
      hasImage
          ? 'Imagen ${side == 'front' ? 'del anverso' : 'del reverso'} cargada'
          : 'Sin imagen (opcional)',
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w800,
        color: AppColors.muted,
      ),
    );
    final imageActions = NeobrutalistButtonGroup(
      children: <NeobrutalistButton>[
        NeobrutalistButton(
          label: uploading
              ? 'Subiendo…'
              : (hasImage ? 'Cambiar imagen' : 'Agregar imagen'),
          icon: Icons.image_rounded,
          variant: NeobrutalistButtonVariant.secondary,
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.spaceMd,
            vertical: AppDimens.spaceXs + 2,
          ),
          onPressed: uploading ? null : () => _pickImage(side),
        ),
        if (hasImage)
          NeobrutalistButton(
            label: 'Quitar',
            icon: Icons.close_rounded,
            variant: NeobrutalistButtonVariant.danger,
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: AppDimens.spaceXs + 2,
            ),
            onPressed: uploading ? null : () => _removeImage(side),
          ),
      ],
    );
    final editor = MarkdownLiveEditor(
      key: ValueKey<String>('card-editor-$side'),
      controller: controller,
      expand: !scrollsAll,
      editor: TextField(
        controller: controller,
        expands: !scrollsAll,
        minLines: scrollsAll ? 6 : null,
        maxLines: null,
        textAlignVertical: TextAlignVertical.top,
        keyboardType: TextInputType.multiline,
        style: TextStyle(fontSize: 15, height: 1.45),
        decoration: appInputDecoration(hint),
      ),
      previewBuilder: (text) => Padding(
        padding: const EdgeInsets.all(AppDimens.spaceSm),
        child: NoteMarkdownBody(content: text),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (context.isCompact) ...<Widget>[
          status,
          const SizedBox(height: AppDimens.spaceSm),
          imageActions,
        ] else
          Row(
            children: <Widget>[
              Expanded(child: status),
              imageActions,
            ],
          ),
        if (hasImage) ...<Widget>[
          const SizedBox(height: AppDimens.spaceSm),
          if (localBytes != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                height: 90,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  border: Border.all(
                    color: AppColors.outline,
                    width: AppDimens.borderWidth,
                  ),
                ),
                child: Image.memory(localBytes, fit: BoxFit.contain),
              ),
            )
          else if (_draft.id != null)
            Align(
              alignment: Alignment.centerLeft,
              child: _StudyCardImage(
                api: widget.api,
                cardId: _draft.id!,
                side: side,
                height: 90,
              ),
            )
          else
            Text(
              'La imagen se verá al guardar la tarjeta.',
              style: TextStyle(fontSize: 12, color: AppColors.muted),
            ),
        ],
        const SizedBox(height: AppDimens.spaceSm),
        if (scrollsAll) editor else Expanded(child: editor),
      ],
    );
  }
}

const double _kDiagramBoardTitleHeight = 34;
const double _kDiagramImageHorizontalInset = 0.20;
const double _kDiagramImageVerticalInset = 0.06;
const double _kDiagramPinMargin = 16;

double _diagramBlockWidth(double boardWidth) =>
    math.min(170.0, math.max(92.0, boardWidth * 0.38));

Offset _diagramAnchorPoint(DiagramHotspot hotspot, Size size) {
  final marginX = math.min(_kDiagramPinMargin, size.width / 2);
  final marginY = math.min(_kDiagramPinMargin, size.height / 2);
  final x = (hotspot.x * size.width)
      .clamp(marginX, size.width - marginX)
      .toDouble();
  final y = (hotspot.y * size.height)
      .clamp(marginY, size.height - marginY)
      .toDouble();
  return Offset(x, y);
}

Offset _diagramBlockCenter(DiagramHotspot hotspot, Size size) {
  final width = _diagramBlockWidth(size.width);
  final minX = math.min((width / 2 + 4) / size.width, 0.45);
  final maxX = 1 - minX;
  final minY = math.min(34 / size.height, 0.45);
  final maxY = 1 - minY;
  final centerX = (hotspot.x + hotspot.dx).clamp(minX, maxX).toDouble();
  final centerY = (hotspot.y + hotspot.dy).clamp(minY, maxY).toDouble();
  return Offset(centerX * size.width, centerY * size.height);
}

Size _fitDiagramBoard(BoxConstraints constraints) {
  final border = AppDimens.borderWidthThick * 2;
  final maxOuterWidth = constraints.maxWidth.isFinite
      ? constraints.maxWidth
      : 320.0;
  final maxOuterHeight =
      constraints.maxHeight.isFinite && constraints.maxHeight > 0
      ? constraints.maxHeight
      : 340.0;
  final availableWidth = math.max(120.0, maxOuterWidth - border);
  final availableHeight = math.max(
    60.0,
    maxOuterHeight - border - _kDiagramBoardTitleHeight,
  );
  return Size(availableWidth, availableHeight);
}

Widget _buildDiagramBoardFrame({
  required BuildContext context,
  required String title,
  required BoxConstraints constraints,
  required Widget Function(BuildContext, Size) builder,
  Widget? fallback,
}) {
  final canvasSize = _fitDiagramBoard(constraints);
  final border = AppDimens.borderWidthThick;
  final cleanTitle = title.trim().isEmpty ? 'Diagrama' : title.trim();
  return SizedBox(
    width: canvasSize.width + border * 2,
    height: canvasSize.height + border * 2 + _kDiagramBoardTitleHeight,
    child: Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: border),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: _kDiagramBoardTitleHeight,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: AppColors.surfaceLow,
                border: Border(
                  bottom: BorderSide(
                    color: AppColors.outline,
                    width: AppDimens.borderWidth,
                  ),
                ),
              ),
              child: Text(
                cleanTitle.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.4,
                  height: 1.1,
                  color: AppColors.text,
                ),
              ),
            ),
          ),
          Expanded(
            child:
                fallback ??
                LayoutBuilder(
                  builder: (context, inner) {
                    return builder(
                      context,
                      Size(inner.maxWidth, inner.maxHeight),
                    );
                  },
                ),
          ),
        ],
      ),
    ),
  );
}

String _hotspotPlainText(String raw) {
  var text = raw.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
  text = text.replaceAll(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), r'$1');
  text = text.replaceAll(RegExp(r'\[([^\]]*)\]\([^)]*\)'), r'$1');
  text = text.replaceAll(RegExp(r'\\[a-zA-Z]+'), '');
  text = text.replaceAll(RegExp(r'[#*_`>$|]'), '');
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  return text.isEmpty ? raw.trim() : text;
}

/// Editor de una tarjeta tipo diagrama: imagen base + zonas interactivas.
/// Tocar el tablero (la imagen o sus márgenes blancos) crea una zona; cada
/// bloque de texto se puede arrastrar y queda conectado a su punto de anclaje.
class _DiagramCardEditor extends StatefulWidget {
  const _DiagramCardEditor({
    required this.api,
    required this.draft,
    required this.title,
    required this.cardId,
    required this.hasImage,
    required this.localBytes,
    required this.uploading,
    required this.expanded,
    required this.onPickImage,
    required this.onRemoveImage,
    required this.onChanged,
  });

  final StudyApi api;
  final _CardDraft draft;
  final String title;
  final String? cardId;
  final bool hasImage;
  final Uint8List? localBytes;
  final bool uploading;
  final bool expanded;
  final VoidCallback onPickImage;
  final VoidCallback onRemoveImage;
  final VoidCallback onChanged;

  @override
  State<_DiagramCardEditor> createState() => _DiagramCardEditorState();
}

class _DiagramCardEditorState extends State<_DiagramCardEditor> {
  final TextEditingController _textCtrl = TextEditingController();
  Uint8List? _bytes;
  bool _loadingImage = false;
  String? _imageError;
  int _imageRequest = 0;
  int _idSeq = 0;
  int? _selected;

  @override
  void initState() {
    super.initState();
    _textCtrl.addListener(_onTextChanged);
    _loadImage(initial: true);
  }

  @override
  void didUpdateWidget(covariant _DiagramCardEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.localBytes != oldWidget.localBytes ||
        widget.hasImage != oldWidget.hasImage ||
        widget.cardId != oldWidget.cardId) {
      _loadImage();
    }
    final length = widget.draft.hotspots.length;
    if (_selected != null && _selected! >= length) {
      _selected = null;
      _textCtrl.clear();
    }
  }

  @override
  void dispose() {
    _textCtrl.removeListener(_onTextChanged);
    _textCtrl.dispose();
    super.dispose();
  }

  void _loadImage({bool initial = false}) {
    final request = ++_imageRequest;
    final local = widget.localBytes;
    void apply(VoidCallback fn) {
      if (initial) {
        fn();
      } else {
        setState(fn);
      }
    }

    if (local != null && local.isNotEmpty) {
      apply(() {
        _bytes = local;
        _loadingImage = false;
        _imageError = null;
      });
      return;
    }
    final cardId = widget.cardId;
    if (widget.hasImage && cardId != null && cardId.isNotEmpty) {
      apply(() {
        _bytes = null;
        _loadingImage = true;
        _imageError = null;
      });
      widget.api
          .fetchCardImage(cardId, 'front')
          .then((bytes) {
            if (!mounted || request != _imageRequest) return;
            setState(() {
              _bytes = bytes;
              _loadingImage = false;
            });
          })
          .catchError((_) {
            if (!mounted || request != _imageRequest) return;
            setState(() {
              _loadingImage = false;
              _imageError = 'No se pudo cargar la imagen.';
            });
          });
      return;
    }
    apply(() {
      _bytes = null;
      _loadingImage = false;
      _imageError = null;
    });
  }

  void _select(int? index) {
    setState(() {
      _selected = index;
      if (index != null && index < widget.draft.hotspots.length) {
        final text = widget.draft.hotspots[index].text;
        _textCtrl.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      } else {
        _textCtrl.clear();
      }
    });
  }

  void _onTextChanged() {
    final index = _selected;
    if (index == null || index >= widget.draft.hotspots.length) return;
    final current = widget.draft.hotspots[index];
    if (current.text == _textCtrl.text) return;
    setState(() {
      widget.draft.hotspots[index] = current.copyWith(text: _textCtrl.text);
    });
    widget.onChanged();
  }

  String _nextHotspotId() {
    _idSeq++;
    return 'z${DateTime.now().microsecondsSinceEpoch}_$_idSeq';
  }

  void _addHotspot(Offset local, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    if (widget.draft.hotspots.length >= 60) return;
    final marginX = math.min(_kDiagramPinMargin, size.width / 2);
    final marginY = math.min(_kDiagramPinMargin, size.height / 2);
    final x =
        local.dx.clamp(marginX, size.width - marginX).toDouble() / size.width;
    final y =
        local.dy.clamp(marginY, size.height - marginY).toDouble() / size.height;
    // El bloque nace en el margen lateral más cercano para que la respuesta
    // no quede cortada sobre la imagen.
    final targetX = x <= 0.5 ? 0.20 : 0.80;
    final targetY = (y + (y > 0.5 ? -0.12 : 0.12)).clamp(0.14, 0.86).toDouble();
    final dx = (targetX - x).clamp(-0.8, 0.8).toDouble();
    final dy = (targetY - y).clamp(-0.8, 0.8).toDouble();
    widget.draft.hotspots.add(
      DiagramHotspot(
        id: _nextHotspotId(),
        x: x,
        y: y,
        dx: dx,
        dy: dy,
        text: '',
      ),
    );
    _select(widget.draft.hotspots.length - 1);
    widget.onChanged();
  }

  void _moveHotspot(int index, Offset delta, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final h = widget.draft.hotspots[index];
    final blockWidth = _diagramBlockWidth(size.width);
    final minCenterX = math.min((blockWidth / 2 + 4) / size.width, 0.45);
    final maxCenterX = 1 - minCenterX;
    final minCenterY = math.min(22 / size.height, 0.45);
    final maxCenterY = 1 - minCenterY;
    final nextX = (h.x + h.dx + delta.dx / size.width)
        .clamp(minCenterX, maxCenterX)
        .toDouble();
    final nextY = (h.y + h.dy + delta.dy / size.height)
        .clamp(minCenterY, maxCenterY)
        .toDouble();
    final nextDx = (nextX - h.x).clamp(-1.0, 1.0).toDouble();
    final nextDy = (nextY - h.y).clamp(-1.0, 1.0).toDouble();
    setState(() {
      widget.draft.hotspots[index] = h.copyWith(dx: nextDx, dy: nextDy);
    });
    widget.onChanged();
  }

  void _removeSelected() {
    final index = _selected;
    if (index == null || index >= widget.draft.hotspots.length) return;
    setState(() {
      widget.draft.hotspots.removeAt(index);
      _selected = null;
      _textCtrl.clear();
    });
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.draft.hotspots.length;
    final actions = Wrap(
      spacing: AppDimens.spaceSm,
      runSpacing: AppDimens.spaceSm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        if (widget.hasImage)
          NeobrutalistButtonGroup(
            children: <NeobrutalistButton>[
              NeobrutalistButton(
                label: widget.uploading ? 'Subiendo…' : 'Cambiar imagen',
                icon: Icons.image_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceXs + 2,
                ),
                onPressed: widget.uploading ? null : widget.onPickImage,
              ),
              NeobrutalistButton(
                label: 'Quitar',
                icon: Icons.close_rounded,
                variant: NeobrutalistButtonVariant.danger,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceXs + 2,
                ),
                onPressed: widget.uploading ? null : widget.onRemoveImage,
              ),
            ],
          ),
        Text(
          '$count zona${count == 1 ? '' : 's'}',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w900,
            color: AppColors.muted,
          ),
        ),
      ],
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.hasImage) ...<Widget>[
          actions,
          const SizedBox(height: AppDimens.spaceSm),
        ],
        Text(
          'Toca la imagen o el margen en blanco para crear una zona; arrastra cada bloque para moverlo.',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: AppColors.muted,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        _buildStageArea(context),
        const SizedBox(height: AppDimens.spaceSm),
        _buildSelectedPanel(context),
      ],
    );
    return content;
  }

  Widget _buildStageArea(BuildContext context) {
    Widget placeholder() {
      return Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.all(AppDimens.spaceMd),
        color: AppColors.surfaceLow,
        child: widget.uploading
            ? const CircularProgressIndicator()
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    _imageError != null
                        ? Icons.broken_image_rounded
                        : Icons.account_tree_rounded,
                    size: 36,
                    color: AppColors.muted,
                  ),
                  const SizedBox(height: AppDimens.spaceSm),
                  Text(
                    _imageError ??
                        'Agrega la imagen base del diagrama para empezar.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: AppColors.muted,
                    ),
                  ),
                  const SizedBox(height: AppDimens.spaceSm),
                  NeobrutalistButton(
                    label: 'Agregar imagen',
                    icon: Icons.image_rounded,
                    variant: NeobrutalistButtonVariant.accent,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.spaceMd,
                      vertical: AppDimens.spaceSm,
                    ),
                    onPressed: widget.uploading ? null : widget.onPickImage,
                  ),
                ],
              ),
      );
    }

    Widget body;
    if (_loadingImage) {
      body = LayoutBuilder(
        builder: (context, constraints) => _buildDiagramBoardFrame(
          context: context,
          title: widget.title,
          constraints: constraints,
          builder: (_, _) => const Center(child: CircularProgressIndicator()),
          fallback: const Center(child: CircularProgressIndicator()),
        ),
      );
    } else if (_bytes == null) {
      body = LayoutBuilder(
        builder: (context, constraints) => _buildDiagramBoardFrame(
          context: context,
          title: widget.title,
          constraints: constraints,
          builder: (_, _) => placeholder(),
          fallback: placeholder(),
        ),
      );
    } else {
      body = LayoutBuilder(
        builder: (context, constraints) => _buildDiagramBoardFrame(
          context: context,
          title: widget.title,
          constraints: constraints,
          builder: (context, size) => _buildCanvas(context, size),
        ),
      );
    }
    return widget.expanded ? Expanded(child: body) : body;
  }

  Widget _buildCanvas(BuildContext context, Size size) {
    final hotspots = widget.draft.hotspots;
    return ClipRect(
      child: GestureDetector(
        key: const ValueKey<String>('diagram-editor-canvas'),
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => _addHotspot(details.localPosition, size),
        child: ColoredBox(
          color: AppColors.surface,
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: <Widget>[
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: size.width * _kDiagramImageHorizontalInset,
                    vertical: size.height * _kDiagramImageVerticalInset,
                  ),
                  child: Center(
                    child: Image.memory(
                      _bytes!,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: CustomPaint(
                  painter: _HotspotLinesPainter(
                    hotspots: hotspots,
                    selected: _selected,
                  ),
                ),
              ),
              for (var i = 0; i < hotspots.length; i++)
                _buildBlock(i, hotspots[i], size),
              for (var i = 0; i < hotspots.length; i++)
                _buildPin(i, hotspots[i], size),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPin(int index, DiagramHotspot hotspot, Size size) {
    final selected = _selected == index;
    final anchor = _diagramAnchorPoint(hotspot, size);
    return Positioned(
      left: anchor.dx,
      top: anchor.dy,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _select(index),
          child: Semantics(
            button: true,
            label: 'Zona ${index + 1}',
            child: SizedBox(
              width: 28,
              height: 28,
              child: Center(
                child: Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: selected
                        ? AppColors.subjectCoral
                        : AppColors.accentYellow,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.outline, width: 2),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBlock(int index, DiagramHotspot hotspot, Size size) {
    final selected = _selected == index;
    final empty = hotspot.text.trim().isEmpty;
    final blockWidth = _diagramBlockWidth(size.width);
    final center = _diagramBlockCenter(hotspot, size);
    return Positioned(
      left: center.dx,
      top: center.dy,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: GestureDetector(
          key: ValueKey<String>('diagram-editor-block-$index'),
          onTap: () => _select(index),
          onPanStart: (_) => _select(index),
          onPanUpdate: (details) => _moveHotspot(index, details.delta, size),
          child: Container(
            constraints: BoxConstraints(minWidth: 32, maxWidth: blockWidth),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: selected ? AppColors.accentYellow : AppColors.surface,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              boxShadow: AppShadows.badge,
            ),
            child: Text(
              empty ? 'Respuesta…' : hotspot.text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                height: 1.2,
                color: empty ? AppColors.muted : AppColors.text,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSelectedPanel(BuildContext context) {
    final index = _selected;
    if (index == null || index >= widget.draft.hotspots.length) {
      return Text(
        'Toca una zona o un pin para escribir su respuesta.',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: AppColors.muted,
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceSm),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  'ZONA ${index + 1} · RESPUESTA',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                    color: AppColors.text,
                  ),
                ),
              ),
              NeobrutalistButton(
                key: const ValueKey<String>('diagram-delete-zone'),
                label: 'Eliminar zona',
                icon: Icons.delete_rounded,
                variant: NeobrutalistButtonVariant.danger,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceSm,
                  vertical: AppDimens.spaceXs,
                ),
                onPressed: _removeSelected,
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceXs),
          TextField(
            key: const ValueKey<String>('diagram-zone-text'),
            controller: _textCtrl,
            minLines: 2,
            maxLines: 4,
            keyboardType: TextInputType.multiline,
            style: TextStyle(fontSize: 14, height: 1.4),
            decoration: appInputDecoration('Respuesta (Markdown / LaTeX)'),
          ),
        ],
      ),
    );
  }
}

/// Dibuja las líneas que conectan cada punto de anclaje con su bloque de
/// texto dentro del editor de diagramas.
class _HotspotLinesPainter extends CustomPainter {
  _HotspotLinesPainter({
    required this.hotspots,
    required this.selected,
    this.revealed,
  });

  final List<DiagramHotspot> hotspots;
  final int? selected;
  final Set<int>? revealed;

  @override
  void paint(Canvas canvas, Size size) {
    final dotPaint = Paint()..color = AppColors.accentYellow;
    for (var i = 0; i < hotspots.length; i++) {
      final hotspot = hotspots[i];
      final anchor = _diagramAnchorPoint(hotspot, size);
      final block = _diagramBlockCenter(hotspot, size);
      final isSelected = i == selected;
      final isRevealed = revealed?.contains(i) ?? false;
      final highlighted = isSelected || isRevealed;
      final linePaint = Paint()
        ..color = highlighted ? AppColors.text : AppColors.outline
        ..strokeWidth = highlighted ? 3 : 2
        ..style = PaintingStyle.stroke;
      canvas.drawLine(anchor, block, linePaint);
      canvas.drawCircle(anchor, highlighted ? 6 : 5, dotPaint);
      canvas.drawCircle(
        anchor,
        highlighted ? 6 : 5,
        Paint()
          ..color = AppColors.outline
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _HotspotLinesPainter oldDelegate) => true;
}

class _SetCard extends StatelessWidget {
  const _SetCard({
    required this.set,
    required this.subjectName,
    required this.onStudy,
    required this.onShare,
    required this.onEdit,
    required this.onDelete,
  });

  final StudySet set;
  final String subjectName;
  final VoidCallback? onStudy;
  final VoidCallback? onShare;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final compact = context.isCompact;
    final study = NeobrutalistButton(
      label: set.dueCount > 0 ? 'Estudiar (${set.dueCount})' : 'Estudiar',
      icon: Icons.play_arrow_rounded,
      variant: NeobrutalistButtonVariant.accent,
      expand: compact,
      onPressed: onStudy,
    );
    return NeobrutalistCard(
      backgroundColor: AppColors.surface,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppDimens.spaceLg,
        runSpacing: AppDimens.spaceMd,
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 220, maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  set.name,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: AppDimens.spaceSm,
                  runSpacing: AppDimens.spaceXs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    _SmallPill(label: subjectName.toUpperCase()),
                    _SmallPill(label: '${set.cardCount} TARJETAS'),
                    _SmallPill(
                      label: '${set.dueCount} PARA REPASAR',
                      color: set.dueCount > 0
                          ? AppColors.accentYellow
                          : AppColors.surfaceLow,
                    ),
                  ],
                ),
              ],
            ),
          ),
          Row(
            mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
            children: <Widget>[
              // En el celular la acción principal ocupa el ancho libre.
              if (compact) Expanded(child: study) else study,
              const SizedBox(width: AppDimens.spaceSm),
              NeobrutalistIconButton(
                icon: Icons.link_rounded,
                tooltip: 'Compartir enlace público',
                onPressed: onShare,
              ),
              NeobrutalistIconButton(
                icon: Icons.edit_rounded,
                tooltip: 'Editar set',
                onPressed: onEdit,
              ),
              const SizedBox(width: AppDimens.spaceSm),
              NeobrutalistIconButton(
                icon: Icons.delete_rounded,
                tooltip: 'Eliminar set',
                onPressed: onDelete,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReviewPanel extends StatefulWidget {
  const _ReviewPanel({
    super.key,
    required this.api,
    required this.set,
    required this.onExit,
  });

  final StudyApi api;
  final StudySet set;
  final VoidCallback onExit;

  @override
  State<_ReviewPanel> createState() => _ReviewPanelState();
}

class _ReviewPanelState extends State<_ReviewPanel> {
  bool _loading = true;
  bool _rating = false;
  String? _error;
  List<StudyCard> _queue = const [];
  int _index = 0;
  bool _showBack = false;
  final Set<int> _revealed = <int>{};
  int _reviewed = 0;

  @override
  void initState() {
    super.initState();
    _loadQueue();
  }

  Future<void> _loadQueue() async {
    setState(() {
      _loading = true;
      _error = null;
      _index = 0;
      _showBack = false;
      _revealed.clear();
      _reviewed = 0;
    });
    try {
      final cards = await widget.api.getQueue(widget.set.id, limit: 50);
      if (!mounted) return;
      setState(() {
        _queue = cards;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is StudyApiException
            ? e.message
            : 'No se pudo cargar la cola de repaso.';
        _loading = false;
      });
    }
  }

  Future<void> _rate(String rating) async {
    if (_rating || _index >= _queue.length) return;
    setState(() => _rating = true);
    try {
      await widget.api.reviewCard(_queue[_index].id, rating);
      if (!mounted) return;
      setState(() {
        _reviewed += 1;
        _index += 1;
        _showBack = false;
        _revealed.clear();
        _rating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _rating = false;
        _error = e is StudyApiException
            ? e.message
            : 'No se pudo guardar el repaso.';
      });
    }
  }

  void _toggleFlip() {
    setState(() => _showBack = !_showBack);
  }

  void _restartReviewed() {
    setState(() {
      _index = 0;
      _reviewed = 0;
      _showBack = false;
      _revealed.clear();
      _error = null;
    });
  }

  Future<void> _studyAllCards() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final set = await widget.api.getSet(widget.set.id);
      if (!mounted) return;
      setState(() {
        _queue = set.cards;
        _index = 0;
        _reviewed = 0;
        _showBack = false;
        _revealed.clear();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is StudyApiException
            ? e.message
            : 'No se pudieron cargar las tarjetas del set.';
        _loading = false;
      });
    }
  }

  void _toggleHotspot(int index) {
    setState(() {
      if (!_revealed.add(index)) _revealed.remove(index);
    });
  }

  bool get _isReviewing =>
      !_loading &&
      _error == null &&
      _queue.isNotEmpty &&
      _index < _queue.length;

  @override
  Widget build(BuildContext context) {
    // El repaso vive dentro de la pestaña de flashcards: ocupa el área
    // disponible como un widget más, sin abrir diálogo ni ruta nueva.
    final pad = context.isShort
        ? AppDimens.spaceSm
        : (context.isCompact ? AppDimens.spaceLg : AppDimens.spaceXl);
    return ColoredBox(
      color: AppColors.bg,
      child: Padding(
        padding: EdgeInsets.all(pad),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppDimens.contentMaxWidth,
            ),
            child: _isReviewing ? _buildReviewCard() : _buildStatusView(),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusView() {
    final largeText = context.isCompact && context.hasLargeText;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: Text(
                largeText ? 'Estudiar' : widget.set.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: context.isCompact ? 22 : 34,
                  fontWeight: FontWeight.w900,
                  height: 1,
                  letterSpacing: -0.5,
                  color: AppColors.text,
                ),
              ),
            ),
            const SizedBox(width: AppDimens.spaceSm),
            NeobrutalistIconButton(
              key: const ValueKey<String>('study-review-close'),
              icon: Icons.close_rounded,
              tooltip: 'Cerrar',
              size: 32,
              iconSize: 18,
              onPressed: widget.onExit,
            ),
          ],
        ),
        SizedBox(
          height: context.isShort ? AppDimens.spaceSm : AppDimens.spaceLg,
        ),
        Expanded(child: _buildContent()),
      ],
    );
  }

  Widget _buildContent() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return _CenteredScroll(
        child: _ErrorBox(message: _error!, onRetry: _loadQueue),
      );
    }
    if (_queue.isEmpty) {
      final empty = _EmptyBox(
        icon: Icons.check_circle_rounded,
        title: 'Todo repasado',
        message:
            'No hay tarjetas pendientes en este set. Puedes repetir todas las tarjetas ahora mismo.',
        action: widget.set.cardCount > 0
            ? NeobrutalistButton(
                key: const ValueKey<String>('study-review-all'),
                label: 'Repasar todas',
                icon: Icons.replay_rounded,
                variant: NeobrutalistButtonVariant.accent,
                onPressed: _studyAllCards,
              )
            : null,
      );
      return context.scrollsWholePage
          ? _CenteredScroll(child: empty)
          : Center(child: empty);
    }
    return _CenteredScroll(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.celebration_rounded,
            size: 56,
            color: AppColors.successDeep,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          Text(
            '¡Sesión de repaso completada!',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            'Repasaste $_reviewed tarjeta(s). El servicio ya programó las próximas fechas según tu calificación.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.muted,
            ),
          ),
          const SizedBox(height: AppDimens.spaceLg),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            alignment: WrapAlignment.center,
            children: <Widget>[
              NeobrutalistButton(
                key: const ValueKey<String>('study-review-again'),
                label: 'Estudiar de nuevo',
                icon: Icons.replay_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _restartReviewed,
              ),
              NeobrutalistButton(
                label: 'Listo',
                icon: Icons.done_rounded,
                variant: NeobrutalistButtonVariant.accent,
                onPressed: widget.onExit,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildReviewCard() {
    final card = _queue[_index];
    final ratings = <Widget>[
      _RatingButton(
        label: 'Otra vez',
        hint: '1 min',
        color: AppColors.subjectCoral,
        enabled: !_rating,
        onPressed: () => _rate('again'),
      ),
      _RatingButton(
        label: 'Difícil',
        hint: '6 min / +20%',
        color: AppColors.subjectPeach,
        enabled: !_rating,
        onPressed: () => _rate('hard'),
      ),
      _RatingButton(
        label: 'Bien',
        hint: '1 día o ×facilidad',
        color: AppColors.subjectMint,
        enabled: !_rating,
        onPressed: () => _rate('good'),
      ),
      _RatingButton(
        label: 'Fácil',
        hint: '4 días o ×1.3',
        color: AppColors.subjectBlue,
        enabled: !_rating,
        onPressed: () => _rate('easy'),
      ),
    ];
    final counter = 'CARTA ${_index + 1} / ${_queue.length}';
    final ficha = '${(_index + 1).toString().padLeft(2, '0')} / FICHA';
    final largeText = context.isCompact && context.hasLargeText;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final ratingsArea = context.isCompact
        ? NeobrutalistTileGrid(columns: 2, children: ratings)
        : Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            alignment: WrapAlignment.center,
            children: ratings,
          );
    final showAnswers = card.isDiagram ? _revealed.isNotEmpty : _showBack;
    final cardView = card.isDiagram
        ? Semantics(
            container: true,
            label:
                '$counter. Diagrama con ${card.hotspots.length} zona(s). Toca cada caja para mostrar u ocultar su respuesta.',
            child: _CardFacePanel(
              label: ' ',
              ficha: ficha,
              isBack: false,
              child: _DiagramReviewStage(
                key: ValueKey<String>('study-diagram-${card.id}-$_index'),
                api: widget.api,
                card: card,
                title: widget.set.name,
                revealed: _revealed,
                onToggle: _toggleHotspot,
              ),
            ),
          )
        : MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Semantics(
              button: true,
              label: _showBack
                  ? '$counter. Respuesta visible. Toca para ver la pregunta.'
                  : '$counter. Pregunta visible. Toca para ver la respuesta.',
              onTap: _toggleFlip,
              child: GestureDetector(
                key: const ValueKey<String>('study-review-card'),
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: _toggleFlip,
                child: _FlipCard(
                  key: ValueKey<String>('study-flip-${card.id}-$_index'),
                  showBack: _showBack,
                  front: _CardFacePanel(
                    label: 'PREGUNTA',
                    ficha: ficha,
                    isBack: false,
                    child: _CardFace(
                      api: widget.api,
                      card: card,
                      side: 'front',
                      content: card.frontContent,
                      hasImage: card.hasFrontImage,
                    ),
                  ),
                  back: _CardFacePanel(
                    label: 'RESPUESTA',
                    ficha: ficha,
                    isBack: true,
                    child: _CardFace(
                      api: widget.api,
                      card: card,
                      side: 'back',
                      content: card.backContent,
                      hasImage: card.hasBackImage,
                    ),
                  ),
                ),
              ),
            ),
          );
    final title = largeText ? 'Estudiar' : widget.set.name;
    final header = context.isShort
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                    height: 1,
                    letterSpacing: -0.5,
                    color: AppColors.text,
                  ),
                ),
              ),
              const SizedBox(width: AppDimens.spaceSm),
              _ReviewCounterBadge(label: counter),
              const SizedBox(width: AppDimens.spaceXs),
              NeobrutalistIconButton(
                key: const ValueKey<String>('study-review-close'),
                icon: Icons.close_rounded,
                tooltip: 'Cerrar',
                size: 28,
                iconSize: 16,
                onPressed: widget.onExit,
              ),
            ],
          )
        : context.isCompact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: largeText ? 16 : 22,
                  fontWeight: FontWeight.w900,
                  height: 1,
                  letterSpacing: -0.5,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: AppDimens.spaceSm),
              Row(
                children: <Widget>[
                  Flexible(child: _ReviewCounterBadge(label: counter)),
                  const Spacer(),
                  NeobrutalistIconButton(
                    key: const ValueKey<String>('study-review-close'),
                    icon: Icons.close_rounded,
                    tooltip: 'Cerrar',
                    size: 32,
                    iconSize: 18,
                    onPressed: widget.onExit,
                  ),
                ],
              ),
            ],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 42,
                    fontWeight: FontWeight.w900,
                    height: 1,
                    letterSpacing: -1.2,
                    color: AppColors.text,
                  ),
                ),
              ),
              const SizedBox(width: AppDimens.spaceMd),
              _ReviewCounterBadge(label: counter),
              const SizedBox(width: AppDimens.spaceSm),
              NeobrutalistIconButton(
                key: const ValueKey<String>('study-review-close'),
                icon: Icons.close_rounded,
                tooltip: 'Cerrar',
                size: 34,
                iconSize: 18,
                onPressed: widget.onExit,
              ),
            ],
          );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 940),
      child: SizedBox(
        width: double.infinity,
        height: double.infinity,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            header,
            SizedBox(
              height: context.isShort
                  ? AppDimens.spaceSm
                  : (context.isCompact ? 10 : 16),
            ),
            Expanded(child: cardView),
            SizedBox(
              height: context.isShort ? AppDimens.spaceSm : AppDimens.spaceMd,
            ),
            // El espacio de las calificaciones se reserva también en el
            // anverso: así la tarjeta no cambia de tamaño al girar.
            IgnorePointer(
              ignoring: !showAnswers,
              child: ExcludeSemantics(
                excluding: !showAnswers,
                child: AnimatedOpacity(
                  opacity: showAnswers ? 1 : 0,
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  child: ratingsArea,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Diagrama durante el repaso: la imagen, los pines y los bloques siempre
/// están visibles; el texto de cada bloque permanece oculto hasta que se toca
/// su pin.
class _DiagramReviewStage extends StatefulWidget {
  const _DiagramReviewStage({
    super.key,
    required this.api,
    required this.card,
    required this.title,
    required this.revealed,
    required this.onToggle,
  });

  final StudyApi api;
  final StudyCard card;
  final String title;
  final Set<int> revealed;
  final ValueChanged<int> onToggle;

  @override
  State<_DiagramReviewStage> createState() => _DiagramReviewStageState();
}

class _DiagramReviewStageState extends State<_DiagramReviewStage> {
  late final Future<Uint8List> _imageFuture;

  @override
  void initState() {
    super.initState();
    _imageFuture = widget.api.fetchCardImage(widget.card.id, 'front');
  }

  @override
  Widget build(BuildContext context) {
    final space = _CardFaceSpace.maybeOf(context);
    final maxWidth = (space != null && space.maxWidth.isFinite)
        ? space.maxWidth
        : 320.0;
    final maxHeight = (space != null && space.maxHeight.isFinite)
        ? space.maxHeight
        : 340.0;
    final constraints = BoxConstraints(
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    Widget loading() => const Center(child: CircularProgressIndicator());
    Widget error() => Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.broken_image_rounded, color: AppColors.muted),
          const SizedBox(height: 4),
          Text(
            'Imagen no disponible',
            style: TextStyle(fontSize: 11, color: AppColors.muted),
          ),
        ],
      ),
    );
    return FutureBuilder<Uint8List>(
      future: _imageFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return _buildDiagramBoardFrame(
            context: context,
            title: widget.title,
            constraints: constraints,
            builder: (_, _) => loading(),
            fallback: loading(),
          );
        }
        if (snap.hasError || snap.data == null) {
          return _buildDiagramBoardFrame(
            context: context,
            title: widget.title,
            constraints: constraints,
            builder: (_, _) => error(),
            fallback: error(),
          );
        }
        return _buildDiagramBoardFrame(
          context: context,
          title: widget.title,
          constraints: constraints,
          builder: (context, size) => _buildStage(context, snap.data!, size),
        );
      },
    );
  }

  Widget _buildStage(BuildContext context, Uint8List bytes, Size size) {
    final hotspots = widget.card.hotspots;
    final legend = _buildLegend(context, hotspots, size);
    final hint = widget.revealed.isEmpty
        ? Positioned(
            left: 8,
            right: 8,
            bottom: 8,
            child: Center(
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    border: Border.all(color: AppColors.outline, width: 1.5),
                    boxShadow: AppShadows.badge,
                  ),
                  child: Text(
                    'Toca la caja con el número para revelar',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: AppColors.text,
                    ),
                  ),
                ),
              ),
            ),
          )
        : const SizedBox.shrink();
    return ClipRect(
      child: ColoredBox(
        color: AppColors.surface,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: <Widget>[
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: size.width * _kDiagramImageHorizontalInset,
                  vertical: size.height * _kDiagramImageVerticalInset,
                ),
                child: Center(
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: CustomPaint(
                painter: _HotspotLinesPainter(
                  hotspots: hotspots,
                  selected: null,
                  revealed: widget.revealed,
                ),
              ),
            ),
            for (var i = 0; i < hotspots.length; i++)
              _buildBlock(context, i, hotspots[i], size),
            for (var i = 0; i < hotspots.length; i++)
              _buildPin(context, i, hotspots[i], size),
            hint,
            legend,
          ],
        ),
      ),
    );
  }

  Widget _buildLegend(
    BuildContext context,
    List<DiagramHotspot> hotspots,
    Size size,
  ) {
    final indices =
        widget.revealed
            .where((index) => index >= 0 && index < hotspots.length)
            .toList()
          ..sort();
    if (indices.isEmpty) return const SizedBox.shrink();
    final entries = <String>[
      for (final index in indices)
        '${index + 1}) ${_hotspotPlainText(hotspots[index].text)}',
    ];
    final fontSize = context.isCompact ? 8.5 : 10.0;
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = scaler.scale(fontSize) * 1.35;
    final maxLines = math.max(1, ((size.height * 0.5) / lineHeight).floor());
    return Positioned(
      left: 6,
      bottom: 6,
      child: IgnorePointer(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: size.width * 0.46),
          child: Container(
            key: const ValueKey<String>('diagram-review-legend'),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: AppColors.surface,
              border: Border.all(color: AppColors.outline, width: 1.5),
              boxShadow: AppShadows.badge,
            ),
            child: Text(
              entries.join('\n'),
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: FontWeight.w800,
                height: 1.35,
                color: AppColors.text,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPin(
    BuildContext context,
    int index,
    DiagramHotspot hotspot,
    Size size,
  ) {
    final revealed = widget.revealed.contains(index);
    final anchor = _diagramAnchorPoint(hotspot, size);
    return Positioned(
      left: anchor.dx,
      top: anchor.dy,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: SizedBox(
              key: ValueKey<String>('diagram-review-pin-$index'),
              width: 30,
              height: 30,
              child: Center(
                child: Container(
                  width: 13,
                  height: 13,
                  decoration: BoxDecoration(
                    color: revealed
                        ? AppColors.subjectCoral
                        : AppColors.accentYellow,
                    shape: BoxShape.circle,
                    border: Border.all(color: AppColors.outline, width: 2),
                    boxShadow: revealed ? AppShadows.badge : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBlock(
    BuildContext context,
    int index,
    DiagramHotspot hotspot,
    Size size,
  ) {
    final systemScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final base = context.isCompact ? 12.0 : 14.0;
    final factor = (base / 14) * systemScale;
    final blockWidth = _diagramBlockWidth(size.width);
    final center = _diagramBlockCenter(hotspot, size);
    final edgeDistance = math.min(center.dy, size.height - center.dy);
    final maxBlockHeight = math.max(
      36.0,
      math.min(size.height * 0.55, edgeDistance * 2 - 12),
    );
    final revealed = widget.revealed.contains(index);
    return Positioned(
      left: center.dx,
      top: center.dy,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: GestureDetector(
          key: ValueKey<String>('diagram-review-block-$index'),
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.onToggle(index),
          child: Semantics(
            button: true,
            label:
                'Zona ${index + 1}: ${revealed ? 'ocultar respuesta' : 'mostrar respuesta'}',
            child: Container(
              constraints: BoxConstraints(
                minWidth: 32,
                maxWidth: blockWidth,
                maxHeight: maxBlockHeight,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: revealed ? AppColors.accentYellow : AppColors.surface,
                border: Border.all(
                  color: AppColors.outline,
                  width: AppDimens.borderWidth,
                ),
                boxShadow: AppShadows.badge,
              ),
              child: revealed
                  ? SingleChildScrollView(
                      primary: false,
                      physics: const ClampingScrollPhysics(),
                      child: MediaQuery(
                        data: MediaQuery.of(
                          context,
                        ).copyWith(textScaler: TextScaler.linear(factor)),
                        child: NoteMarkdownBody(content: hotspot.text),
                      ),
                    )
                  : Center(
                      widthFactor: 1,
                      heightFactor: 1,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${index + 1}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w900,
                            height: 1,
                            color: AppColors.text,
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Cara física de una flashcard. Ambas caras se apilan en el mismo espacio
/// para que el giro no cambie el tamaño de la tarjeta a mitad de camino.
class _CardFacePanel extends StatelessWidget {
  const _CardFacePanel({
    required this.label,
    required this.ficha,
    required this.isBack,
    required this.child,
  });

  final String label;
  final String ficha;
  final bool isBack;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final padding = context.isShort
        ? AppDimens.spaceSm
        : (context.isCompact ? AppDimens.spaceMd : AppDimens.spaceLg);
    final labelColor = isBack ? AppColors.surface : AppColors.accentYellow;
    return Container(
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: isBack ? AppColors.accentYellow : AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidthThick,
        ),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceMd,
                vertical: 5,
              ),
              decoration: BoxDecoration(
                color: labelColor,
                border: Border.all(
                  color: AppColors.outline,
                  width: AppDimens.borderWidth,
                ),
                boxShadow: AppShadows.badge,
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                  color: AppColors.text,
                ),
              ),
            ),
          ),
          SizedBox(
            height: context.isShort ? AppDimens.spaceXs : AppDimens.spaceMd,
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // El contenido se ajusta al espacio disponible: si el texto
                // es largo, se reduce en lugar de desbordar o quedar cortado.
                return Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.center,
                    child: SizedBox(
                      width: constraints.maxWidth,
                      child: _CardFaceSpace(
                        maxWidth: constraints.maxWidth,
                        maxHeight: constraints.maxHeight,
                        child: child,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          SizedBox(
            height: context.isShort ? AppDimens.spaceXs : AppDimens.spaceSm,
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              ficha,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                fontWeight: FontWeight.w900,
                letterSpacing: 1,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Insignia superior con el avance de la sesión (p. ej. «CARTA 2 / 6»).
class _ReviewCounterBadge extends StatelessWidget {
  const _ReviewCounterBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.6,
            color: AppColors.text,
          ),
        ),
      ),
    );
  }
}

/// Giro 3D horizontal entre el anverso y el reverso. En cada instante se pinta
/// una sola cara, así la tarjeta gira como una pieza física y no se ven dos
/// cartas superpuestas durante la animación.
class _FlipCard extends StatefulWidget {
  const _FlipCard({
    super.key,
    required this.showBack,
    required this.front,
    required this.back,
  });

  final bool showBack;
  final Widget front;
  final Widget back;

  @override
  State<_FlipCard> createState() => _FlipCardState();
}

class _FlipCardState extends State<_FlipCard>
    with SingleTickerProviderStateMixin {
  static const Duration _flipDuration = Duration(milliseconds: 700);

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _flipDuration,
    value: widget.showBack ? 1 : 0,
  );
  late final Animation<double> _angle = Tween<double>(
    begin: 0,
    end: math.pi,
  ).animate(CurvedAnimation(parent: _controller, curve: AppMotion.standard));
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      _controller.value = widget.showBack ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(covariant _FlipCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.showBack == oldWidget.showBack) return;
    if (_reduceMotion) {
      _controller.value = widget.showBack ? 1 : 0;
    } else if (widget.showBack) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      // Margen para la sombra dura: el giro se recorta al espacio de la
      // tarjeta y no invade el título ni las calificaciones.
      child: Padding(
        padding: const EdgeInsets.only(right: 4, bottom: 4),
        child: AnimatedBuilder(
          animation: _angle,
          builder: (context, _) {
            final angle = _angle.value;
            // Hasta el canto se ve el anverso; desde el canto, el reverso.
            final showingBack = angle > math.pi / 2;
            final rotation = showingBack ? angle - math.pi : angle;
            return Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.0005)
                ..rotateY(rotation),
              child: showingBack ? widget.back : widget.front,
            );
          },
        ),
      ),
    );
  }
}

class _RatingButton extends StatelessWidget {
  const _RatingButton({
    required this.label,
    required this.hint,
    required this.color,
    required this.enabled,
    required this.onPressed,
  });

  final String label;
  final String hint;
  final Color color;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: enabled ? onPressed : null,
      child: Container(
        constraints: BoxConstraints(minWidth: context.isCompact ? 0 : 126),
        padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.spaceMd,
          vertical: AppDimens.spaceSm,
        ),
        decoration: BoxDecoration(
          color: enabled ? color : AppColors.surfaceLow,
          border: Border.all(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
          boxShadow: enabled ? AppShadows.badge : const <BoxShadow>[],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                ),
              ),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                hint,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: AppColors.muted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Espacio real disponible dentro de una cara de la tarjeta. El texto lo usa
/// para elegir automáticamente el tamaño de letra que mejor llena la carta.
class _CardFaceSpace extends InheritedWidget {
  const _CardFaceSpace({
    required this.maxWidth,
    required this.maxHeight,
    required super.child,
  });

  final double maxWidth;
  final double maxHeight;

  static _CardFaceSpace? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<_CardFaceSpace>();
  }

  @override
  bool updateShouldNotify(_CardFaceSpace oldWidget) {
    return maxWidth != oldWidget.maxWidth || maxHeight != oldWidget.maxHeight;
  }
}

class _CardFace extends StatelessWidget {
  const _CardFace({
    required this.api,
    required this.card,
    required this.side,
    required this.content,
    required this.hasImage,
  });

  final StudyApi api;
  final StudyCard card;
  final String side;
  final String content;
  final bool hasImage;

  @override
  Widget build(BuildContext context) {
    final text = content.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (text.isNotEmpty)
          _CardMarkdown(
            content: text,
            reservedHeight: hasImage
                ? (context.isCompact || context.isShort ? 140 : 220) +
                      AppDimens.spaceMd
                : 0,
          ),
        if (text.isEmpty && !hasImage)
          Text(
            'Sin contenido',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.muted,
            ),
          ),
        if (hasImage) ...<Widget>[
          if (text.isNotEmpty) const SizedBox(height: AppDimens.spaceMd),
          Center(
            child: _StudyCardImage(
              api: api,
              cardId: card.id,
              side: side,
              height: context.isCompact || context.isShort ? 140 : 220,
            ),
          ),
        ],
      ],
    );
  }
}

/// Contenido de una cara siempre renderizado como Markdown. Elige el tamaño
/// de letra más grande que quepa en el espacio libre para que un texto largo
/// se reparta por toda la carta en vez de quedar como un bloque angosto al
/// centro. Si el cálculo no alcanza, el panel lo reduce con [FittedBox].
class _CardMarkdown extends StatelessWidget {
  const _CardMarkdown({required this.content, this.reservedHeight = 0});

  final String content;
  final double reservedHeight;

  List<String> _visibleLines() {
    final lines = <String>[];
    for (final raw in content.split('\n')) {
      var line = raw.trim();
      if (line.isEmpty) {
        lines.add('');
        continue;
      }
      line = line.replaceFirst(RegExp(r'^#{1,6}\s+'), '');
      line = line.replaceFirst(RegExp(r'^[-*+]\s+'), '');
      line = line.replaceFirst(RegExp(r'^\d+\.\s+'), '');
      line = line.replaceAllMapped(
        RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
        (m) => m.group(1) ?? '',
      );
      line = line.replaceAll(RegExp(r'[*_`$>|]'), '');
      lines.add(line);
    }
    return lines;
  }

  double _fitFontSize(BuildContext context) {
    final maxSize = context.isCompact ? 20.0 : (context.isShort ? 26.0 : 40.0);
    final space = _CardFaceSpace.maybeOf(context);
    if (space == null ||
        !space.maxWidth.isFinite ||
        !space.maxHeight.isFinite) {
      return maxSize;
    }
    final width = space.maxWidth;
    final height = space.maxHeight - reservedHeight;
    if (width <= 0 || height <= 0) return maxSize;
    final lines = _visibleLines();

    double estimatedHeight(double size) {
      var total = 0.0;
      var blanks = 0;
      for (final line in lines) {
        if (line.trim().isEmpty) {
          blanks++;
          continue;
        }
        if (blanks > 0) {
          total += size * 0.45 * blanks;
          blanks = 0;
        }
        final approxWidth = line.length * size * 0.54;
        final wrapped = math.max(1, (approxWidth / width).ceil());
        total += wrapped * size * 1.5;
      }
      return total;
    }

    if (estimatedHeight(maxSize) <= height * 0.98) return maxSize;
    var low = 7.0;
    var high = maxSize;
    for (var i = 0; i < 12; i++) {
      final mid = (low + high) / 2;
      if (estimatedHeight(mid) <= height * 0.98) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return low;
  }

  @override
  Widget build(BuildContext context) {
    final base = _fitFontSize(context);
    final systemScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final factor = (base / 14) * systemScale;
    return MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(factor)),
      child: NoteMarkdownBody(content: content, center: true),
    );
  }
}

class _StudyCardImage extends StatefulWidget {
  const _StudyCardImage({
    required this.api,
    required this.cardId,
    required this.side,
    this.height = 200,
  });

  final StudyApi api;
  final String cardId;
  final String side;
  final double height;

  @override
  State<_StudyCardImage> createState() => _StudyCardImageState();
}

class _StudyCardImageState extends State<_StudyCardImage> {
  late Future<Uint8List> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.api.fetchCardImage(widget.cardId, widget.side);
  }

  @override
  void didUpdateWidget(covariant _StudyCardImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cardId != widget.cardId ||
        oldWidget.side != widget.side ||
        oldWidget.api != widget.api) {
      _future = widget.api.fetchCardImage(widget.cardId, widget.side);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snap) {
        Widget child;
        if (snap.connectionState != ConnectionState.done) {
          child = const SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(strokeWidth: 2),
          );
        } else if (snap.hasError || snap.data == null) {
          child = Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.broken_image_rounded, color: AppColors.muted),
              SizedBox(height: 4),
              Text(
                'Imagen no disponible',
                style: TextStyle(fontSize: 11, color: AppColors.muted),
              ),
            ],
          );
        } else {
          child = Image.memory(snap.data!, fit: BoxFit.contain);
        }
        return Container(
          height: widget.height,
          width: double.infinity,
          alignment: Alignment.center,
          padding: const EdgeInsets.all(AppDimens.spaceSm),
          decoration: BoxDecoration(
            color: AppColors.surfaceLow,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
          ),
          child: child,
        );
      },
    );
  }
}

// =========================================================================
// Shared bits
// =========================================================================

class _StatBlock extends StatelessWidget {
  const _StatBlock({
    required this.label,
    required this.value,
    required this.hint,
    required this.color,
  });

  final String label;
  final String value;
  final String hint;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 160),
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: color,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.7,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
          Text(
            hint,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppColors.text,
            ),
          ),
        ],
      ),
    );
  }
}

class _SmallPill extends StatelessWidget {
  const _SmallPill({required this.label, this.color});
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color ?? AppColors.surfaceLow,
        border: Border.all(color: AppColors.outline, width: 1.5),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.4,
          color: AppColors.text,
        ),
      ),
    );
  }
}

/// Centra [child] y lo deja desplazar cuando no cabe (texto ampliado).
class _CenteredScroll extends StatelessWidget {
  const _CenteredScroll({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        // Espacio para la sombra dura del contenido.
        padding: const EdgeInsets.only(right: 4, bottom: 4),
        child: child,
      ),
    );
  }
}

class _EmptyBox extends StatelessWidget {
  const _EmptyBox({
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceXl),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 44, color: AppColors.muted),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.muted,
            ),
          ),
          if (action != null) ...<Widget>[
            const SizedBox(height: AppDimens.spaceMd),
            action!,
          ],
        ],
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      decoration: BoxDecoration(
        color: AppColors.errorTint,
        border: Border.all(
          color: AppColors.error,
          width: AppDimens.borderWidth,
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.error_outline_rounded, color: AppColors.errorDeep),
          const SizedBox(width: AppDimens.spaceSm),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: AppColors.errorInk,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.spaceSm),
          NeobrutalistButton(
            label: 'Reintentar',
            variant: NeobrutalistButtonVariant.secondary,
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: AppDimens.spaceSm,
            ),
            onPressed: onRetry,
          ),
        ],
      ),
    );
  }
}

Future<String?> _showSubjectPicker(
  BuildContext context,
  List<AcademicSubject> subjects, {
  required String? selectedId,
  required bool allowAll,
}) {
  return showNeobrutalistDialog<String>(
    context: context,
    dialog: NeobrutalistDialog(
      title: 'Elegir curso',
      cancelLabel: 'Cancelar',
      maxWidth: 520,
      content: SizedBox(
        width: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (allowAll)
              Padding(
                padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
                child: NeobrutalistButton(
                  label: 'Todos los cursos',
                  icon: Icons.all_inclusive_rounded,
                  variant: selectedId == null
                      ? NeobrutalistButtonVariant.accent
                      : NeobrutalistButtonVariant.secondary,
                  expand: true,
                  onPressed: () => Navigator.of(context).pop('__all__'),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
                child: NeobrutalistButton(
                  label: 'Sin curso',
                  icon: Icons.remove_circle_outline_rounded,
                  variant: selectedId == null
                      ? NeobrutalistButtonVariant.accent
                      : NeobrutalistButtonVariant.secondary,
                  expand: true,
                  onPressed: () => Navigator.of(context).pop(''),
                ),
              ),
            if (subjects.isEmpty)
              Padding(
                padding: const EdgeInsets.all(AppDimens.spaceMd),
                child: Text(
                  'No se pudieron cargar tus cursos. Puedes usar «Sin curso».',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.muted,
                  ),
                ),
              )
            else
              ConstrainedBox(
                // En el celular se desplaza el diálogo: una lista con scroll
                // propio se quedaba con el gesto y tapaba el último curso.
                constraints: BoxConstraints(
                  maxHeight: context.scrollsWholePage ? double.infinity : 340,
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  physics: context.scrollsWholePage
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  itemCount: subjects.length,
                  separatorBuilder: (_, _) => SizedBox(
                    height: context.isCompact
                        ? AppDimens.spaceSm
                        : AppDimens.spaceXs,
                  ),
                  itemBuilder: (context, i) {
                    final s = subjects[i];
                    final selected = selectedId == s.id;
                    return NeobrutalistButton(
                      label: s.name,
                      labelLines: 3,
                      variant: selected
                          ? NeobrutalistButtonVariant.accent
                          : NeobrutalistButtonVariant.secondary,
                      expand: true,
                      onPressed: () => Navigator.of(context).pop(s.id),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

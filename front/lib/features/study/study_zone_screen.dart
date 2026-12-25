import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show ImageFilter;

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

  Future<void> _openReview(StudySet set) async {
    await showNeobrutalistDialog<void>(
      context: context,
      barrierDismissible: false,
      dialog: _ReviewDialog(api: _api, set: set),
    );
    if (!mounted) return;
    await _loadSets();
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
              // En el celular la cabecera se desplaza con cada pestaña (fija,
              // ocupaba media pantalla); la sesión en curso sigue a la vista.
              if (!context.scrollsWholePage) _buildHeader(),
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
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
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
      child: context.scrollsWholePage
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[_buildHeader(), content],
            )
          : content,
    );
  }

  Widget _buildFlashcardsTab() {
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
    if (context.scrollsWholePage) {
      return RefreshIndicator(
        onRefresh: _loadSets,
        child: CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(child: _buildHeader()),
            SliverToBoxAdapter(child: filters),
            _buildSetsSliver(),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        filters,
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadSets,
            child: CustomScrollView(slivers: <Widget>[_buildSetsSliver()]),
          ),
        ),
      ],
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
    this.frontLocalBytes,
    this.backLocalBytes,
  });

  final String? id;
  String frontContent;
  String backContent;
  String? frontImageFileId;
  String? frontImageUrl;
  String? backImageFileId;
  String? backImageUrl;
  Uint8List? frontLocalBytes;
  Uint8List? backLocalBytes;

  bool get hasFrontImage => (frontImageFileId ?? '').trim().isNotEmpty;
  bool get hasBackImage => (backImageFileId ?? '').trim().isNotEmpty;

  bool get isEmpty =>
      frontContent.trim().isEmpty &&
      backContent.trim().isEmpty &&
      !hasFrontImage &&
      !hasBackImage;

  StudyCardInput toInput() => StudyCardInput(
    id: id,
    frontContent: frontContent,
    backContent: backContent,
    frontImageFileId: frontImageFileId,
    frontImageUrl: frontImageUrl,
    backImageFileId: backImageFileId,
    backImageUrl: backImageUrl,
  );

  factory _CardDraft.fromCard(StudyCard c) => _CardDraft(
    id: c.id,
    frontContent: c.frontContent,
    backContent: c.backContent,
    frontImageFileId: c.frontImageFileId,
    frontImageUrl: c.frontImageUrl,
    backImageFileId: c.backImageFileId,
    backImageUrl: c.backImageUrl,
  );

  _CardDraft copy() => _CardDraft(
    id: id,
    frontContent: frontContent,
    backContent: backContent,
    frontImageFileId: frontImageFileId,
    frontImageUrl: frontImageUrl,
    backImageFileId: backImageFileId,
    backImageUrl: backImageUrl,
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
      dialog: _CardEditorDialog(api: widget.api, draft: seed),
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
                  'Anverso: ${_preview(card.frontContent)}${card.hasFrontImage ? ' [imagen]' : ''}',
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
                  'Reverso: ${_preview(card.backContent)}${card.hasBackImage ? ' [imagen]' : ''}',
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
  const _CardEditorDialog({required this.api, required this.draft});
  final StudyApi api;
  final _CardDraft draft;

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
    _draft.frontContent = _front.text;
    _draft.backContent = _back.text;
    if (_draft.isEmpty) {
      setState(() => _error = 'Agrega texto o una imagen en al menos un lado.');
      return;
    }
    Navigator.of(context).pop(_draft.copy());
  }

  @override
  Widget build(BuildContext context) {
    // En el celular se desplaza todo el formulario: con el teclado abierto no
    // queda alto para que el texto estire su propia área.
    final scrollsAll = context.scrollsWholePage;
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
    return NeobrutalistDialog(
      title: _draft.id == null ? 'Nueva tarjeta' : 'Editar tarjeta',
      maxWidth: 940,
      expandContent: !scrollsAll,
      content: DefaultTabController(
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
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppDimens.spaceSm),
                child: Text(
                  _error!,
                  style: TextStyle(
                    color: AppColors.error,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ),
            if (scrollsAll)
              Builder(
                builder: (context) {
                  final tabs = DefaultTabController.of(context);
                  return AnimatedBuilder(
                    animation: tabs,
                    builder: (_, _) => sides[tabs.index],
                  );
                },
              )
            else
              Expanded(child: TabBarView(children: sides)),
          ],
        ),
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

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog({required this.api, required this.set});
  final StudyApi api;
  final StudySet set;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  bool _loading = true;
  bool _rating = false;
  String? _error;
  List<StudyCard> _queue = const [];
  int _index = 0;
  bool _showBack = false;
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

  @override
  Widget build(BuildContext context) {
    // Con texto ampliado o el celular acostado, el nombre del set y el botón
    // del pie (repite la «x») no dejaban lugar para la tarjeta.
    final largeText = context.isCompact && context.hasLargeText;
    return NeobrutalistDialog(
      // Cada tarjeta empieza desde arriba.
      key: ValueKey<int>(_index),
      title: largeText ? 'Estudiar' : 'Estudiar · ${widget.set.name}',
      maxWidth: 840,
      expandContent: !_scrollsWithButtons,
      cancelLabel: largeText || context.isShort ? null : 'Cerrar',
      onClose: () => Navigator.of(context).pop(),
      content: _buildContent(),
    );
  }

  /// Con el celular acostado la tarjeta y los botones se desplazan juntos: con
  /// los botones fijos, la respuesta quedaba fuera de la vista.
  bool get _scrollsWithButtons =>
      context.isShort && !_loading && _error == null && _index < _queue.length;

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
      const empty = _EmptyBox(
        icon: Icons.check_circle_rounded,
        title: 'Todo repasado',
        message:
            'No hay tarjetas pendientes en este set. Vuelve más tarde para repasar las que toquen.',
      );
      return context.scrollsWholePage
          ? const _CenteredScroll(child: empty)
          : empty;
    }
    if (_index >= _queue.length) {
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
            NeobrutalistButton(
              label: 'Listo',
              icon: Icons.done_rounded,
              variant: NeobrutalistButtonVariant.accent,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      );
    }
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
    final cardView = Container(
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'ANVERSO',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.8,
              color: AppColors.muted,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          _CardFace(
            api: widget.api,
            card: card,
            side: 'front',
            content: card.frontContent,
            hasImage: card.hasFrontImage,
          ),
          if (_showBack) ...<Widget>[
            Divider(
              height: AppDimens.spaceXl,
              thickness: AppDimens.borderWidth,
              color: AppColors.border,
            ),
            Text(
              'REVERSO',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.8,
                color: AppColors.muted,
              ),
            ),
            const SizedBox(height: AppDimens.spaceSm),
            _CardFace(
              api: widget.api,
              card: card,
              side: 'back',
              content: card.backContent,
              hasImage: card.hasBackImage,
            ),
          ],
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                'Tarjeta ${_index + 1} de ${_queue.length}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.5,
                  color: AppColors.muted,
                ),
              ),
            ),
            _SmallPill(label: _stateLabel(card.state)),
          ],
        ),
        const SizedBox(height: AppDimens.spaceSm),
        if (_scrollsWithButtons)
          cardView
        else
          Expanded(
            child: SingleChildScrollView(
              // En el celular la tarjeta usa todo el ancho (y deja ver su
              // sombra).
              padding: context.isCompact
                  ? const EdgeInsets.only(right: 4, bottom: 4)
                  : const EdgeInsets.all(AppDimens.spaceLg),
              child: cardView,
            ),
          ),
        const SizedBox(height: AppDimens.spaceMd),
        if (!_showBack)
          NeobrutalistButton(
            label: 'Mostrar respuesta',
            icon: Icons.visibility_rounded,
            variant: NeobrutalistButtonVariant.accent,
            expand: true,
            onPressed: () => setState(() => _showBack = true),
          )
        else
          // En el celular, de a dos y del mismo ancho.
          context.isCompact
              ? NeobrutalistTileGrid(columns: 2, children: ratings)
              : Wrap(
                  spacing: AppDimens.spaceSm,
                  runSpacing: AppDimens.spaceSm,
                  alignment: WrapAlignment.center,
                  children: ratings,
                ),
      ],
    );
  }

  String _stateLabel(String state) {
    switch (state) {
      case 'learning':
        return 'APRENDIENDO';
      case 'review':
        return 'REPASO';
      case 'relearning':
        return 'REAPRENDIENDO';
      default:
        return 'NUEVA';
    }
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (content.trim().isNotEmpty)
          NoteMarkdownBody(content: content)
        else if (!hasImage)
          Text('Sin contenido', style: TextStyle(color: AppColors.muted)),
        if (hasImage) ...<Widget>[
          if (content.trim().isNotEmpty)
            const SizedBox(height: AppDimens.spaceMd),
          _StudyCardImage(api: api, cardId: card.id, side: side, height: 220),
        ],
      ],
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
  });

  final IconData icon;
  final String title;
  final String message;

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

import 'package:flutter/material.dart';

import '../../core/models/social_models.dart';
import '../../core/services/profile_service.dart';
import '../../core/services/session_manager.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/user_avatar.dart';
import '../academic/academic_api.dart';
import '../academic/academic_models.dart';
import '../notes/notes_api.dart';

const List<String> _months = [
  'ENE',
  'FEB',
  'MAR',
  'ABR',
  'MAY',
  'JUN',
  'JUL',
  'AGO',
  'SEP',
  'OCT',
  'NOV',
  'DIC',
];

const List<String> _weekdays = [
  'LUN',
  'MAR',
  'MIÉ',
  'JUE',
  'VIE',
  'SÁB',
  'DOM',
];

/// `academic.subjects.status` de una materia que se está cursando.
const String _subjectInProgress = 'in_progress';

/// Pantalla de inicio: resumen del día con cursos en curso, grupos,
/// invitaciones, apuntes recientes y próximas fechas.
///
/// Cada bloque carga de forma independiente y best-effort: si un servicio
/// falla, el resto de la página sigue funcionando y solo esa tarjeta muestra
/// su propio aviso con botón de reintento.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.userData,
    this.onOpenCourses,
    this.onOpenGroups,
    this.onOpenNotes,
    this.onOpenSchedule,
    this.onOpenCalculator,
    this.onCreateNote,
    AcademicApi? academicApi,
    NotesApi? notesApi,
    SocialService? socialService,
  }) : _academicOverride = academicApi,
       _notesOverride = notesApi,
       _socialOverride = socialService;

  final Map<String, dynamic>? userData;
  final VoidCallback? onOpenCourses;
  final VoidCallback? onOpenGroups;
  final VoidCallback? onOpenNotes;
  final VoidCallback? onOpenSchedule;
  final VoidCallback? onOpenCalculator;
  final VoidCallback? onCreateNote;
  final AcademicApi? _academicOverride;
  final NotesApi? _notesOverride;
  final SocialService? _socialOverride;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final AcademicApi _academic;
  late final NotesApi _notesApi;
  late final SocialService _social;

  bool _coursesLoading = true;
  bool _groupsLoading = true;
  bool _notesLoading = true;
  bool _eventsLoading = true;

  String? _coursesError;
  String? _groupsError;
  String? _notesError;
  String? _eventsError;

  List<AcademicSubject> _courses = const [];
  int _coursesTotal = 0;
  List<GroupCard> _groups = const [];
  List<GroupInvitation> _invitations = const [];
  int _invitationsTotal = 0;
  List<RemoteNote> _notes = const [];
  List<AcademicCalendarEvent> _events = const [];

  @override
  void initState() {
    super.initState();
    _academic = widget._academicOverride ?? AcademicApi();
    _notesApi = widget._notesOverride ?? NotesApi();
    _social = widget._socialOverride ?? SocialService();
    ProfileService.current.addListener(_onProfileChanged);
    _loadAll();
  }

  @override
  void dispose() {
    ProfileService.current.removeListener(_onProfileChanged);
    if (widget._academicOverride == null) _academic.dispose();
    if (widget._notesOverride == null) _notesApi.dispose();
    if (widget._socialOverride == null) _social.dispose();
    super.dispose();
  }

  void _onProfileChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadAll() async {
    await Future.wait([
      _loadCourses(),
      _loadGroups(),
      _loadNotes(),
      _loadEvents(),
    ]);
  }

  Future<void> _loadCourses() async {
    setState(() {
      _coursesLoading = true;
      _coursesError = null;
    });
    try {
      final curricula = await _academic.listCurricula();
      var failed = 0;
      final subjects = <AcademicSubject>[];
      final lists = await Future.wait(
        curricula.map((curriculum) async {
          try {
            return await _academic.listSubjects(curriculum.id);
          } catch (_) {
            failed++;
            return const <AcademicSubject>[];
          }
        }),
      );
      for (final list in lists) {
        subjects.addAll(list);
      }
      if (curricula.isNotEmpty && failed == curricula.length) {
        throw AcademicApiException('No se pudieron cargar tus cursos.');
      }
      final active =
          subjects.where((s) => s.status == _subjectInProgress).toList()
            ..sort((a, b) => (b.semester ?? 0).compareTo(a.semester ?? 0));
      if (!mounted) return;
      setState(() {
        _courses = active.take(5).toList();
        _coursesTotal = active.length;
        _coursesLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _coursesError = 'No se pudieron cargar tus cursos.';
        _coursesLoading = false;
      });
    }
  }

  Future<void> _loadGroups() async {
    setState(() {
      _groupsLoading = true;
      _groupsError = null;
    });
    // Ambas llamadas en paralelo. `SocialService` comparte la petición en
    // vuelo con el shell, así que al arrancar no se duplican.
    final overviewFuture = _social.getOverview();
    final invitationsFuture = _social
        .listPendingInvitations()
        .then<List<GroupInvitation>>((value) => value)
        .catchError((Object _) => const <GroupInvitation>[]);
    try {
      final overview = await overviewFuture;
      final invitations = await invitationsFuture;
      if (!mounted) return;
      setState(() {
        _groups = overview.groups;
        _invitations = invitations.take(3).toList();
        _invitationsTotal = invitations.length;
        _groupsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _groupsError = 'No se pudieron cargar tus grupos.';
        _groupsLoading = false;
      });
    }
  }

  Future<void> _loadNotes() async {
    setState(() {
      _notesLoading = true;
      _notesError = null;
    });
    try {
      // Solo mostramos 5: pedir 20 (en vez de 50) reduce payload y el lote
      // de interacciones. El backend lista por created_at, así que 20 da
      // margen razonable para ordenar por updated_at en el cliente.
      final all = await _notesApi.listMyNotes(limit: 20);
      final sorted = <RemoteNote>[...all]
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (!mounted) return;
      setState(() {
        _notes = sorted.take(5).toList();
        _notesLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _notesError = 'No se pudieron cargar tus apuntes.';
        _notesLoading = false;
      });
    }
  }

  Future<void> _loadEvents() async {
    setState(() {
      _eventsLoading = true;
      _eventsError = null;
    });
    try {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final all = await _academic.listCalendarEvents(from: today);
      final upcoming = all.where((event) {
        final date = _eventDate(event);
        return date != null && !date.isBefore(today);
      }).toList()..sort((a, b) => _eventDate(a)!.compareTo(_eventDate(b)!));
      if (!mounted) return;
      setState(() {
        _events = upcoming.take(5).toList();
        _eventsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _eventsError = 'No se pudieron cargar tus fechas.';
        _eventsLoading = false;
      });
    }
  }

  static DateTime? _eventDate(AcademicCalendarEvent event) {
    final parsed = DateTime.tryParse(event.eventDate);
    if (parsed == null) return null;
    return DateTime(parsed.year, parsed.month, parsed.day);
  }

  String get _displayName {
    final profileName = ProfileService.current.value?.displayName.trim() ?? '';
    if (profileName.isNotEmpty) return profileName;
    final raw =
        widget.userData?['display_name'] ??
        SessionManager.user?['display_name'];
    final fallback = raw is String ? raw.trim() : '';
    return fallback.isEmpty ? 'estudiante' : fallback;
  }

  String get _greeting {
    final hour = DateTime.now().hour;
    final saludo = hour < 12
        ? 'Buenos días'
        : (hour < 20 ? 'Buenas tardes' : 'Buenas noches');
    return '$saludo, $_displayName';
  }

  String get _todayLabel {
    final now = DateTime.now();
    final day = now.day.toString().padLeft(2, '0');
    return '${_weekdays[now.weekday - 1]} $day '
        '${_months[now.month - 1]} ${now.year}';
  }

  @override
  Widget build(BuildContext context) {
    final compact = context.breakpoint == AppBreakpoint.compact;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          child: MaxWidthContainer(
            maxWidth: AppDimens.contentMaxWidth,
            padding: EdgeInsets.fromLTRB(
              compact ? AppDimens.spaceLg : AppDimens.spaceXl,
              AppDimens.spaceXl,
              compact ? AppDimens.spaceLg : AppDimens.spaceXl,
              AppDimens.spaceXxl,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHero(),
                const SizedBox(height: AppDimens.spaceXl),
                _buildDashboard(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHero() {
    final compact = context.breakpoint == AppBreakpoint.compact;
    final profile = ProfileService.current.value;
    final avatarSize = compact ? 54.0 : 64.0;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(compact ? AppDimens.spaceLg : 20),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              UserAvatar(
                name: _displayName,
                size: avatarSize,
                photoUrl: profile?.photoThumbUrl ?? profile?.photoUrl,
                borderRadius: BorderRadius.circular(AppDimens.radiusSoft),
                border: Border.all(
                  color: AppColors.outline,
                  width: AppDimens.borderWidth,
                ),
                boxShadow: AppShadows.badge,
              ),
              const SizedBox(width: AppDimens.spaceLg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'INICIO',
                      style: TextStyle(
                        fontSize: compact ? 20 : 24,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                        color: AppColors.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$_greeting · $_todayLabel',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.mutedStrong,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceLg),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: [
              _StatBadge(
                icon: Icons.menu_book_rounded,
                label: _coursesLoading
                    ? '— CURSANDO'
                    : '$_coursesTotal CURSANDO',
                tone: NeobrutalistTone.accent,
              ),
              _StatBadge(
                icon: Icons.groups_rounded,
                label: _groupsLoading
                    ? '— GRUPOS'
                    : '${_groups.length} ${_groups.length == 1 ? 'GRUPO' : 'GRUPOS'}',
              ),
              if (_invitationsTotal > 0)
                _StatBadge(
                  icon: Icons.mail_outline_rounded,
                  label:
                      '$_invitationsTotal ${_invitationsTotal == 1 ? 'INVITACIÓN' : 'INVITACIONES'}',
                  tone: NeobrutalistTone.info,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDashboard() {
    final compact = context.breakpoint == AppBreakpoint.compact;
    final expanded = context.breakpoint == AppBreakpoint.expanded;
    const gap = AppDimens.gutter;

    final courses = _buildCoursesSection();
    final groups = _buildGroupsSection();
    final notes = _buildNotesSection();
    final events = _buildEventsSection();
    final quickActions = _buildQuickActionsSection();

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          courses,
          const SizedBox(height: gap),
          groups,
          const SizedBox(height: gap),
          notes,
          const SizedBox(height: gap),
          events,
          const SizedBox(height: gap),
          quickActions,
        ],
      );
    }

    final leftFlex = expanded ? 3 : 1;
    final rightFlex = expanded ? 2 : 1;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: leftFlex,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              courses,
              const SizedBox(height: gap),
              notes,
            ],
          ),
        ),
        const SizedBox(width: gap),
        Expanded(
          flex: rightFlex,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              groups,
              const SizedBox(height: gap),
              events,
              const SizedBox(height: gap),
              quickActions,
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCoursesSection() {
    return _HomeSection(
      title: 'CURSOS EN CURSO',
      icon: Icons.menu_book_rounded,
      actionLabel: 'VER CURSOS',
      onAction: widget.onOpenCourses,
      child: _sectionBody(
        loading: _coursesLoading,
        error: _coursesError,
        onRetry: _loadCourses,
        empty: _courses.isEmpty,
        emptyIcon: Icons.menu_book_rounded,
        emptyTitle: 'No tienes cursos en curso.',
        emptySubtitle: 'Agrega materias desde Malla Curricular.',
        child: Column(
          children: [
            for (var i = 0; i < _courses.length; i++) ...[
              if (i > 0) _rowDivider(),
              _buildCourseRow(_courses[i]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCourseRow(AcademicSubject subject) {
    final meta = [subject.code, subject.professor]
        .whereType<String>()
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .join(' · ');
    final hasContent = subject.contentTotal > 0;
    final progress = hasContent
        ? (subject.contentDone / subject.contentTotal).clamp(0.0, 1.0)
        : 0.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              border: Border.all(color: AppColors.outline, width: 1.5),
            ),
            child: Text(
              subject.semester?.toString() ?? '–',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                color: AppColors.text,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  subject.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.mutedStrong,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(child: _ProgressBar(value: progress)),
                    const SizedBox(width: AppDimens.spaceSm),
                    Text(
                      hasContent ? '${(progress * 100).round()}%' : '—',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        color: AppColors.text,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupsSection() {
    final visibleGroups = _groups.take(4).toList();
    final hiddenGroups = _groups.length - visibleGroups.length;
    final isEmpty = _groups.isEmpty && _invitations.isEmpty;
    return _HomeSection(
      title: 'TUS GRUPOS',
      icon: Icons.groups_rounded,
      actionLabel: 'VER GRUPOS',
      onAction: widget.onOpenGroups,
      footer: hiddenGroups > 0
          ? Text(
              'y $hiddenGroups ${hiddenGroups == 1 ? 'grupo más' : 'grupos más'}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppColors.mutedStrong,
              ),
            )
          : null,
      child: _sectionBody(
        loading: _groupsLoading,
        error: _groupsError,
        onRetry: _loadGroups,
        empty: isEmpty,
        emptyIcon: Icons.groups_rounded,
        emptyTitle: 'Aún no perteneces a ningún grupo.',
        emptySubtitle: 'Crea o únete a un grupo en Grupos Académicos.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_invitations.isNotEmpty) _buildInvitationsBlock(),
            for (var i = 0; i < visibleGroups.length; i++) ...[
              if (i > 0 || _invitations.isNotEmpty) _rowDivider(),
              _buildGroupRow(visibleGroups[i]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildInvitationsBlock() {
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.warningTint,
        border: Border.all(color: AppColors.outline, width: 1.5),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'INVITACIONES PENDIENTES',
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.6,
              color: AppColors.text,
            ),
          ),
          for (final invitation in _invitations)
            Padding(
              padding: const EdgeInsets.only(top: AppDimens.spaceSm),
              child: Row(
                children: [
                  Icon(
                    Icons.mail_outline_rounded,
                    size: 15,
                    color: AppColors.text,
                  ),
                  const SizedBox(width: AppDimens.spaceSm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          invitation.groupName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: AppColors.text,
                          ),
                        ),
                        if ((invitation.invitedByName ?? '').trim().isNotEmpty)
                          Text(
                            'Invitación de ${invitation.invitedByName!.trim()}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: AppColors.mutedStrong,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppDimens.spaceXs),
                  NeobrutalistBadge(
                    label: 'Pendiente',
                    tone: NeobrutalistTone.pending,
                    compact: true,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildGroupRow(GroupCard group) {
    final isAdmin = group.role == 'admin';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          UserAvatar(
            name: group.name,
            size: 32,
            photoUrl: group.photoThumbUrl,
            borderRadius: BorderRadius.circular(AppDimens.radiusSoft),
            border: Border.all(color: AppColors.outline, width: 1.5),
            boxShadow: AppShadows.badge,
          ),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  group.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                  ),
                ),
                Text(
                  '${group.memberCount} '
                  '${group.memberCount == 1 ? 'integrante' : 'integrantes'}',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppDimens.spaceXs),
          NeobrutalistBadge(
            label: isAdmin ? 'Admin' : 'Miembro',
            tone: isAdmin ? NeobrutalistTone.accent : NeobrutalistTone.neutral,
            compact: true,
          ),
        ],
      ),
    );
  }

  Widget _buildNotesSection() {
    return _HomeSection(
      title: 'APUNTES RECIENTES',
      icon: Icons.description_rounded,
      actionLabel: 'VER APUNTES',
      onAction: widget.onOpenNotes,
      child: _sectionBody(
        loading: _notesLoading,
        error: _notesError,
        onRetry: _loadNotes,
        empty: _notes.isEmpty,
        emptyIcon: Icons.description_rounded,
        emptyTitle: 'Todavía no has creado apuntes.',
        emptySubtitle: 'Tu primer apunte aparecerá aquí.',
        child: Column(
          children: [
            for (var i = 0; i < _notes.length; i++) ...[
              if (i > 0) _rowDivider(),
              _buildNoteRow(_notes[i]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNoteRow(RemoteNote note) {
    final isPublic = note.visibility == 'public';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.surfaceLow,
              border: Border.all(color: AppColors.outline, width: 1.5),
            ),
            child: Icon(
              Icons.article_outlined,
              size: 15,
              color: AppColors.text,
            ),
          ),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  note.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                  ),
                ),
                Text(
                  _relativeTime(note.updatedAt),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ],
            ),
          ),
          if (isPublic) ...[
            const SizedBox(width: AppDimens.spaceXs),
            NeobrutalistBadge(
              label: 'Público',
              tone: NeobrutalistTone.info,
              compact: true,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEventsSection() {
    return _HomeSection(
      title: 'PRÓXIMAS FECHAS',
      icon: Icons.event_rounded,
      actionLabel: 'VER HORARIO',
      onAction: widget.onOpenSchedule,
      child: _sectionBody(
        loading: _eventsLoading,
        error: _eventsError,
        onRetry: _loadEvents,
        empty: _events.isEmpty,
        emptyIcon: Icons.event_available_rounded,
        emptyTitle: 'No tienes fechas próximas.',
        emptySubtitle:
            'Las evaluaciones y entregas que registres saldrán aquí.',
        child: Column(
          children: [
            for (var i = 0; i < _events.length; i++) ...[
              if (i > 0) _rowDivider(),
              _buildEventRow(_events[i]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEventRow(AcademicCalendarEvent event) {
    final date = _eventDate(event);
    final day = date == null ? '—' : date.day.toString().padLeft(2, '0');
    final month = date == null ? '' : _months[date.month - 1];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.accentYellow,
              border: Border.all(color: AppColors.outline, width: 1.5),
              boxShadow: AppShadows.badge,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  day,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                    height: 1,
                    color: AppColors.text,
                  ),
                ),
                Text(
                  month,
                  style: TextStyle(
                    fontSize: 8,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.4,
                    color: AppColors.text,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                  ),
                ),
                if ((event.description ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    event.description!.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.mutedStrong,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppDimens.spaceXs),
          _EventToneBadge(type: event.type),
        ],
      ),
    );
  }

  Widget _buildQuickActionsSection() {
    return _HomeSection(
      title: 'ACCIONES RÁPIDAS',
      icon: Icons.bolt_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NeobrutalistButton(
            label: 'Nuevo apunte',
            icon: Icons.edit_note_rounded,
            variant: NeobrutalistButtonVariant.accent,
            expand: true,
            onPressed: widget.onCreateNote,
          ),
          const SizedBox(height: AppDimens.spaceSm),
          NeobrutalistButton(
            label: 'Ver horarios',
            icon: Icons.calendar_month_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            expand: true,
            onPressed: widget.onOpenSchedule,
          ),
          const SizedBox(height: AppDimens.spaceSm),
          NeobrutalistButton(
            label: 'Calculadora',
            icon: Icons.calculate_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            expand: true,
            onPressed: widget.onOpenCalculator,
          ),
        ],
      ),
    );
  }

  Widget _sectionBody({
    required bool loading,
    required String? error,
    required VoidCallback onRetry,
    required bool empty,
    required IconData emptyIcon,
    required String emptyTitle,
    required String emptySubtitle,
    required Widget child,
  }) {
    if (loading) return const _LoadingBlock();
    if (error != null) return _ErrorBlock(message: error, onRetry: onRetry);
    if (empty) {
      return _EmptyBlock(
        icon: emptyIcon,
        title: emptyTitle,
        subtitle: emptySubtitle,
      );
    }
    return child;
  }

  Widget _rowDivider() {
    return Divider(color: AppColors.outline, thickness: 1, height: 1);
  }

  String _relativeTime(DateTime when) {
    final now = DateTime.now();
    final diff = now.difference(when);
    if (diff.isNegative || diff.inMinutes < 1) return 'ahora';
    if (diff.inMinutes < 60) return 'hace ${diff.inMinutes} min';
    if (diff.inHours < 24) return 'hace ${diff.inHours} h';
    if (diff.inDays == 1) return 'ayer';
    if (diff.inDays < 7) return 'hace ${diff.inDays} días';
    final day = when.day.toString().padLeft(2, '0');
    return '$day ${_months[when.month - 1]}';
  }
}

class _HomeSection extends StatelessWidget {
  const _HomeSection({
    required this.title,
    required this.icon,
    required this.child,
    this.actionLabel,
    this.onAction,
    this.footer,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    return NeobrutalistCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            child: Row(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.accentYellow,
                    border: Border.all(color: AppColors.outline, width: 1.5),
                  ),
                  child: Icon(icon, size: 15, color: AppColors.onAccent),
                ),
                const SizedBox(width: AppDimens.spaceSm),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: AppColors.text,
                    ),
                  ),
                ),
                if (actionLabel != null && onAction != null)
                  _SectionAction(label: actionLabel!, onTap: onAction!),
              ],
            ),
          ),
          Divider(
            color: AppColors.outline,
            thickness: AppDimens.borderWidth,
            height: 1,
          ),
          Padding(padding: const EdgeInsets.all(14), child: child),
          if (footer != null) ...[
            Divider(
              color: AppColors.outline,
              thickness: AppDimens.borderWidth,
              height: 1,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              child: footer!,
            ),
          ],
        ],
      ),
    );
  }
}

class _SectionAction extends StatelessWidget {
  const _SectionAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ClickCursor(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label.toUpperCase(),
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.5,
                  color: AppColors.accentBlueDeep,
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.arrow_forward_rounded,
                size: 13,
                color: AppColors.accentBlueDeep,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatBadge extends StatelessWidget {
  const _StatBadge({
    required this.icon,
    required this.label,
    this.tone = NeobrutalistTone.neutral,
  });

  final IconData icon;
  final String label;
  final NeobrutalistTone tone;

  @override
  Widget build(BuildContext context) {
    return NeobrutalistBadge(label: label, tone: tone, icon: icon);
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.value});

  final double value;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 8,
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(color: AppColors.outline, width: 1.5),
      ),
      child: FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: value,
        child: Container(color: AppColors.accentYellow),
      ),
    );
  }
}

class _EventToneBadge extends StatelessWidget {
  const _EventToneBadge({required this.type});

  final String type;

  @override
  Widget build(BuildContext context) {
    final (label, tone) = switch (type) {
      'exam' => ('Examen', NeobrutalistTone.danger),
      'delivery' => ('Entrega', NeobrutalistTone.accent),
      'reminder' => ('Aviso', NeobrutalistTone.neutral),
      _ => ('Evento', NeobrutalistTone.neutral),
    };
    return NeobrutalistBadge(label: label, tone: tone, compact: true);
  }
}

class _LoadingBlock extends StatelessWidget {
  const _LoadingBlock();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 64,
      child: Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AppColors.text,
          ),
        ),
      ),
    );
  }
}

class _ErrorBlock extends StatelessWidget {
  const _ErrorBlock({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: AppColors.error),
            const SizedBox(width: AppDimens.spaceSm),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.text,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceSm),
        NeobrutalistButton(
          label: 'Reintentar',
          icon: Icons.refresh_rounded,
          variant: NeobrutalistButtonVariant.secondary,
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.spaceMd,
            vertical: AppDimens.spaceSm,
          ),
          onPressed: onRetry,
        ),
      ],
    );
  }
}

class _EmptyBlock extends StatelessWidget {
  const _EmptyBlock({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 22, color: AppColors.mutedStrong),
        const SizedBox(height: AppDimens.spaceSm),
        Text(
          title,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            color: AppColors.text,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: AppColors.mutedStrong,
          ),
        ),
      ],
    );
  }
}

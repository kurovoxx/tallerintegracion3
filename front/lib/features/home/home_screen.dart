import 'package:flutter/material.dart';

import '../../core/models/social_models.dart';
import '../../core/services/profile_service.dart';
import '../../core/services/session_manager.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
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

/// `academic.subjects.status` de una materia que se está cursando.
const String _subjectInProgress = 'in_progress';

/// Pantalla de inicio: resumen del día con cursos en progreso, grupos,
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
        _courses = active.take(6).toList();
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
      // Solo mostramos los más recientes: pedir 20 reduce payload y el lote
      // de interacciones. El backend lista por created_at, así que 20 da
      // margen razonable para ordenar por updated_at en el cliente.
      final all = await _notesApi.listMyNotes(limit: 20);
      final sorted = <RemoteNote>[...all]
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      if (!mounted) return;
      setState(() {
        _notes = sorted.take(4).toList();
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
        _events = upcoming.take(4).toList();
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

  String get _eventRangeLabel {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    final end = start.add(const Duration(days: 13));
    final from =
        '${start.day.toString().padLeft(2, '0')} ${_months[start.month - 1].toLowerCase()}';
    final to =
        '${end.day.toString().padLeft(2, '0')} ${_months[end.month - 1].toLowerCase()}';
    return '$from – $to';
  }

  static String _countLabel(int value) => value.toString().padLeft(2, '0');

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
              AppDimens.spaceLg,
              compact ? AppDimens.spaceLg : AppDimens.spaceXl,
              AppDimens.spaceXxl,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHero(),
                const SizedBox(height: AppDimens.spaceMd),
                _buildDashboard(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHero() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = context.breakpoint == AppBreakpoint.compact;
        final showIllustration = constraints.maxWidth >= 760;
        final titleSize = compact ? 28.0 : (showIllustration ? 36.0 : 32.0);

        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceXs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(color: AppColors.border),
                  child: Text(
                    'INICIO',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.8,
                      color: AppColors.onPrimary,
                    ),
                  ),
                ),
                Container(
                  key: const ValueKey('home-hero-eyebrow'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    border: Border.all(color: AppColors.outline, width: 1.5),
                  ),
                  child: Text(
                    'TU ESPACIO DE ESTUDIO',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.8,
                      color: AppColors.text,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              '¡Bienvenido, $_displayName!',
              key: const ValueKey('home-title'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: titleSize,
                fontWeight: FontWeight.w900,
                height: 1.05,
                letterSpacing: -1,
                color: AppColors.onAccent,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Esto es lo que está pasando en tu mundo académico.',
              style: TextStyle(
                fontSize: compact ? 12.5 : 13.5,
                fontWeight: FontWeight.w700,
                color: AppColors.onAccent,
              ),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceSm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _HeroStat(
                  key: const ValueKey('home-stat-courses'),
                  icon: Icons.menu_book_rounded,
                  value: _coursesLoading ? '—' : _countLabel(_coursesTotal),
                  label: 'Cursos activos',
                ),
                _HeroStat(
                  key: const ValueKey('home-stat-groups'),
                  icon: Icons.groups_rounded,
                  value: _groupsLoading ? '—' : _countLabel(_groups.length),
                  label: 'Grupos',
                ),
                if (_invitationsTotal > 0)
                  _HeroStat(
                    key: const ValueKey('home-stat-invitations'),
                    icon: Icons.mail_outline_rounded,
                    value: _countLabel(_invitationsTotal),
                    label: 'Invitaciones',
                  ),
                if (widget.onOpenCalculator != null)
                  NeobrutalistButton(
                    key: const ValueKey('home-open-calculator'),
                    label: 'Calculadora',
                    icon: Icons.calculate_rounded,
                    variant: NeobrutalistButtonVariant.secondary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.spaceMd,
                      vertical: 10,
                    ),
                    onPressed: widget.onOpenCalculator,
                  ),
              ],
            ),
          ],
        );

        return Container(
          key: const ValueKey('home-hero'),
          width: double.infinity,
          padding: EdgeInsets.all(
            compact ? AppDimens.spaceLg : AppDimens.spaceXl,
          ),
          decoration: BoxDecoration(
            color: AppColors.accentYellow,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            boxShadow: AppShadows.card,
          ),
          child: showIllustration
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: content),
                    const SizedBox(width: AppDimens.spaceXl),
                    const _HeroBooksIllustration(),
                  ],
                )
              : content,
        );
      },
    );
  }

  Widget _buildDashboard() {
    const gap = AppDimens.spaceMd;
    final compact = context.breakpoint == AppBreakpoint.compact;
    final courses = _buildCoursesSection();
    final groups = _buildGroupsSection();
    final notes = _buildNotesSection();
    final events = _buildEventsSection();

    return LayoutBuilder(
      builder: (context, constraints) {
        final twoColumns = !compact && constraints.maxWidth >= 840;
        if (!twoColumns) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              courses,
              const SizedBox(height: gap),
              groups,
              const SizedBox(height: gap),
              events,
              const SizedBox(height: gap),
              notes,
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  courses,
                  const SizedBox(height: gap),
                  groups,
                ],
              ),
            ),
            const SizedBox(width: gap),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  events,
                  const SizedBox(height: gap),
                  notes,
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildCoursesSection() {
    final body = _sectionBody(
      loading: _coursesLoading,
      error: _coursesError,
      onRetry: _loadCourses,
      empty: _courses.isEmpty,
      emptyIcon: Icons.menu_book_rounded,
      emptyTitle: 'No tienes cursos en curso.',
      emptySubtitle: 'Agrega materias desde Malla Curricular.',
      child: _responsiveGrid(
        maxColumns: 2,
        minItemWidth: 230,
        children: [for (final subject in _courses) _buildCourseCard(subject)],
      ),
    );

    return Column(
      key: const ValueKey('home-courses-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _HomeSectionHeader(
          icon: Icons.menu_book_rounded,
          title: 'Cursos en progreso',
          trailing: widget.onOpenCourses == null
              ? null
              : _SectionAction(
                  label: 'VER CURSOS',
                  onTap: widget.onOpenCourses!,
                ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        body,
      ],
    );
  }

  Widget _buildCourseCard(AcademicSubject subject) {
    final meta = [subject.code, subject.professor]
        .whereType<String>()
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .join(' · ');
    final hasContent = subject.contentTotal > 0;
    final progress = hasContent
        ? (subject.contentDone / subject.contentTotal).clamp(0.0, 1.0)
        : 0.0;

    final card = Container(
      key: ValueKey('home-course-${subject.id}'),
      padding: const EdgeInsets.all(AppDimens.spaceMd),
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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.accentYellow,
                  border: Border.all(color: AppColors.outline, width: 1.5),
                  boxShadow: AppShadows.badge,
                ),
                child: Icon(
                  _courseIcon(subject.name),
                  size: 18,
                  color: AppColors.onAccent,
                ),
              ),
              const SizedBox(width: AppDimens.spaceSm),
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
                        fontWeight: FontWeight.w900,
                        color: AppColors.text,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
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
                  ],
                ),
              ),
              const SizedBox(width: AppDimens.spaceXs),
              Icon(Icons.north_east_rounded, size: 16, color: AppColors.text),
            ],
          ),
          const SizedBox(height: AppDimens.spaceMd),
          Row(
            children: [
              Expanded(child: _ProgressBar(value: progress)),
              const SizedBox(width: AppDimens.spaceSm),
              SizedBox(
                width: 34,
                child: Text(
                  hasContent ? '${(progress * 100).round()}%' : '—',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    if (widget.onOpenCourses == null) return card;
    return ClickCursor(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onOpenCourses,
        child: card,
      ),
    );
  }

  IconData _courseIcon(String name) {
    final clean = name.toLowerCase();
    if (clean.contains('cálc') ||
        clean.contains('calc') ||
        clean.contains('matem')) {
      return Icons.calculate_rounded;
    }
    if (clean.contains('program') || clean.contains('compu')) {
      return Icons.code_rounded;
    }
    if (clean.contains('dise')) return Icons.design_services_rounded;
    if (clean.contains('estad')) return Icons.show_chart_rounded;
    if (clean.contains('comun') || clean.contains('escrit')) {
      return Icons.description_outlined;
    }
    if (clean.contains('ingl') ||
        clean.contains('idioma') ||
        clean.contains('franc')) {
      return Icons.language_rounded;
    }
    return Icons.menu_book_rounded;
  }

  Widget _buildGroupsSection() {
    final visibleGroups = _groups.take(4).toList();
    final hiddenGroups = _groups.length - visibleGroups.length;
    final isEmpty = _groups.isEmpty && _invitations.isEmpty;
    final body = _sectionBody(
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
          if (_invitations.isNotEmpty) ...[
            _buildInvitationsBlock(),
            if (visibleGroups.isNotEmpty)
              const SizedBox(height: AppDimens.spaceMd),
          ],
          if (visibleGroups.isNotEmpty)
            if (context.isCompact)
              // Mismo alto por fila aunque un nombre ocupe dos líneas.
              NeobrutalistTileGrid(
                minTileWidth: 150,
                children: [
                  for (final group in visibleGroups) _buildGroupCard(group),
                ],
              )
            else
              _responsiveGrid(
                maxColumns: 3,
                minItemWidth: 150,
                children: [
                  for (final group in visibleGroups) _buildGroupCard(group),
                ],
              ),
          if (hiddenGroups > 0) ...[
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              'y $hiddenGroups ${hiddenGroups == 1 ? 'grupo más' : 'grupos más'}',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppColors.mutedStrong,
              ),
            ),
          ],
        ],
      ),
    );

    return Column(
      key: const ValueKey('home-groups-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _HomeSectionHeader(
          icon: Icons.groups_rounded,
          title: 'Mis grupos',
          trailing: widget.onOpenGroups == null
              ? null
              : _SectionAction(
                  label: 'VER GRUPOS',
                  onTap: widget.onOpenGroups!,
                ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        body,
      ],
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

  Widget _buildGroupCard(GroupCard group) {
    final isAdmin = group.role == 'admin';
    final description = (group.description ?? '').trim();
    // En el celular el nombre va debajo de los íconos, con todo el ancho.
    final compact = context.isCompact;
    final name = Text(
      group.name,
      maxLines: compact ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w900,
        color: AppColors.text,
      ),
    );
    final card = Container(
      key: ValueKey('home-group-${group.groupId}'),
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.group_outlined, size: 16, color: AppColors.text),
              const SizedBox(width: AppDimens.spaceXs),
              Expanded(child: compact ? const SizedBox.shrink() : name),
              const SizedBox(width: AppDimens.spaceXs),
              Icon(Icons.north_east_rounded, size: 14, color: AppColors.text),
            ],
          ),
          if (compact) ...[const SizedBox(height: 6), name],
          const SizedBox(height: 6),
          Text(
            description.isNotEmpty
                ? description
                : (isAdmin ? 'Administrador' : 'Miembro'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: AppColors.mutedStrong,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${group.memberCount} '
            '${group.memberCount == 1 ? 'integrante' : 'integrantes'}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: AppColors.text,
            ),
          ),
        ],
      ),
    );

    if (widget.onOpenGroups == null) return card;
    return ClickCursor(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onOpenGroups,
        child: card,
      ),
    );
  }

  Widget _buildNotesSection() {
    final body = _sectionBody(
      loading: _notesLoading,
      error: _notesError,
      onRetry: _loadNotes,
      empty: _notes.isEmpty,
      emptyIcon: Icons.description_rounded,
      emptyTitle: 'Todavía no has creado apuntes.',
      emptySubtitle: 'Tu primer apunte aparecerá aquí.',
      frameState: false,
      child: Column(
        children: [
          for (var i = 0; i < _notes.length; i++) ...[
            if (i > 0) _rowDivider(),
            _buildNoteRow(_notes[i]),
          ],
        ],
      ),
    );

    return Column(
      key: const ValueKey('home-notes-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _HomeSectionHeader(
          icon: Icons.description_rounded,
          title: 'Apuntes recientes',
          trailing: widget.onOpenNotes == null
              ? null
              : _SectionAction(
                  label: 'VER APUNTES',
                  onTap: widget.onOpenNotes!,
                ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Align(
          alignment: Alignment.centerLeft,
          child: NeobrutalistButton(
            key: const ValueKey('home-create-note'),
            label: 'Crear apunte',
            icon: Icons.add_rounded,
            variant: NeobrutalistButtonVariant.accent,
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: 10,
            ),
            onPressed: widget.onCreateNote,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Container(
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            boxShadow: AppShadows.card,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: AppDimens.spaceXs,
            ),
            child: body,
          ),
        ),
      ],
    );
  }

  Widget _buildNoteRow(RemoteNote note) {
    final isPublic = note.visibility == 'public';
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: AppDimens.spaceSm),
      child: Row(
        children: [
          Icon(Icons.description_outlined, size: 18, color: AppColors.text),
          const SizedBox(width: AppDimens.spaceSm),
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
                    fontWeight: FontWeight.w900,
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
          const SizedBox(width: AppDimens.spaceXs),
          Icon(Icons.north_east_rounded, size: 14, color: AppColors.text),
        ],
      ),
    );

    if (widget.onOpenNotes == null) return row;
    return ClickCursor(
      child: GestureDetector(
        key: ValueKey('home-note-${note.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onOpenNotes,
        child: row,
      ),
    );
  }

  Widget _buildEventsSection() {
    final body = _sectionBody(
      loading: _eventsLoading,
      error: _eventsError,
      onRetry: _loadEvents,
      empty: _events.isEmpty,
      emptyIcon: Icons.event_available_rounded,
      emptyTitle: 'No tienes fechas próximas.',
      emptySubtitle: 'Las evaluaciones y entregas que registres saldrán aquí.',
      frameState: false,
      child: Column(
        children: [
          for (var i = 0; i < _events.length; i++) ...[
            if (i > 0) _rowDivider(),
            _buildEventRow(_events[i]),
          ],
        ],
      ),
    );

    return Column(
      key: const ValueKey('home-events-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _HomeSectionHeader(
          icon: Icons.calendar_month_rounded,
          title: 'Próximas fechas',
          trailing: widget.onOpenSchedule == null
              ? null
              : _SectionAction(
                  label: 'VER HORARIO',
                  onTap: widget.onOpenSchedule!,
                ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Container(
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
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: AppColors.accentYellow,
                  border: Border(
                    bottom: BorderSide(
                      color: AppColors.outline,
                      width: AppDimens.borderWidth,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'PRÓXIMAS 2 SEMANAS',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5,
                          color: AppColors.onAccent,
                        ),
                      ),
                    ),
                    Text(
                      _eventRangeLabel,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                        color: AppColors.onAccent,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceMd,
                  vertical: AppDimens.spaceXs,
                ),
                child: body,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEventRow(AcademicCalendarEvent event) {
    final date = _eventDate(event);
    final day = date == null ? '—' : date.day.toString().padLeft(2, '0');
    final month = date == null ? '' : _months[date.month - 1];
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: AppDimens.spaceSm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.surface,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              boxShadow: AppShadows.badge,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                children: [
                  Text(
                    day,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      height: 1,
                      color: AppColors.text,
                    ),
                  ),
                  const SizedBox(height: 2),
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
          ),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _EventToneBadge(type: event.type),
                const SizedBox(height: 4),
                Text(
                  event.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                  ),
                ),
                if ((event.description ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 2),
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
          Icon(Icons.north_east_rounded, size: 14, color: AppColors.text),
        ],
      ),
    );

    if (widget.onOpenSchedule == null) return row;
    return ClickCursor(
      child: GestureDetector(
        key: ValueKey('home-event-${event.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onOpenSchedule,
        child: row,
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
    bool frameState = true,
  }) {
    Widget content;
    if (loading) {
      content = const _LoadingBlock();
    } else if (error != null) {
      content = _ErrorBlock(message: error, onRetry: onRetry);
    } else if (empty) {
      content = _EmptyBlock(
        icon: emptyIcon,
        title: emptyTitle,
        subtitle: emptySubtitle,
      );
    } else {
      return child;
    }

    if (!frameState) {
      return Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppDimens.spaceXs,
          vertical: AppDimens.spaceSm,
        ),
        child: content,
      );
    }
    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.card,
      ),
      child: content,
    );
  }

  Widget _responsiveGrid({
    required int maxColumns,
    required double minItemWidth,
    required List<Widget> children,
  }) {
    if (children.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = AppDimens.spaceMd;
        var columns = maxColumns;
        while (columns > 1 &&
            constraints.maxWidth <
                minItemWidth * columns + spacing * (columns - 1)) {
          columns--;
        }
        final width =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final child in children) SizedBox(width: width, child: child),
          ],
        );
      },
    );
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

class _HeroStat extends StatelessWidget {
  const _HeroStat({
    super.key,
    required this.icon,
    required this.value,
    required this.label,
  });

  final IconData icon;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd,
        vertical: 9,
      ),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: AppColors.text),
          const SizedBox(width: AppDimens.spaceSm),
          Text(
            value,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: AppColors.text,
            ),
          ),
        ],
      ),
    );
  }
}

class _HeroBooksIllustration extends StatelessWidget {
  const _HeroBooksIllustration();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 250,
      height: 172,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          Positioned(
            right: 18,
            top: 2,
            child: Icon(
              Icons.auto_awesome,
              size: 28,
              color: AppColors.onAccent,
            ),
          ),
          Positioned(
            left: 18,
            top: 24,
            child: Icon(Icons.add, size: 20, color: AppColors.onAccent),
          ),
          Positioned(
            right: 12,
            bottom: 26,
            child: Icon(Icons.add, size: 18, color: AppColors.onAccent),
          ),
          Positioned(
            left: 34,
            bottom: 10,
            child: Icon(
              Icons.diamond_outlined,
              size: 10,
              color: AppColors.onAccent,
            ),
          ),
          Positioned(
            bottom: 20,
            child: Transform.rotate(
              angle: 0.07,
              child: const _BookShape(width: 192, height: 40),
            ),
          ),
          Positioned(
            bottom: 52,
            child: Transform.rotate(
              angle: -0.05,
              child: const _BookShape(
                width: 174,
                height: 40,
                spineHighlight: true,
              ),
            ),
          ),
          Positioned(
            bottom: 86,
            child: Transform.rotate(
              angle: -0.11,
              child: const _BookShape(
                width: 158,
                height: 48,
                topHighlight: true,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BookShape extends StatelessWidget {
  const _BookShape({
    required this.width,
    required this.height,
    this.spineHighlight = false,
    this.topHighlight = false,
  });

  final double width;
  final double height;
  final bool spineHighlight;
  final bool topHighlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        children: [
          Container(
            width: 11,
            decoration: BoxDecoration(
              color: spineHighlight
                  ? AppColors.accentYellow
                  : AppColors.surfaceLow,
              border: Border(
                right: BorderSide(color: AppColors.outline, width: 1.5),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceMd,
              ),
              child: topHighlight
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: width * 0.72,
                          height: 18,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          decoration: BoxDecoration(
                            color: AppColors.accentYellow,
                            border: Border.all(
                              color: AppColors.outline,
                              width: 1.5,
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                width: width * 0.42,
                                height: 2.5,
                                color: AppColors.outline,
                              ),
                              const SizedBox(height: 3),
                              Container(
                                width: width * 0.28,
                                height: 2.5,
                                color: AppColors.outline,
                              ),
                            ],
                          ),
                        ),
                      ],
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: width * 0.52,
                          height: 2.5,
                          color: AppColors.outline,
                        ),
                        const SizedBox(height: 5),
                        Container(
                          width: width * 0.34,
                          height: 2.5,
                          color: AppColors.outline,
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeSectionHeader extends StatelessWidget {
  const _HomeSectionHeader({
    required this.icon,
    required this.title,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 38,
          height: 38,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.accentYellow,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            boxShadow: AppShadows.badge,
          ),
          child: Icon(icon, size: 20, color: AppColors.onAccent),
        ),
        const SizedBox(width: AppDimens.spaceMd),
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.4,
              color: AppColors.title,
            ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: AppDimens.spaceSm),
          trailing!,
        ],
      ],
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
      child: Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.surface,
              border: Border.all(color: AppColors.outline, width: 1.5),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              boxShadow: AppShadows.badge,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.5,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(width: 3),
                Icon(
                  Icons.arrow_forward_rounded,
                  size: 12,
                  color: AppColors.text,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.value});

  final double value;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 7,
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

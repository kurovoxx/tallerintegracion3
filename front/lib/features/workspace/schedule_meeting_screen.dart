// Ruta: front/lib/features/workspace/schedule_meeting_screen.dart
//
// Formulario "Agendar reunión": ficha neobrutalista retro con tarjeta de
// borde 2.5 px y sombra hard4, campos de tinta, selectores de fecha/hora
// tipo sticker y chips invertidos para los integrantes. Consume los tokens
// canónicos de core/theme/app_theme.dart y core/widgets/neobrutalism.dart.

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/common_widgets.dart';
import '../../core/models/social_models.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../groups/group_permission_switch.dart';
import '../groups/group_refresh.dart';

class ScheduleMeetingScreen extends StatefulWidget {
  const ScheduleMeetingScreen({super.key, this.groupId, SocialService? service})
    : _serviceOverride = service;

  final String? groupId;
  final SocialService? _serviceOverride;

  @override
  State<ScheduleMeetingScreen> createState() => _ScheduleMeetingScreenState();
}

class _ScheduleMeetingScreenState extends State<ScheduleMeetingScreen>
    with GroupRefresh<ScheduleMeetingScreen> {
  @override
  Future<void> refreshGroup() async {
    await Future.wait([
      if (!_loadingUpcoming) _loadUpcoming(),
      if (!_loadingMembers) _loadMembers(),
    ]);
  }

  final _formKey = GlobalKey<FormState>();
  final _titleCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final Map<String, String> _guests = {};
  String? _guestError;
  final _linkCtrl = TextEditingController();
  List<GroupMember> _members = const [];
  bool _loadingMembers = false;
  String? _membersError;
  DateTime _selectedDate = DateTime.now().add(const Duration(days: 1));
  TimeOfDay _selectedTime = const TimeOfDay(hour: 10, minute: 0);

  late final SocialService _social;
  bool _isSubmitting = false;
  String? _createdMeetingId;
  String? _submitError;
  List<MeetingItem> _upcoming = const [];
  bool _loadingUpcoming = false;

  @override
  void initState() {
    super.initState();
    _social = widget._serviceOverride ?? SocialService();
    if (_isRealGroup) {
      _loadUpcoming();
      _loadMembers();
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descCtrl.dispose();
    _linkCtrl.dispose();
    _emailCtrl.dispose();
    if (widget._serviceOverride == null) _social.dispose();
    super.dispose();
  }

  bool get _isRealGroup {
    final id = widget.groupId?.trim() ?? '';
    final uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    );
    return id.isNotEmpty && uuid.hasMatch(id);
  }

  /// Próximas reuniones desde GET /groups/:id/workspace.meetings.upcoming.
  /// Best-effort: si falla, el formulario sigue funcionando.
  Future<void> _loadUpcoming() async {
    if (!_isRealGroup || !mounted) return;
    setState(() => _loadingUpcoming = true);
    try {
      final ws = await _social.getWorkspace(widget.groupId!.trim());
      if (!mounted) return;
      setState(() => _upcoming = ws.upcomingMeetings);
    } catch (_) {
      // Silencioso: la creación no depende del listado.
    } finally {
      if (mounted) setState(() => _loadingUpcoming = false);
    }
  }

  Future<void> _loadMembers() async {
    setState(() {
      _membersError = null;
      _loadingMembers = true;
    });
    try {
      final members = await _social.listMembers(widget.groupId!.trim());
      if (!mounted) return;
      setState(() => _members = members);
    } catch (_) {
      if (!mounted) return;
      setState(() => _membersError = 'No se pudieron cargar los integrantes.');
    } finally {
      if (mounted) setState(() => _loadingMembers = false);
    }
  }

  String _memberLabel(GroupMember member) {
    if (member.displayName?.trim().isNotEmpty == true) {
      return member.displayName!.trim();
    }
    if (member.email?.trim().isNotEmpty == true) return member.email!.trim();
    return 'Integrante';
  }

  void _addGuest(String raw, [String? label]) {
    try {
      final email = raw.trim().toLowerCase();
      if (email.isEmpty) {
        throw const FormatException('Ingresa un correo válido.');
      }
      normalizeMeetingAttendees([..._guests.keys, email]);
      setState(() {
        _guests[email] = label ?? email;
        _guestError = null;
        _emailCtrl.clear();
      });
    } on FormatException catch (e) {
      setState(() => _guestError = e.message);
    }
  }

  /// Selecciona a todos los integrantes del grupo que tengan correo disponible
  /// y los agrega a los invitados de la reunión. Los ya seleccionados no se
  /// duplican.
  void _selectAllMembers() {
    final added = <String>[];
    for (final member in _members) {
      final email = member.email?.trim().toLowerCase() ?? '';
      if (email.isEmpty) continue;
      if (!_guests.containsKey(email)) {
        _guests[email] = member.displayLabel;
        added.add(email);
      }
    }
    if (added.isNotEmpty) {
      setState(() {
        _guestError = null;
      });
    }
  }

  static String _formatWhen(DateTime when) {
    final local = when.toLocal();
    final date =
        '${local.day.toString().padLeft(2, '0')}/${local.month.toString().padLeft(2, '0')}/${local.year}';
    final time =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    return '$date · $time';
  }

  Future<void> _openMeetingLink(String link) async {
    final uri = Uri.tryParse(link);
    if (uri == null) return;
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (opened || !mounted) return;
    showAppErrorDialog(
      context,
      message: 'No se pudo abrir el enlace de la reunión.',
    );
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      builder: (context, child) => Theme(
        data: Theme.of(
          context,
        ).copyWith(colorScheme: ColorScheme.light(primary: AppColors.border)),
        child: child!,
      ),
    );
    if (d != null) setState(() => _selectedDate = d);
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: _selectedTime,
      builder: (context, child) => Theme(
        data: Theme.of(
          context,
        ).copyWith(colorScheme: ColorScheme.light(primary: AppColors.border)),
        child: child!,
      ),
    );
    if (t != null) setState(() => _selectedTime = t);
  }

  // POST /groups/:id/meetings {title, description?, link?, scheduled_at}.
  // El enlace viaja en el correo de invitación de los asistentes.
  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (!_isRealGroup) {
      setState(
        () => _submitError = 'Selecciona un grupo para agendar una reunión.',
      );
      return;
    }
    setState(() {
      _isSubmitting = true;
      _submitError = null;
      _createdMeetingId = null;
    });
    try {
      final when = DateTime(
        _selectedDate.year,
        _selectedDate.month,
        _selectedDate.day,
        _selectedTime.hour,
        _selectedTime.minute,
      ).toUtc();
      final desc = _descCtrl.text.trim();
      final link = _linkCtrl.text.trim();
      final id = await _social.createMeeting(
        groupId: widget.groupId!.trim(),
        title: _titleCtrl.text.trim(),
        description: desc.isEmpty ? null : desc,
        link: link.isEmpty ? null : link,
        scheduledAtUtc: when,
        attendees: _guests.keys.toList(),
      );
      if (!mounted) return;
      setState(() => _createdMeetingId = id);
      // Refresca el listado para que la reunión quede visible de inmediato.
      await _loadUpcoming();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Reunión agendada.'),
          backgroundColor: AppColors.border,
        ),
      );
    } on SocialApiException catch (e) {
      if (!mounted) return;
      final message = e.statusCode == 403
          ? 'No tienes permiso para agendar reuniones. Pide a un '
                'administrador del grupo que habilite «Crear reuniones».'
          : e.message.contains('invalid attendee email')
          ? 'Ingresa un correo válido.'
          : e.message.contains('too many attendees')
          ? 'Puedes invitar hasta 50 personas.'
          : e.message.contains('meeting link is too long')
          ? 'El enlace es demasiado largo (máximo 500 caracteres).'
          : 'No se pudo agendar la reunión.';
      showAppErrorDialog(context, message: message);
    } catch (_) {
      if (!mounted) return;
      showAppErrorDialog(context, message: 'No se pudo agendar la reunión.');
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop =
        MediaQuery.of(context).size.width > AppDimens.breakpointDesktop;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.symmetric(
            horizontal: isDesktop ? AppDimens.spaceXxl : AppDimens.spaceLg,
            vertical: AppDimens.spaceLg,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(isDesktop),
                  const SizedBox(height: AppDimens.spaceLg),
                  Container(
                    padding: const EdgeInsets.all(AppDimens.spaceXl),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      border: Border.all(
                        color: AppColors.outline,
                        width: AppDimens.borderWidthAction,
                      ),
                      borderRadius: BorderRadius.circular(AppDimens.radius),
                      boxShadow: AppShadows.card,
                    ),
                    child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const AppFieldLabel('TÍTULO DE LA REUNIÓN'),
                          const SizedBox(height: AppDimens.spaceSm),
                          _FieldShell(
                            child: TextFormField(
                              controller: _titleCtrl,
                              decoration: appInputDecoration(
                                'Ej. Repaso Cálculo II',
                              ),
                              validator: (v) => (v == null || v.trim().isEmpty)
                                  ? 'Requerido'
                                  : null,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: AppColors.text,
                              ),
                            ),
                          ),
                          const SizedBox(height: AppDimens.spaceMd),
                          const AppFieldLabel('DESCRIPCIÓN (OPCIONAL)'),
                          const SizedBox(height: AppDimens.spaceSm),
                          _FieldShell(
                            child: TextFormField(
                              controller: _descCtrl,
                              maxLines: 3,
                              decoration: appInputDecoration(
                                'Agenda, temas a revisar...',
                              ),
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                                color: AppColors.text,
                              ),
                            ),
                          ),
                          const SizedBox(height: AppDimens.spaceMd),
                          _buildDateTimePickers(),
                          const SizedBox(height: AppDimens.spaceMd),
                          const AppFieldLabel('ENLACE / SALA'),
                          const SizedBox(height: AppDimens.spaceSm),
                          _FieldShell(
                            child: TextFormField(
                              controller: _linkCtrl,
                              decoration: appInputDecoration(
                                'https://meet.google.com/...',
                              ),
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: AppColors.text,
                              ),
                            ),
                          ),
                          const SizedBox(height: AppDimens.spaceMd),
                          const AppFieldLabel('INVITAR MIEMBROS DEL GRUPO'),
                          Text(
                            'Toca un integrante para agregarlo con su correo real. El chip muestra el nombre; internamente se guarda el email.',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.muted,
                            ),
                          ),
                          const SizedBox(height: AppDimens.spaceSm),
                          if (_loadingMembers) const _InkProgressBar(),
                          if (_membersError != null)
                            _InlineNotice(text: _membersError!, isError: true),
                          if (!_loadingMembers &&
                              _membersError == null &&
                              _members.isEmpty)
                            const _InlineNotice(
                              text: 'No hay integrantes disponibles.',
                            ),
                          Wrap(
                            spacing: AppDimens.spaceSm,
                            runSpacing: AppDimens.spaceSm,
                            children: [
                              for (final member in _members)
                                _MemberStickerChip(
                                  label: _memberLabel(member),
                                  selected: _guests.containsKey(
                                    member.email?.trim().toLowerCase(),
                                  ),
                                  onTap: () {
                                    final email =
                                        member.email?.trim().toLowerCase() ??
                                        '';
                                    if (_guests.containsKey(email)) {
                                      setState(() => _guests.remove(email));
                                    } else if (email.isEmpty) {
                                      setState(
                                        () => _guestError =
                                            'Este integrante no tiene correo disponible. Escríbelo abajo para invitarlo.',
                                      );
                                    } else {
                                      _addGuest(email, _memberLabel(member));
                                    }
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: AppDimens.spaceMd),
                          if (_members.isNotEmpty)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: NeobrutalistButton(
                                key: const Key('guest-select-all-button'),
                                label: 'Todos',
                                icon: Icons.check_circle_rounded,
                                variant: NeobrutalistButtonVariant.info,
                                onPressed: _selectAllMembers,
                              ),
                            ),
                          const SizedBox(height: AppDimens.spaceXl),
                          const AppFieldLabel('INVITAR POR CORREO (EXTERNO)'),
                          Text(
                            'Solo para alguien fuera del grupo. Si es miembro, selecciónalo arriba.',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.muted,
                            ),
                          ),
                          const SizedBox(height: AppDimens.spaceSm),
                          _FieldShell(
                            child: TextField(
                              key: const Key('guest-email-field'),
                              controller: _emailCtrl,
                              cursorColor: AppColors.text,
                              decoration:
                                  appInputDecoration(
                                    'Correo del invitado',
                                  ).copyWith(
                                    prefixIcon: Icon(
                                      Icons.alternate_email_rounded,
                                      size: 18,
                                      color: AppColors.text,
                                    ),
                                    // Borde rojo de error sin el texto Material
                                    // flotante: el mensaje va en _InlineNotice.
                                    enabledBorder: _guestError == null
                                        ? null
                                        : OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(
                                              AppDimens.radius,
                                            ),
                                            borderSide: BorderSide(
                                              color: AppColors.error,
                                              width: AppDimens.borderWidth,
                                            ),
                                          ),
                                  ),
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: AppColors.text,
                              ),
                              keyboardType: TextInputType.emailAddress,
                              onSubmitted: (value) => _addGuest(value),
                            ),
                          ),
                          if (_guestError != null) ...[
                            const SizedBox(height: AppDimens.spaceSm),
                            _InlineNotice(text: _guestError!, isError: true),
                          ],
                          const SizedBox(height: AppDimens.spaceMd),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: NeobrutalistButton(
                              key: const Key('guest-add-button'),
                              label: 'Añadir invitado',
                              icon: Icons.add_rounded,
                              variant: NeobrutalistButtonVariant.info,
                              onPressed: () => _addGuest(_emailCtrl.text),
                            ),
                          ),
                          if (_guests.isNotEmpty) ...[
                            const SizedBox(height: AppDimens.spaceMd),
                            AppFieldLabel('INVITADOS (${_guests.length})'),
                            const SizedBox(height: AppDimens.spaceSm),
                            Wrap(
                              spacing: AppDimens.spaceSm,
                              runSpacing: AppDimens.spaceSm,
                              children: [
                                for (final guest in _guests.entries)
                                  _GuestStickerChip(
                                    key: Key('guest-chip-${guest.key}'),
                                    label: guest.value,
                                    onRemove: () => setState(
                                      () => _guests.remove(guest.key),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          const SizedBox(height: AppDimens.spaceLg),
                          NeobrutalistButton(
                            label: _isSubmitting
                                ? 'Agendando...'
                                : 'Agendar reunión',
                            icon: Icons.calendar_month_rounded,
                            variant: NeobrutalistButtonVariant.accent,
                            expand: true,
                            onPressed: _isSubmitting ? null : _submit,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_createdMeetingId != null) ...[
                    const SizedBox(height: AppDimens.spaceSm),
                    Container(
                      padding: const EdgeInsets.all(AppDimens.spaceMd),
                      decoration: BoxDecoration(
                        color: AppColors.successTint,
                        border: Border.all(
                          color: AppColors.outline,
                          width: AppDimens.borderWidth,
                        ),
                        borderRadius: BorderRadius.circular(AppDimens.radius),
                      ),
                      child: Text(
                        'Reunión agendada.',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ],
                  if (_submitError != null) ...[
                    const SizedBox(height: AppDimens.spaceSm),
                    Container(
                      padding: const EdgeInsets.all(AppDimens.spaceMd),
                      decoration: BoxDecoration(
                        color: AppColors.errorTintSoft,
                        border: Border.all(
                          color: AppColors.outline,
                          width: AppDimens.borderWidth,
                        ),
                        borderRadius: BorderRadius.circular(AppDimens.radius),
                      ),
                      child: Text(
                        _submitError!,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: AppDimens.spaceMd),
                  if (!_isRealGroup) ...[
                    const SizedBox(height: AppDimens.spaceSm),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.bg,
                        border: Border.all(
                          color: AppColors.outline,
                          width: AppDimens.borderWidth,
                        ),
                        borderRadius: BorderRadius.circular(AppDimens.radius),
                      ),
                      child: Text(
                        'Selecciona un grupo para agendar una reunión.',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.mutedStrong,
                        ),
                      ),
                    ),
                  ],
                  if (_isRealGroup) ...[
                    const SizedBox(height: AppDimens.spaceXl),
                    const AppFieldLabel('PRÓXIMAS REUNIONES'),
                    const SizedBox(height: AppDimens.spaceSm),
                    if (_loadingUpcoming)
                      const Center(
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    else if (_upcoming.isEmpty)
                      Text(
                        'Aún no hay reuniones agendadas.',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.mutedStrong,
                        ),
                      )
                    else
                      for (final m in _upcoming)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.bg,
                            border: Border.all(
                              color: AppColors.outline,
                              width: AppDimens.borderWidth,
                            ),
                            borderRadius: BorderRadius.circular(
                              AppDimens.radius,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                m.title,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.text,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _formatWhen(m.scheduledAt),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.mutedStrong,
                                ),
                              ),
                              if (m.description != null &&
                                  m.description!.trim().isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  m.description!.trim(),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.text,
                                    height: 1.35,
                                  ),
                                ),
                              ],
                              if (m.link != null &&
                                  m.link!.trim().isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton.icon(
                                    onPressed: () => _openMeetingLink(m.link!),
                                    icon: const Icon(
                                      Icons.link_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('Abrir enlace'),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(bool isDesktop) {
    final titles = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'AGENDAR REUNIÓN',
          style: TextStyle(
            fontSize: isDesktop ? 24 : 20,
            fontWeight: FontWeight.w900,
            color: AppColors.title,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: AppDimens.spaceXs),
        Text(
          'Elige fecha y hora para reunir al grupo.',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: AppColors.mutedStrong,
          ),
        ),
      ],
    );
    final groupId = widget.groupId?.trim() ?? '';
    if (hasGroupToolbar || groupId.isEmpty) return titles;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: titles),
        const SizedBox(width: AppDimens.spaceSm),
        // Solo admins: habilita a todos los miembros a agendar reuniones.
        Flexible(
          child: GroupPermissionSwitch(
            groupId: groupId,
            permission: GroupPermission.createMeetings,
            label: 'TODOS PUEDEN AGENDAR',
            service: widget._serviceOverride,
          ),
        ),
      ],
    );
  }

  Widget _buildDateTimePickers() {
    final date = _buildPickerBox(
      label: 'FECHA',
      icon: Icons.calendar_month_rounded,
      value: '${_selectedDate.day}/${_selectedDate.month}/${_selectedDate.year}',
      onTap: _pickDate,
    );
    final time = _buildPickerBox(
      label: 'HORA',
      icon: Icons.access_time_rounded,
      value: _selectedTime.format(context),
      onTap: _pickTime,
    );
    // Con texto muy ampliado no caben lado a lado.
    if (context.isCompact && context.hasLargeText) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          date,
          const SizedBox(height: AppDimens.spaceMd),
          time,
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: date),
        const SizedBox(width: AppDimens.spaceMd),
        Expanded(child: time),
      ],
    );
  }

  Widget _buildPickerBox({
    required String label,
    required IconData icon,
    required String value,
    required VoidCallback onTap,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppFieldLabel(label),
        const SizedBox(height: AppDimens.spaceSm),
        ClickCursor(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppDimens.spaceMd,
                vertical: 13,
              ),
              decoration: BoxDecoration(
                color: AppColors.bg,
                border: Border.all(
                  color: AppColors.outline,
                  width: AppDimens.borderWidth,
                ),
                borderRadius: BorderRadius.circular(AppDimens.radius),
                boxShadow: AppShadows.badge,
              ),
              child: Row(
                children: [
                  Icon(icon, size: 17, color: AppColors.text),
                  const SizedBox(width: AppDimens.spaceSm),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        value,
                        maxLines: 1,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 13,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ),
                  // En el celular ese ancho lo necesita la fecha completa.
                  if (!context.isCompact)
                    Icon(
                      Icons.expand_more_rounded,
                      size: 16,
                      color: AppColors.text,
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Sombra dura bajo los campos de texto: borde de tinta sobre papel.
class _FieldShell extends StatelessWidget {
  const _FieldShell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(boxShadow: AppShadows.badge),
      child: child,
    );
  }
}

/// Chip sticker de integrante: borde de 2 px, sombra dura cuando está libre y
/// fondo resaltador (invertido) al seleccionarse.
class _MemberStickerChip extends StatefulWidget {
  const _MemberStickerChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_MemberStickerChip> createState() => _MemberStickerChipState();
}

class _MemberStickerChipState extends State<_MemberStickerChip> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final pressed = _pressed;
    final selected = widget.selected;
    return Semantics(
      button: true,
      selected: selected,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AppMotion.press,
            curve: AppMotion.standard,
            transform: Matrix4.translationValues(
              pressed ? AppShadows.offsetBadge.dx : 0,
              pressed ? AppShadows.offsetBadge.dy : 0,
              0,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: 7,
            ),
            decoration: BoxDecoration(
              color: selected ? AppColors.accentYellow : AppColors.surface,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              boxShadow: selected || pressed
                  ? const <BoxShadow>[]
                  : AppShadows.badge,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  selected
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  size: 13,
                  color: AppColors.text,
                ),
                const SizedBox(width: AppDimens.spaceXs),
                Flexible(
                  child: Text(
                    widget.label.toUpperCase(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: AppColors.text,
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

/// Invitado ya añadido: sticker de tinta con su botón de quitar (reemplaza al
/// `InputChip` Material, que traía píldora redondeada y elevación).
class _GuestStickerChip extends StatelessWidget {
  const _GuestStickerChip({
    super.key,
    required this.label,
    required this.onRemove,
  });

  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(left: AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.mail_outline_rounded, size: 13, color: AppColors.text),
          const SizedBox(width: AppDimens.spaceXs),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.3,
                color: AppColors.text,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.spaceXs),
          Semantics(
            button: true,
            label: 'Quitar invitado $label',
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: const Key('guest-chip-remove'),
                behavior: HitTestBehavior.opaque,
                onTap: onRemove,
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: AppColors.outline,
                        width: AppDimens.borderWidth,
                      ),
                    ),
                  ),
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: AppColors.text,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Aviso en línea (error o vacío) con la tipografía del sistema: texto en
/// negrita sobre caja de tinta, en lugar de `Text` suelto o `errorText`.
class _InlineNotice extends StatelessWidget {
  const _InlineNotice({required this.text, this.isError = false});

  final String text;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd,
        vertical: AppDimens.spaceSm,
      ),
      decoration: BoxDecoration(
        color: isError ? AppColors.surface : AppColors.surfaceLow,
        border: Border.all(
          color: isError ? AppColors.error : AppColors.border,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Row(
        children: [
          Icon(
            isError ? Icons.error_outline_rounded : Icons.info_outline_rounded,
            size: 16,
            color: isError ? AppColors.errorDeep : AppColors.text,
          ),
          const SizedBox(width: AppDimens.spaceSm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: isError ? AppColors.errorDeep : AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Barra de carga de tinta: borde de 2 px y relleno negro, sin el estilo
/// Material por defecto.
class _InkProgressBar extends StatelessWidget {
  const _InkProgressBar();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 10,
      decoration: BoxDecoration(
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: LinearProgressIndicator(
        minHeight: 6,
        color: AppColors.border,
        backgroundColor: AppColors.surfaceLow,
      ),
    );
  }
}

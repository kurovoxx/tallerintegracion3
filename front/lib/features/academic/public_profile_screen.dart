import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/models/profile_models.dart';
import '../../core/services/profile_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../notes/note_interaction_bar.dart';
import '../notes/notes_api.dart';
import '../notes/public_note_preview_screen.dart';

/// Abre en pantalla completa el perfil público identificado por [rawPublicId].
/// No navega si el ID no tiene el formato válido.
Future<void> openPublicProfile(
  BuildContext context,
  String rawPublicId, {
  VoidCallback? onNoteCopied,
}) {
  final publicId = normalizePublicId(rawPublicId);
  if (publicId == null) return Future<void>.value();
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          PublicProfileScreen(publicId: publicId, onNoteCopied: onNoteCopied),
    ),
  );
}

enum _ProfileLoadStatus { loading, ready, notFound, unavailable, failed }

/// Perfil de otro usuario identificado por `public_id` (nunca por UUID):
/// muestra solo su nombre e institución y la lista de sus apuntes públicos.
///
/// Un perfil privado oculta sus datos (Auth responde 404), pero sus apuntes
/// públicos siguen visibles: la pantalla los consulta igualmente y solo
/// muestra «perfil no disponible» si Notes tampoco reconoce el ID.
class PublicProfileScreen extends StatefulWidget {
  const PublicProfileScreen({
    super.key,
    required this.publicId,
    this.profileService,
    this.notesApi,
    this.onNoteCopied,
  });

  final String publicId;
  final ProfileService? profileService;
  final NotesApi? notesApi;
  final VoidCallback? onNoteCopied;

  @override
  State<PublicProfileScreen> createState() => _PublicProfileScreenState();
}

class _PublicProfileScreenState extends State<PublicProfileScreen> {
  late final String? _publicId = normalizePublicId(widget.publicId);
  late final ProfileService _profiles;
  late final NotesApi _notes;

  _ProfileLoadStatus _status = _ProfileLoadStatus.loading;
  PublicProfile? _profile;
  String? _profileError;

  /// Estado de seguir respecto a este perfil (null = sin cargar).
  FollowStatus? _followStatus;
  bool _isFollowingAction = false;

  /// Si es el perfil del usuario autenticado, no se muestra el botón seguir.
  bool _isOwnProfile = false;

  List<PublicProfileNote> _items = const [];
  String _cursor = '';
  bool _notesNotFound = false;
  bool _notesLoading = false;
  bool _loadingMore = false;
  String? _notesError;

  /// Generación de la carga de apuntes: una respuesta de una carga anterior
  /// (reintento, recarga) se descarta en vez de pisar la lista actual.
  int _notesGen = 0;

  /// Reloj lógico de los estados confirmados de like/guardado y su último
  /// valor por apunte. Vive solo en esta pantalla (nunca en una caché
  /// global), así que no se comparte entre sesiones ni usuarios.
  int _mutationClock = 0;
  final Map<String, (int, NoteInteractions)> _confirmed =
      <String, (int, NoteInteractions)>{};

  @override
  void initState() {
    super.initState();
    _profiles = widget.profileService ?? ProfileService();
    _notes = widget.notesApi ?? NotesApi();
    _load();
  }

  @override
  void dispose() {
    if (widget.profileService == null) _profiles.dispose();
    if (widget.notesApi == null) _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_publicId == null) {
      setState(() {
        _status = _ProfileLoadStatus.notFound;
        _profileError = 'El código de perfil no es válido.';
      });
      return;
    }
    _notesGen++; // invalida cualquier carga de apuntes en curso
    setState(() {
      _status = _ProfileLoadStatus.loading;
      _profileError = null;
      _profile = null;
      _items = const [];
      _cursor = '';
      _notesNotFound = false;
      _notesError = null;
      _notesLoading = false;
      _loadingMore = false;
    });
    await _loadProfile();
    // Un perfil privado muestra nombre y foto y conserva sus apuntes
    // públicos; un 404 de Auth se confirma contra Notes.
    if (mounted &&
        (_status == _ProfileLoadStatus.ready ||
            _status == _ProfileLoadStatus.notFound)) {
      await _loadNotes();
    }
  }

  Future<void> _loadProfile() async {
    try {
      final profile = await _profiles.getPublicProfile(_publicId!);
      if (!mounted) return;
      // No ofrecer "Seguir" si es el propio perfil.
      final ownId = ProfileService.current.value?.publicId;
      setState(() {
        _profile = profile;
        _isOwnProfile =
            ownId != null && ownId.isNotEmpty && ownId == profile.publicId;
        _status = _ProfileLoadStatus.ready;
      });
      // Cargar si el usuario autenticado ya sigue a este perfil (solo si no es propio).
      if (!_isOwnProfile) {
        await _loadFollowStatus();
      }
    } on ProfileApiException catch (e) {
      if (!mounted) return;
      final code = e.statusCode ?? 0;
      setState(() {
        if (code == 404 || e.code == 'invalid_public_id') {
          _status = _ProfileLoadStatus.notFound;
          _profileError = 'No encontramos un perfil con ese código.';
        } else if (code >= 500) {
          _status = _ProfileLoadStatus.unavailable;
          _profileError =
              'No pudimos consultar el perfil en este momento. Inténtalo más tarde.';
        } else {
          _status = _ProfileLoadStatus.failed;
          _profileError = e.message;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _status = _ProfileLoadStatus.failed;
        _profileError = 'No se pudo cargar el perfil. Revisa tu conexión.';
      });
    }
  }

  /// Carga si el usuario autenticado ya sigue a este perfil.
  Future<void> _loadFollowStatus() async {
    try {
      final status = await _profiles.getFollowStatus(_publicId!);
      if (!mounted) return;
      setState(() => _followStatus = status);
    } catch (_) {
      // El estado de follow no bloquea la visualización del perfil.
    }
  }

  /// Alterna seguir/dejar de seguir a este perfil.
  Future<void> _toggleFollow() async {
    if (_isFollowingAction || _followStatus == null) return;
    setState(() => _isFollowingAction = true);
    try {
      if (_followStatus!.following) {
        await _profiles.unfollowUser(_publicId!);
        if (!mounted) return;
        setState(
          () => _followStatus = FollowStatus(
            publicId: _publicId!,
            following: false,
          ),
        );
      } else {
        await _profiles.followUser(_publicId!);
        if (!mounted) return;
        setState(
          () => _followStatus = FollowStatus(
            publicId: _publicId!,
            following: true,
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo actualizar el seguimiento. Inténtalo de nuevo.',
      );
    } finally {
      if (!mounted) return;
      setState(() => _isFollowingAction = false);
    }
  }

  Future<void> _loadNotes({bool more = false}) async {
    if (_publicId == null) return;
    final cursor = more ? _cursor : '';
    final gen = ++_notesGen;
    final requestedAt = _mutationClock;
    bool stale() => !mounted || gen != _notesGen;
    setState(() {
      if (more) {
        _loadingMore = true;
      } else {
        _notesLoading = true;
        _notesError = null;
        _notesNotFound = false;
        _items = const [];
        _cursor = '';
      }
    });
    try {
      final page = await _notes.listPublicByPublicId(
        _publicId,
        cursor: cursor.isEmpty ? null : cursor,
      );
      if (stale()) return;
      final fresh = _withConfirmed(page.items, requestedAt);
      setState(() {
        _items = more ? [..._items, ...fresh] : fresh;
        _cursor = page.nextCursor;
      });
    } on NotesApiException catch (e) {
      if (stale()) return;
      final code = e.statusCode ?? 0;
      setState(() {
        if (code == 404) {
          _notesNotFound = true;
          _notesError = 'Este perfil ya no está disponible.';
        } else if (code >= 500) {
          _notesError =
              'No pudimos cargar los apuntes del perfil en este momento.';
        } else {
          _notesError = e.message;
        }
      });
    } catch (_) {
      if (stale()) return;
      setState(() {
        _notesError = 'No se pudieron cargar los apuntes del perfil.';
      });
    } finally {
      if (!stale()) {
        setState(() {
          _notesLoading = false;
          _loadingMore = false;
        });
      }
    }
  }

  /// Aplica un estado de like/guardado CONFIRMADO por el servidor (desde la
  /// tarjeta o desde la vista del apunte) y lo recuerda con su marca de
  /// tiempo lógica para que una página pedida antes no lo sobrescriba.
  void _updateNote(String noteId, NoteInteractions state) {
    if (!mounted) return;
    _mutationClock++;
    _confirmed[noteId] = (_mutationClock, state);
    setState(() {
      _items = [
        for (final item in _items)
          if (item.id == noteId) item.copyWith(interactions: state) else item,
      ];
    });
  }

  /// Superpone a una página recién recibida los estados confirmados DESPUÉS
  /// de que esa página se pidiera (la respuesta del servidor ya incluye los
  /// anteriores).
  List<PublicProfileNote> _withConfirmed(
    List<PublicProfileNote> page,
    int requestedAt,
  ) {
    if (_confirmed.isEmpty) return page;
    return [
      for (final item in page)
        switch (_confirmed[item.id]) {
          (final at, final state) when at > requestedAt => item.copyWith(
            interactions: state,
          ),
          _ => item,
        },
    ];
  }

  /// Abre la vista del apunte. Los likes/guardados confirmados allí se
  /// aplican a esta lista en cuanto ocurren, así que al volver la tarjeta ya
  /// muestra el estado real sin pedir de nuevo la página ni salir del perfil.
  Future<void> _openNote(PublicProfileNote note) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PublicNotePreviewScreen(
          noteId: note.id,
          initialTitle: note.title,
          api: _notes,
          onNoteCopied: widget.onNoteCopied,
          onInteractionsChanged: (state) => _updateNote(note.id, state),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = context.isDesktop;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: MaxWidthContainer(
          maxWidth: 960,
          padding: EdgeInsets.zero,
          child: ListView(
            padding: EdgeInsets.symmetric(
              horizontal: isDesktop ? AppDimens.spaceXl : AppDimens.spaceLg,
              vertical: AppDimens.spaceLg,
            ),
            children: <Widget>[
              _buildHeader(),
              const SizedBox(height: AppDimens.spaceLg),
              ..._buildContent(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        NeobrutalistIconButton(
          icon: Icons.arrow_back_rounded,
          tooltip: 'Volver',
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: AppDimens.spaceMd),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'PERFIL PÚBLICO',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                  letterSpacing: -0.5,
                ),
              ),
              SizedBox(height: 2),
              Text(
                'Su información y sus apuntes públicos',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.muted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _buildContent() {
    switch (_status) {
      case _ProfileLoadStatus.loading:
        return <Widget>[_buildLoadingCard()];
      case _ProfileLoadStatus.ready:
        return <Widget>[
          _buildProfileCard(),
          const SizedBox(height: AppDimens.spaceLg),
          _buildNotesSection(),
        ];
      case _ProfileLoadStatus.notFound:
        // Perfil privado: sus datos no son públicos, pero sus apuntes
        // públicos sí. Solo si Notes tampoco reconoce el ID (404) se muestra
        // «perfil no disponible».
        if (_notesLoading) return <Widget>[_buildLoadingCard()];
        if (!_notesNotFound && _publicId != null) {
          return <Widget>[
            _buildStateCard(
              key: const ValueKey('public-profile-hidden'),
              icon: Icons.visibility_off_rounded,
              title: 'PERFIL PRIVADO',
              message:
                  'Los datos de este perfil no son públicos, pero sus apuntes '
                  'públicos siguen visibles.',
              action: NeobrutalistButton(
                label: 'VOLVER',
                icon: Icons.arrow_back_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
            const SizedBox(height: AppDimens.spaceLg),
            _buildNotesSection(),
          ];
        }
        return <Widget>[
          _buildStateCard(
            key: const ValueKey('public-profile-not-found'),
            icon: Icons.person_off_rounded,
            title: 'PERFIL NO DISPONIBLE',
            message:
                _profileError ?? 'No encontramos un perfil con ese código.',
            action: NeobrutalistButton(
              label: 'VOLVER',
              icon: Icons.arrow_back_rounded,
              variant: NeobrutalistButtonVariant.secondary,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
        ];
      case _ProfileLoadStatus.unavailable:
        return <Widget>[
          _buildStateCard(
            key: const ValueKey('public-profile-unavailable'),
            icon: Icons.cloud_off_rounded,
            title: 'SERVICIO NO DISPONIBLE',
            message:
                _profileError ??
                'No pudimos consultar el perfil en este momento. Inténtalo más tarde.',
            action: NeobrutalistButton(
              label: 'REINTENTAR',
              icon: Icons.refresh_rounded,
              variant: NeobrutalistButtonVariant.accent,
              onPressed: _load,
            ),
          ),
        ];
      case _ProfileLoadStatus.failed:
        return <Widget>[
          _buildStateCard(
            key: const ValueKey('public-profile-error'),
            icon: Icons.error_outline_rounded,
            title: 'NO SE PUDO CARGAR EL PERFIL',
            message:
                _profileError ?? 'Revisa tu conexión e inténtalo de nuevo.',
            action: NeobrutalistButton(
              label: 'REINTENTAR',
              icon: Icons.refresh_rounded,
              variant: NeobrutalistButtonVariant.accent,
              onPressed: _load,
            ),
          ),
        ];
    }
  }

  Widget _buildLoadingCard() {
    return NeobrutalistCard(
      child: SizedBox(
        height: 180,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            CircularProgressIndicator(color: AppColors.border),
            SizedBox(height: AppDimens.spaceMd),
            Text(
              'CARGANDO PERFIL...',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.6,
                color: AppColors.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStateCard({
    required Key key,
    required IconData icon,
    required String title,
    required String message,
    required Widget action,
  }) {
    return NeobrutalistCard(
      key: key,
      child: Column(
        children: <Widget>[
          Icon(icon, size: 48, color: AppColors.text),
          const SizedBox(height: AppDimens.spaceMd),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 16,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 12.5,
              color: AppColors.mutedStrong,
              height: 1.4,
            ),
          ),
          const SizedBox(height: AppDimens.spaceLg),
          action,
        ],
      ),
    );
  }

  /// Tarjeta del perfil.
  ///
  /// Encabezado: avatar y nombre (elemento principal) y, si es privado, solo
  /// la etiqueta «Perfil privado». Perfil público: bloques de información en
  /// una cuadrícula adaptable. La descripción ocupa el ancho completo; correo,
  /// teléfono y universidad se reparten en 1, 2 o 3 columnas según el ancho
  /// disponible. Los campos vacíos se omiten (no dejan huecos). Un perfil
  /// privado ajeno solo trae nombre y foto desde Auth: no hay bloques.
  Widget _buildProfileCard() {
    final profile = _profile!;
    final name = profile.displayName.trim().isEmpty
        ? 'Sin nombre'
        : profile.displayName.trim();

    String? value(String? v) {
      final t = v?.trim() ?? '';
      return t.isEmpty ? null : t;
    }

    final description = profile.isPublic ? value(profile.description) : null;
    final facts = <_ProfileDetail>[
      if (profile.isPublic && value(profile.email) != null)
        _ProfileDetail(
          valueKey: const ValueKey('public-profile-email'),
          icon: Icons.alternate_email_rounded,
          label: 'Correo',
          value: value(profile.email)!,
        ),
      if (profile.isPublic && value(profile.phone) != null)
        _ProfileDetail(
          valueKey: const ValueKey('public-profile-phone'),
          icon: Icons.phone_rounded,
          label: 'Teléfono',
          value: value(profile.phone)!,
        ),
      if (profile.isPublic && value(profile.institution) != null)
        _ProfileDetail(
          valueKey: const ValueKey('public-profile-institution'),
          icon: Icons.apartment_rounded,
          label: 'Universidad',
          value: value(profile.institution)!,
        ),
    ];

    return NeobrutalistCard(
      key: const ValueKey('public-profile-card'),
      padding: const EdgeInsets.all(AppDimens.spaceXl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              _PublicAvatar(name: name, photoDataUrl: profile.photoDataUrl),
              const SizedBox(width: AppDimens.spaceLg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      name,
                      key: const ValueKey('public-profile-name'),
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        color: AppColors.text,
                        letterSpacing: -0.3,
                      ),
                    ),
                    if (!profile.isPublic) ...<Widget>[
                      const SizedBox(height: AppDimens.spaceSm),
                      const NeobrutalistBadge(
                        key: ValueKey('public-profile-private-badge'),
                        label: 'Perfil privado',
                        icon: Icons.lock_rounded,
                        compact: true,
                      ),
                    ],
                    const SizedBox(height: AppDimens.spaceMd),
                    if (!_isOwnProfile)
                      _FollowButton(
                        publicId: _publicId!,
                        following: _followStatus?.following ?? false,
                        isLoading: _isFollowingAction,
                        onToggle: _toggleFollow,
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (description != null || facts.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppDimens.spaceLg),
            Divider(
              color: AppColors.border,
              thickness: AppDimens.borderWidth,
              height: AppDimens.borderWidth,
            ),
            const SizedBox(height: AppDimens.spaceLg),
            LayoutBuilder(
              builder: (context, constraints) {
                const gap = AppDimens.spaceMd;
                final width = constraints.maxWidth;
                final columns = width >= 720 ? 3 : (width >= 440 ? 2 : 1);
                final cols = facts.isEmpty
                    ? 1
                    : (facts.length < columns ? facts.length : columns);
                final tileWidth = (width - gap * (cols - 1)) / cols;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (description != null)
                      _ProfileDetail(
                        valueKey: const ValueKey('public-profile-description'),
                        icon: Icons.notes_rounded,
                        label: 'Descripción',
                        value: description,
                      ),
                    if (description != null && facts.isNotEmpty)
                      const SizedBox(height: gap),
                    if (facts.isNotEmpty)
                      Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: <Widget>[
                          for (final f in facts)
                            SizedBox(width: tileWidth, child: f),
                        ],
                      ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNotesSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                'APUNTES PÚBLICOS',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                  letterSpacing: 0.3,
                ),
              ),
            ),
            if (_items.isNotEmpty)
              NeobrutalistBadge(
                label: '${_items.length}',
                icon: Icons.description_rounded,
                compact: true,
              ),
          ],
        ),
        const SizedBox(height: AppDimens.spaceMd),
        if (_notesLoading)
          Padding(
            padding: EdgeInsets.all(AppDimens.spaceXl),
            child: Center(
              child: CircularProgressIndicator(color: AppColors.border),
            ),
          )
        else if (_notesError != null)
          NeobrutalistCard(
            key: const ValueKey('public-profile-notes-error'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _notesError!,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceMd),
                NeobrutalistButton(
                  label: 'REINTENTAR',
                  icon: Icons.refresh_rounded,
                  variant: NeobrutalistButtonVariant.accent,
                  onPressed: () => _loadNotes(),
                ),
              ],
            ),
          )
        else if (_items.isEmpty)
          NeobrutalistCard(
            key: ValueKey('public-profile-notes-empty'),
            child: Text(
              'Este perfil aún no tiene apuntes públicos.',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
          )
        else ...<Widget>[
          for (final note in _items)
            Padding(
              padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
              child: _buildNoteCard(note),
            ),
          if (_cursor.isNotEmpty)
            Center(
              child: NeobrutalistButton(
                key: const ValueKey('public-profile-load-more'),
                label: _loadingMore ? 'CARGANDO...' : 'CARGAR MÁS',
                icon: Icons.expand_more_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _loadingMore ? null : () => _loadNotes(more: true),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildNoteCard(PublicProfileNote note) {
    final when = note.updatedAt ?? note.createdAt;
    return NeobrutalistCard(
      key: ValueKey('public-profile-note-${note.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            note.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: <Widget>[
              const NeobrutalistBadge(
                label: 'Público',
                tone: NeobrutalistTone.success,
                compact: true,
              ),
              if (when != null)
                NeobrutalistBadge(
                  label:
                      '${when.day.toString().padLeft(2, '0')}/'
                      '${when.month.toString().padLeft(2, '0')}/${when.year}',
                  compact: true,
                ),
            ],
          ),
          if (note.tags.isNotEmpty) ...[
            const SizedBox(height: AppDimens.spaceSm),
            Wrap(
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceSm,
              children: <Widget>[
                for (final tag in note.tags)
                  NeobrutalistBadge(
                    key: ValueKey('public-profile-note-tag-${note.id}-$tag'),
                    label: '#$tag',
                    tone: NeobrutalistTone.accent,
                    compact: true,
                  ),
              ],
            ),
          ],
          const SizedBox(height: AppDimens.spaceMd),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              NoteLikeSaveBar(
                api: _notes,
                initial: note.interactions,
                compact: true,
                // Al buscar su propio código, el autor no ve «Guardar».
                showSave: !note.isOwn,
                onChanged: (state) => _updateNote(note.id, state),
              ),
              NeobrutalistButton(
                key: ValueKey('public-profile-open-note-${note.id}'),
                label: 'VER APUNTE',
                icon: Icons.open_in_new_rounded,
                variant: NeobrutalistButtonVariant.info,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppDimens.spaceSm,
                  vertical: AppDimens.spaceXs + 2,
                ),
                onPressed: () => _openNote(note),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Avatar del perfil: la foto subida desde la app (data URL) o, si no hay o
/// no se puede decodificar, las iniciales del nombre.
class _PublicAvatar extends StatelessWidget {
  const _PublicAvatar({required this.name, this.photoDataUrl});

  final String name;
  final String? photoDataUrl;

  ImageProvider<Object>? get _photo {
    final url = photoDataUrl;
    if (url == null) return null;
    const marker = ';base64,';
    final at = url.indexOf(marker);
    if (at <= 0) return null;
    try {
      return MemoryImage(base64Decode(url.substring(at + marker.length)));
    } on FormatException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    const size = 72.0;
    final initials = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .take(2)
        .map((part) => part[0].toUpperCase())
        .join();
    final fallback = Text(
      initials.isEmpty ? 'U' : initials,
      style: TextStyle(
        fontSize: 26,
        fontWeight: FontWeight.w900,
        color: AppColors.text,
      ),
    );
    final photo = _photo;
    return Container(
      key: const ValueKey('public-profile-avatar'),
      width: size,
      height: size,
      alignment: Alignment.center,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radiusSoft),
        boxShadow: AppShadows.badge,
      ),
      child: photo == null
          ? fallback
          : Image(
              image: photo,
              fit: BoxFit.cover,
              width: size,
              height: size,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => fallback,
            ),
    );
  }
}

/// Bloque de dato del perfil público: pieza con borde y sombra dura (estilo
/// de las tarjetas de Sigma Academy). El ícono va en un recuadro pequeño
/// amarillo (acento) que acompaña sin dominar; la etiqueta es discreta
/// (MAYÚSCULAS, gris) y el valor, firme y seleccionable.
class _ProfileDetail extends StatelessWidget {
  const _ProfileDetail({
    required this.valueKey,
    required this.icon,
    required this.label,
    required this.value,
  });

  final Key valueKey;
  final IconData icon;
  final String label;
  final String value;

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
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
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
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            ),
            child: Icon(icon, size: 15, color: AppColors.text),
          ),
          const SizedBox(width: AppDimens.spaceMd),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: AppColors.muted,
                  ),
                ),
                const SizedBox(height: 3),
                SelectableText(
                  value,
                  key: valueKey,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.text,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Botón "Seguir" / "Siguiendo" para un perfil público.
/// Usa el estilo neobrutalista (borde negro, sombra dura) y cambia de color
/// según el estado: accent (no seguido) o secondary (ya seguido).
class _FollowButton extends StatelessWidget {
  const _FollowButton({
    required this.publicId,
    required this.following,
    required this.isLoading,
    required this.onToggle,
  });

  final String publicId;
  final bool following;
  final bool isLoading;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final label = following ? 'Siguiendo' : 'Seguir';
    final icon = following
        ? Icons.person_remove_rounded
        : Icons.person_add_rounded;
    final variant = following
        ? NeobrutalistButtonVariant.secondary
        : NeobrutalistButtonVariant.info;

    return NeobrutalistButton(
      key: key,
      label: isLoading ? 'Siguiendo…' : label,
      icon: icon,
      variant: variant,
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd,
        vertical: AppDimens.spaceSm,
      ),
      onPressed: isLoading ? null : onToggle,
    );
  }
}

// Ruta: front/lib/features/academic/followed_screen.dart
//
// Pestaña "Seguidos": lista las personas que el usuario autenticado sigue.
// Cada fila muestra el avatar, nombre, correo (si lo tiene) y un botón para
// dejar de seguir. Al tocar el nombre o avatar se abre el perfil público.
// Estilo Neo-Brutalism, consistente con GroupMembersTab.

import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/common_widgets.dart';
import '../../core/models/profile_models.dart';
import '../../core/models/social_models.dart';
import '../../core/services/profile_service.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/section_header.dart';
import '../notes/notes_api.dart';
import 'public_profile_screen.dart';

/// Resultado de comprobar un perfil antes de abrirlo desde «Buscar perfil».
enum _ProfileLookup { found, notFound, unavailable }

/// Pantalla de seguidos: muestra a quién sigue el usuario actual.
class FollowedScreen extends StatefulWidget {
  const FollowedScreen({
    super.key,
    ProfileService? service,
    SocialService? groupsService,
    NotesApi? notesApi,
  }) : _serviceOverride = service,
       _groupsServiceOverride = groupsService,
       _notesApiOverride = notesApi;

  final ProfileService? _serviceOverride;
  final SocialService? _groupsServiceOverride;
  final NotesApi? _notesApiOverride;

  @override
  State<FollowedScreen> createState() => _FollowedScreenState();
}

class _FollowedScreenState extends State<FollowedScreen> {
  late final ProfileService _social;
  late final SocialService _groupsService;
  late final NotesApi _notes;

  bool _loading = true;
  String? _error;
  List<FollowedUser> _following = const [];
  String? _busyUserId;

  // Grupos donde el usuario es admin (para invitar a alguien que sigue).
  List<MyGroup> _myGroups = const [];
  bool _loadingMyGroups = false;

  // Buscar perfil por código público (movido desde Perfil de Usuario).
  final _publicProfileSearchController = TextEditingController();
  String? _publicProfileSearchError;
  bool _searchingProfile = false;

  @override
  void initState() {
    super.initState();
    _social = widget._serviceOverride ?? ProfileService();
    _groupsService = widget._groupsServiceOverride ?? SocialService();
    _notes = widget._notesApiOverride ?? NotesApi();
    _load();
  }

  @override
  void dispose() {
    _publicProfileSearchController.dispose();
    if (widget._serviceOverride == null) _social.dispose();
    if (widget._groupsServiceOverride == null) _groupsService.dispose();
    if (widget._notesApiOverride == null) _notes.dispose();
    super.dispose();
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    if (error) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    final profile = ProfileService.current.value;
    if (profile == null || profile.publicId.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'No se pudo obtener tu código de perfil.';
        _following = const [];
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _social.listFollowing(profile.publicId);
      if (!mounted) return;
      setState(() {
        _following = list;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'No se pudieron cargar los seguidos.';
      });
    }
  }

  /// Alterna dejar de seguir a un usuario.
  Future<void> _toggleUnfollow(FollowedUser followed) async {
    setState(() => _busyUserId = followed.userId);
    try {
      await _social.unfollowUser(followed.publicId);
      if (!mounted) return;
      _load();
      _snack('Has dejado de seguir a ${followed.displayName}.');
    } catch (_) {
      if (!mounted) return;
      _snack('No se pudo dejar de seguir.', error: true);
    } finally {
      if (mounted) setState(() => _busyUserId = null);
    }
  }

  Future<void> _inviteToGroup(FollowedUser followed) async {
    setState(() {
      _busyUserId = followed.userId;
      _loadingMyGroups = true;
    });
    try {
      _myGroups = await _groupsService.listMyGroups();
      if (!mounted) return;
      final adminGroups = _myGroups.where((group) => group.isAdmin).toList();
      if (adminGroups.isEmpty) {
        _snack('Necesitas ser administrador de un grupo para invitar.');
        return;
      }

      final selectedGroup = await showNeobrutalistDialog<MyGroup>(
        context: context,
        dialog: NeobrutalistDialog(
          title: 'Invitar a ${followed.displayName}',
          cancelLabel: 'Cancelar',
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Elige el grupo al que quieres invitar a esta persona.',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: AppDimens.spaceMd),
              for (final group in adminGroups) ...[
                NeobrutalistButton(
                  label: group.name,
                  labelLines: 3,
                  icon: Icons.groups_rounded,
                  variant: NeobrutalistButtonVariant.secondary,
                  expand: true,
                  onPressed: () => Navigator.of(context).pop(group),
                ),
                const SizedBox(height: AppDimens.spaceSm),
              ],
            ],
          ),
        ),
      );
      if (selectedGroup == null || !mounted) return;

      await _groupsService.inviteToGroup(
        groupId: selectedGroup.groupId,
        invitedUserId: followed.userId,
      );
      if (!mounted) return;
      _snack(
        'Invitación enviada a ${followed.displayName} para ${selectedGroup.name}.',
      );
    } on SocialApiException catch (e) {
      if (mounted) _snack(e.message, error: true);
    } catch (_) {
      if (mounted) _snack('No se pudo enviar la invitación.', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _busyUserId = null;
          _loadingMyGroups = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = context.breakpoint == AppBreakpoint.compact;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: HeaderListPage(
          padding: EdgeInsets.fromLTRB(
            compact ? AppDimens.spaceLg : AppDimens.spaceXl,
            AppDimens.spaceXl,
            compact ? AppDimens.spaceLg : AppDimens.spaceXl,
            compact ? AppDimens.spaceLg : 0,
          ),
          header: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _header(),
              const SizedBox(height: AppDimens.spaceLg),
              _profileSearchCard(),
            ],
          ),
          sliver: _body(),
        ),
      ),
    );
  }

  Widget _header() {
    final count = _following.length;
    return SectionHeroHeader(
      tag: 'MI PERFIL',
      title: 'SIGUIENDO',
      trailing: NeobrutalistIconButton(
        icon: Icons.refresh_rounded,
        tooltip: 'Actualizar',
        onPressed: _load,
      ),
      stats: [
        SectionHeroStat(
          icon: Icons.people_alt_rounded,
          label: _loading
              ? '— seguidos'
              : count == 1
              ? '1 seguido'
              : '$count seguidos',
        ),
      ],
    );
  }

  /// Lista como sliver; carga, error y vacío van centrados en lo que queda.
  Widget _body() {
    final status = _status();
    if (status != null) {
      return SliverFillRemaining(hasScrollBody: false, child: status);
    }
    return SliverPadding(
      padding: EdgeInsets.all(context.isCompact ? 0 : AppDimens.spaceMd),
      sliver: SliverList.builder(
        itemCount: _following.length,
        itemBuilder: (_, i) => _followedCard(_following[i]),
      ),
    );
  }

  /// Carga, error o lista vacía; null cuando hay perfiles que mostrar.
  Widget? _status() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppDimens.spaceXl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.error_outline_rounded, size: 32),
              const SizedBox(height: AppDimens.spaceSm),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: AppDimens.spaceMd),
              NeobrutalistButton(
                label: 'Reintentar',
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _load,
              ),
            ],
          ),
        ),
      );
    }
    if (_following.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(Icons.person_add_outlined, size: 64, color: AppColors.muted),
            SizedBox(height: AppDimens.spaceMd),
            Text(
              'Aún no sigues a nadie.',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 16,
                color: AppColors.text,
              ),
            ),
            SizedBox(height: AppDimens.spaceSm),
            Text(
              'Busca un perfil por código y dale a «Seguir» para que aparezca aquí.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.mutedStrong,
              ),
            ),
          ],
        ),
      );
    }
    return null;
  }

  Widget _followedCard(FollowedUser u) {
    final busy = _busyUserId == u.userId;
    final invite = _action(
      _loadingMyGroups && busy ? 'Cargando…' : 'Invitar',
      Icons.group_add_rounded,
      NeobrutalistButtonVariant.accent,
      busy ? null : () => _inviteToGroup(u),
    );
    final unfollow = _action(
      'Dejar de seguir',
      Icons.person_remove_rounded,
      NeobrutalistButtonVariant.secondary,
      busy ? null : () => _toggleUnfollow(u),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: AppDimens.spaceMd),
      child: NeobrutalistCard(
        padding: const EdgeInsets.all(AppDimens.spaceMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _avatar(u),
                const SizedBox(width: AppDimens.spaceMd),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        u.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 14,
                        ),
                      ),
                      if (u.publicId.isNotEmpty)
                        Text(
                          'Código: ${u.publicId}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.muted,
                          ),
                        ),
                      const SizedBox(height: AppDimens.spaceSm),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppDimens.spaceMd),
            NeobrutalistButtonGroup(
              children: <NeobrutalistButton>[
                _action(
                  'Ver perfil',
                  Icons.person_rounded,
                  NeobrutalistButtonVariant.secondary,
                  () => _openProfile(u),
                ),
                // En el celular «Dejar de seguir» va al final: es la más larga
                // y ocupa su propia fila.
                if (context.isCompact) ...[
                  invite,
                  unfollow,
                ] else ...[
                  unfollow,
                  invite,
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  ImageProvider<Object>? _photoProvider(FollowedUser u) {
    final url = u.photoThumbUrl;
    if (url == null || url.isEmpty) return null;
    const marker = ';base64,';
    final at = url.indexOf(marker);
    if (at <= 0) {
      // URL HTTP normal
      return NetworkImage(url);
    }
    try {
      return MemoryImage(base64Decode(url.substring(at + marker.length)));
    } on FormatException {
      return null;
    }
  }

  Widget _avatar(FollowedUser u) {
    return CircleAvatar(
      radius: 20,
      backgroundImage: _photoProvider(u),
      child: u.photoThumbUrl == null || u.photoThumbUrl!.isEmpty
          ? Text(
              u.displayName.isNotEmpty ? u.displayName[0].toUpperCase() : '?',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w900),
            )
          : null,
    );
  }

  NeobrutalistButton _action(
    String label,
    IconData icon,
    NeobrutalistButtonVariant variant,
    VoidCallback? onPressed,
  ) {
    return NeobrutalistButton(
      label: label,
      icon: icon,
      variant: variant,
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceMd,
        vertical: AppDimens.spaceSm,
      ),
      onPressed: onPressed,
    );
  }

  Future<void> _openProfile(FollowedUser u) async {
    if (u.publicId.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PublicProfileScreen(publicId: u.publicId),
      ),
    );
  }

  /// «Buscar perfil»: interpreta el código escrito, comprueba que el perfil
  /// existe y lo abre en pantalla completa. No busca por nombre, correo,
  /// teléfono ni identificador interno, y no acepta enlaces.
  Future<void> _handleSearchProfile() async {
    if (_searchingProfile) return;
    final parsed = parsePublicIdInput(_publicProfileSearchController.text);
    if (!parsed.isValid) {
      setState(() {
        _publicProfileSearchError = publicIdInputMessage(parsed.error!);
      });
      return;
    }
    final publicId = parsed.publicId!;
    FocusScope.of(context).unfocus();
    setState(() {
      _publicProfileSearchError = null;
      _searchingProfile = true;
    });
    final lookup = await _lookupPublicProfile(publicId);
    if (!mounted) return;
    setState(() {
      _searchingProfile = false;
      switch (lookup) {
        case _ProfileLookup.found:
          break;
        case _ProfileLookup.notFound:
          _publicProfileSearchError =
              'No encontramos un perfil con ese código.';
        case _ProfileLookup.unavailable:
          _publicProfileSearchError =
              'No pudimos buscar el perfil en este momento. Inténtalo más tarde.';
      }
    });
    if (lookup == _ProfileLookup.found) {
      await openPublicProfile(context, publicId);
    }
  }

  /// Auth responde 200 tanto para perfiles públicos como privados (estos solo
  /// con nombre y foto). Un 404 de Auth se confirma contra Notes (compatible
  /// con un Auth anterior que respondía 404 a los privados): solo es
  /// «inexistente» si Notes también responde 404.
  Future<_ProfileLookup> _lookupPublicProfile(String publicId) async {
    try {
      await _social.getPublicProfile(publicId);
      return _ProfileLookup.found;
    } on ProfileApiException catch (e) {
      if (e.statusCode != 404) return _ProfileLookup.unavailable;
    } catch (_) {
      return _ProfileLookup.unavailable;
    }
    try {
      await _notes.listPublicByPublicId(publicId, limit: 1);
      return _ProfileLookup.found;
    } on NotesApiException catch (e) {
      return e.statusCode == 404
          ? _ProfileLookup.notFound
          : _ProfileLookup.unavailable;
    } catch (_) {
      return _ProfileLookup.unavailable;
    }
  }

  Widget _profileSearchCard() {
    final searchButton = NeobrutalistButton(
      key: const ValueKey('public-profile-open'),
      label: _searchingProfile ? 'BUSCANDO…' : 'BUSCAR',
      icon: Icons.person_search_rounded,
      variant: NeobrutalistButtonVariant.info,
      expand: true,
      onPressed: _searchingProfile ? null : _handleSearchProfile,
    );

    return Padding(
      // En compacto, alineado con la cabecera y las tarjetas.
      padding: context.isCompact
          ? const EdgeInsets.only(bottom: AppDimens.spaceXl)
          : const EdgeInsets.all(AppDimens.spaceMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Buscar perfil',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 12,
              letterSpacing: 0.5,
              color: AppColors.muted,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            'Ingresa el código del perfil que deseas buscar.',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppColors.mutedStrong,
              height: 1.4,
            ),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          TextField(
            key: const ValueKey('public-profile-search'),
            controller: _publicProfileSearchController,
            enabled: !_searchingProfile,
            onSubmitted: (_) => _handleSearchProfile(),
            onChanged: (_) {
              if (_publicProfileSearchError != null) {
                setState(() => _publicProfileSearchError = null);
              }
            },
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 14,
              color: AppColors.text,
            ),
            decoration:
                appInputDecoration(
                  context.isCompact
                      ? 'Código del perfil'
                      : 'Ingresa el código del perfil que deseas buscar',
                ).copyWith(
                  prefixIcon: Icon(
                    Icons.person_search_rounded,
                    size: 18,
                    color: AppColors.text,
                  ),
                  errorText: _publicProfileSearchError,
                  errorMaxLines: 3,
                ),
          ),
          if (_searchingProfile) ...[
            const SizedBox(height: AppDimens.spaceSm),
            LinearProgressIndicator(
              key: ValueKey('public-profile-searching'),
              color: AppColors.border,
              backgroundColor: AppColors.surface,
            ),
          ],
          const SizedBox(height: AppDimens.spaceMd),
          searchButton,
        ],
      ),
    );
  }
}

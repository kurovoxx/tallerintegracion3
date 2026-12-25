import 'package:flutter/material.dart';

import '../../core/models/social_models.dart';
import '../../core/services/notes_sharing_service.dart';
import '../../core/services/social_service.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/app_toast.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/public_link_dialog.dart';
import 'notes_api.dart' as notes;

enum _ShareDestination { group, link }

Future<void> showNoteShareFlow({
  required BuildContext context,
  required String noteId,
  SocialService? socialService,
  NotesSharingService? sharingService,
}) async {
  final destination = await showNeobrutalistDialog<_ShareDestination>(
    context: context,
    dialog: const _ShareDestinationDialog(),
  );
  if (destination == null || !context.mounted) return;
  if (destination == _ShareDestination.link) {
    if (!isPublic) {
      _snack(
        context,
        'Solo puedes generar un enlace público de apuntes públicos.',
        error: true,
      );
      return;
    }
    final ownsNotesApi = notesApi == null;
    final api = notesApi ?? notes.NotesApi();
    try {
      final link = await api.createPublicShareLink(noteId: noteId);
      if (!context.mounted) return;
      final copied = await showPublicLinkDialog(
        context: context,
        url: link.url.isEmpty ? '/n/${link.token}' : link.url,
        description:
            'Cualquier persona con este enlace puede ver una copia congelada '
            'del apunte, aunque luego cambies su privacidad.',
      );
      if (copied == true && context.mounted) {
        _snack(context, 'Enlace público copiado.');
      }
    } on notes.NotesApiException catch (e) {
      if (!context.mounted) return;
      _snack(context, e.message, error: true);
    } catch (_) {
      if (!context.mounted) return;
      _snack(context, 'No se pudo crear el enlace público.', error: true);
    } finally {
      if (ownsNotesApi) api.dispose();
    }
    return;
  }

  final ownsSocial = socialService == null;
  final social = socialService ?? SocialService();
  MyGroup? group;
  try {
    group = await showNeobrutalistDialog<MyGroup>(
      context: context,
      dialog: _GroupPickerDialog(service: social),
    );
  } finally {
    if (ownsSocial) social.dispose();
  }
  if (group == null || !context.mounted) return;

  final ownsSharing = sharingService == null;
  final sharing = sharingService ?? NotesSharingService();
  try {
    await sharing.shareNote(noteId: noteId, groupId: group.groupId);
    if (!context.mounted) return;
    showAppSuccessToast(context, 'Apunte compartido con "${group.name}".');
  } on NotesApiException catch (e) {
    if (!context.mounted) return;
    if (e.statusCode == 403 || e.code == 'forbidden') {
      await showNeobrutalistDialog<void>(
        context: context,
        dialog: const _SharePermissionDialog(),
      );
    } else {
      _showShareError(context, e.message);
    }
  } catch (_) {
    if (!context.mounted) return;
    _showShareError(context, 'No se pudo compartir el apunte.');
  } finally {
    if (ownsSharing) sharing.dispose();
  }
}

void _showShareError(BuildContext context, String message) {
  if (!context.mounted) return;
  showAppErrorDialog(context, message: message);
}

class _GroupPickerDialog extends StatefulWidget {
  const _GroupPickerDialog({required this.service});

  final SocialService service;

  @override
  State<_GroupPickerDialog> createState() => _GroupPickerDialogState();
}

class _GroupPickerDialogState extends State<_GroupPickerDialog> {
  List<MyGroup>? _groups;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _groups = null;
      _error = null;
    });
    try {
      final groups = await widget.service.listMyGroups();
      if (!mounted) return;
      setState(() => _groups = groups);
    } on SocialApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = 'No se pudieron cargar tus grupos.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Compartir con un grupo',
      cancelLabel: 'Cancelar',
      content: _content(),
    );
  }

  Widget _content() {
    if (_error != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: AppDimens.spaceMd),
          NeobrutalistButton(
            label: 'Reintentar',
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: _load,
          ),
        ],
      );
    }
    final groups = _groups;
    if (groups == null) {
      return const SizedBox(
        height: 96,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (groups.isEmpty) {
      return const Text(
        'No perteneces a ningún grupo.',
        textAlign: TextAlign.center,
      );
    }
    // En el celular se desplaza el diálogo: con dos scrolls el último grupo
    // podía quedar tapado.
    final scrollsAll = context.scrollsWholePage;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: scrollsAll ? double.infinity : 300,
      ),
      child: ListView.separated(
        shrinkWrap: true,
        physics: scrollsAll ? const NeverScrollableScrollPhysics() : null,
        itemCount: groups.length,
        separatorBuilder: (_, _) => const SizedBox(height: AppDimens.spaceSm),
        itemBuilder: (context, index) {
          final group = groups[index];
          return NeobrutalistCard(
            onTap: () => Navigator.of(context).pop(group),
            padding: const EdgeInsets.all(AppDimens.spaceMd),
            child: Row(
              children: [
                const Icon(Icons.groups_rounded, size: 18),
                const SizedBox(width: AppDimens.spaceSm),
                Expanded(
                  child: Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                    ),
                  ),
                ),
                if (group.isAdmin)
                  const NeobrutalistBadge(
                    label: 'Admin',
                    tone: NeobrutalistTone.pending,
                    compact: true,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SharePermissionDialog extends StatelessWidget {
  const _SharePermissionDialog();

  @override
  Widget build(BuildContext context) {
    return NeobrutalistDialog(
      title: 'Sin permiso',
      content: const Text(
        'Actualmente no tienes permiso para compartir apuntes a este grupo',
      ),
      actions: [
        NeobrutalistButton(
          label: 'Ok',
          variant: NeobrutalistButtonVariant.accent,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

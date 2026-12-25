import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/common_widgets.dart';
import '../../core/database/app_database_manager.dart';
import '../../core/database/local_notes_repository.dart';
import '../../core/database/app_database.dart';
import '../../core/services/authed_client.dart';
import '../../core/models/profile_models.dart';
import '../../core/services/account_deletion_service.dart';
import '../../core/services/api_config.dart';
import '../../core/services/auth_service.dart';
import '../../core/services/profile_service.dart';
import '../../core/services/session_expiry_navigation.dart';
import '../../core/services/session_manager.dart';
import '../notes/drive_sync_signal.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/career_combobox.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/university_combobox.dart';
import '../auth/account_deletion_dialog.dart';
import '../auth/google_drive_service.dart';
import '../notes/attachment_resources.dart';
import '../notes/notes_api.dart';
import 'academic_api.dart';
import 'evaluation_reminder_settings.dart';
import 'profile_photo_crop.dart';
import 'public_profile_screen.dart';

const String kSubjectApproved = 'approved';
const String kSubjectInProgress = 'in_progress';
const String kSubjectFailed = 'failed';
const String kSubjectPending = 'pending';

String formatGrade(num raw) {
  final value = raw >= 10 ? raw / 10 : raw.toDouble();
  return value.toStringAsFixed(1);
}

String formatRole(String rawRole) {
  switch (rawRole) {
    case 'teacher':
      return 'Docente';
    case 'student':
    default:
      return 'Estudiante';
  }
}

double? computeAttendance({
  required int? totalClasses,
  required int unjustifiedAbsences,
}) {
  if (totalClasses == null || totalClasses <= 0) return null;
  final ratio = 1 - (unjustifiedAbsences / totalClasses);
  return (ratio * 100).clamp(0, 100).toDouble();
}

enum _DriveStatus {
  checking,
  idle,
  connecting,
  connected,
  disconnecting,
  error,
}

class _DriveLocalBackupSummary {
  const _DriveLocalBackupSummary({
    required this.noteCount,
    required this.attachmentCount,
  });

  final int noteCount;
  final int attachmentCount;
}

class ProfileScreen extends StatefulWidget {
  final Map<String, dynamic>? userData;

  /// Al cargar, desplaza la vista hasta la tarjeta «Google Drive» (se usa al
  /// llegar desde la sugerencia de conectar Drive en Apuntes).
  final bool scrollToDrive;

  const ProfileScreen({
    super.key,
    this.userData,
    this.scrollToDrive = false,
    ProfileService? service,
    AccountDeletionService? accountDeletionService,
    NotesApi? notesApi,
    this.academicApi,
  }) : _serviceOverride = service,
       _accountDeletionOverride = accountDeletionService,
       _notesApiOverride = notesApi;

  /// Cliente de Academic inyectable (pruebas) para la preferencia de
  /// recordatorios de evaluaciones por correo (5_4_4).
  final AcademicApi? academicApi;

  final ProfileService? _serviceOverride;
  final AccountDeletionService? _accountDeletionOverride;

  /// Cliente de Notes inyectable (pruebas) para comprobar si un perfil
  /// privado existe antes de abrirlo desde «Buscar perfil».
  final NotesApi? _notesApiOverride;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _isLoading = true;
  bool _isSaving = false;
  bool _hasError = false;
  bool _isEditing = false;
  String? _errorMessage;

  UserProfile? _profile;
  // null = sin cambios; '' = quitar foto; data URL = foto recortada pendiente.
  String? _draftPhotoUrl;
  // Miniatura 96x96 del mismo recorte para listados de grupos.
  String? _draftPhotoThumbUrl;
  late final ProfileService _service;
  AccountDeletionService? _ownedDeletionService;
  bool _deletionDialogOpen = false;

  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _institutionController = TextEditingController();
  final _careerController = TextEditingController();
  final _descriptionController = TextEditingController();
  // Correo de Google declarado por el usuario para conectar Drive.
  // Viaja como login_hint en OAuth y como expected_email al backend,
  // que lo compara con el email real de userinfo (anti cuenta equivocada).
  final _googleEmailController = TextEditingController();
  String _draftVisibility = 'public';
  _DriveStatus _driveStatus = _DriveStatus.idle;
  final GlobalKey _driveCardKey = GlobalKey(debugLabel: 'profile-drive-card');
  bool _scrolledToDrive = false;

  @override
  void initState() {
    super.initState();
    _service = widget._serviceOverride ?? ProfileService();
    SessionManager.revision.addListener(_sessionChanged);
    _restoreDriveStatus();
    _loadProfile();
  }

  bool _sameSession(int revision) =>
      mounted && revision == SessionManager.revision.value;

  void _sessionChanged() {
    setState(() {
      _profile = null;
      _draftPhotoUrl = null;
      _draftPhotoThumbUrl = null;
      _driveStatus = _DriveStatus.checking;
      _isLoading = true;
      _isEditing = false;
      _isSaving = false;
      _googleEmailController.clear();
      _nameController.clear();
      _phoneController.clear();
      _institutionController.clear();
      _descriptionController.clear();
    });
    if (SessionManager.isLoggedIn) {
      _restoreDriveStatus();
      _loadProfile();
    }
  }

  Future<void> _restoreDriveStatus() async {
    final revision = SessionManager.revision.value;
    setState(() => _driveStatus = _DriveStatus.checking);
    try {
      final connected = await _service.getDriveStatus();
      if (!mounted || !_sameSession(revision)) return;
      setState(
        () => _driveStatus = connected
            ? _DriveStatus.connected
            : _DriveStatus.idle,
      );
    } catch (_) {
      if (!mounted || !_sameSession(revision)) return;
      setState(() => _driveStatus = _DriveStatus.error);
    }
  }

  @override
  void dispose() {
    SessionManager.revision.removeListener(_sessionChanged);
    _nameController.dispose();
    _phoneController.dispose();
    _institutionController.dispose();
    _careerController.dispose();
    _descriptionController.dispose();
    _googleEmailController.dispose();
    if (widget._serviceOverride == null) _service.dispose();
    _ownedDeletionService?.dispose();
    super.dispose();
  }

  /// Lleva la tarjeta de Google Drive a la vista una sola vez, tras el primer
  /// frame con el perfil cargado.
  void _maybeScrollToDrive() {
    if (!widget.scrollToDrive || _scrolledToDrive) return;
    _scrolledToDrive = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _driveCardKey.currentContext;
      if (!mounted || ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
        alignment: 0.1,
      );
    });
  }

  // Contrato real: GET /profile/me (Auth).
  // Ver back/auth/cmd/server/main.go:107 y profile_handler.go:46.
  Future<void> _loadProfile() async {
    final revision = SessionManager.revision.value;
    setState(() {
      _isLoading = true;
      _hasError = false;
      _isEditing = false;
      _draftPhotoUrl = null;
      _draftPhotoThumbUrl = null;
      _errorMessage = null;
    });

    try {
      final p = await _service.getProfile();
      if (!mounted || !_sameSession(revision)) return;
      setState(() {
        _profile = p;
        _isLoading = false;
      });
      _maybeScrollToDrive();
    } on ProfileApiException catch (_) {
      if (!mounted || !_sameSession(revision)) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
        _errorMessage = 'No se pudo cargar tu perfil. Revisa tu conexión.';
      });
    } catch (_) {
      if (!mounted || !_sameSession(revision)) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
        _errorMessage = 'No se pudo cargar tu perfil. Revisa tu conexión.';
      });
    }
  }

  // ---------------------------------------------------------------------
  // MÁQUINA DE ESTADOS: modo vista <-> modo edición in-place (_isEditing)
  // ---------------------------------------------------------------------

  bool get _canEdit => !_isLoading && !_isSaving && _profile != null;

  void _startEditing() {
    final p = _profile;
    if (p == null || !_canEdit) return;

    _nameController.text = p.displayName;
    _phoneController.text = p.phone ?? '';
    _institutionController.text = p.institution ?? '';
    _careerController.text = p.career ?? '';
    _descriptionController.text = p.description ?? '';

    setState(() {
      _draftPhotoUrl = null;
      _draftPhotoThumbUrl = null;
      _draftVisibility = p.visibility == 'private' ? 'private' : 'public';
      _isEditing = true;
    });
  }

  void _cancelEditing() {
    if (_isSaving) return;
    setState(() {
      _draftPhotoUrl = null;
      _draftPhotoThumbUrl = null;
      _isEditing = false;
    });
  }

  String get _photoPreviewUrl => _draftPhotoUrl ?? _profile?.photoUrl ?? '';

  Future<void> _pickAndCropPhoto({required bool saveImmediately}) async {
    if (_isSaving) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final bytes = await pickProfilePhotoBytes();
      if (bytes == null) return;
      if (bytes.length > 12 * 1024 * 1024) {
        if (!mounted) return;
        showAppErrorDialog(
          context,
          message: 'La imagen supera 12 MB. Elige una foto más liviana.',
        );
        return;
      }
      if (!mounted) return;
      final cropped = await showProfilePhotoCropDialog(context, bytes);
      if (cropped == null) return;
      final dataUrl = profilePhotoToDataUrl(cropped.fullPng);
      final thumbUrl = profilePhotoToDataUrl(cropped.thumbPng);
      if (saveImmediately) {
        await _saveProfilePhoto(dataUrl, thumbUrl, messenger);
      } else if (mounted) {
        setState(() {
          _draftPhotoUrl = dataUrl;
          _draftPhotoThumbUrl = thumbUrl;
        });
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Foto lista. Guarda los cambios para aplicarla.'),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo procesar la imagen. Prueba con otra foto.',
      );
    }
  }

  Future<void> _saveProfilePhoto(
    String dataUrl,
    String thumbUrl,
    ScaffoldMessengerState messenger,
  ) async {
    final revision = SessionManager.revision.value;
    setState(() => _isSaving = true);
    try {
      final updated = await _service.patchProfile(<String, dynamic>{
        'photo_url': dataUrl,
        'photo_thumb_url': thumbUrl,
      });
      if (!mounted || !_sameSession(revision)) return;
      setState(() {
        _profile = updated;
        _draftPhotoUrl = null;
        _draftPhotoThumbUrl = null;
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text('Foto de perfil actualizada.'),
          backgroundColor: AppColors.border,
        ),
      );
    } on ProfileApiException catch (_) {
      if (!mounted || !_sameSession(revision)) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo guardar la foto. Inténtalo de nuevo.',
      );
    } catch (_) {
      if (!mounted || !_sameSession(revision)) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo guardar la foto. Inténtalo de nuevo.',
      );
    } finally {
      if (_sameSession(revision)) setState(() => _isSaving = false);
    }
  }

  void _removeDraftPhoto() {
    if (_isSaving) return;
    setState(() {
      _draftPhotoUrl = '';
      _draftPhotoThumbUrl = '';
    });
  }

  // Contrato real: PATCH /profile/me (parcial).
  // Campos omitidos no cambian; vacíos borran a NULL (salvo display_name).
  Future<void> _handleSave() async {
    final revision = SessionManager.revision.value;
    if (_profile == null || _isSaving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _isSaving = true);
    try {
      final patch = <String, dynamic>{
        'display_name': _nameController.text.trim(),
        'phone': _phoneController.text.trim(),
        'institution': _institutionController.text.trim(),
        'career': _careerController.text.trim(),
        'description': _descriptionController.text.trim(),
        'visibility': _draftVisibility,
        if (_draftPhotoUrl != null) 'photo_url': _draftPhotoUrl,
        if (_draftPhotoUrl != null)
          'photo_thumb_url': _draftPhotoThumbUrl ?? '',
      };
      final updated = await _service.patchProfile(patch);
      if (!mounted || !_sameSession(revision)) return;
      setState(() {
        _profile = updated;
        _draftPhotoUrl = null;
        _draftPhotoThumbUrl = null;
        _isEditing = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Cambios guardados.',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          backgroundColor: AppColors.border,
        ),
      );
    } on ProfileApiException catch (_) {
      if (!mounted || !_sameSession(revision)) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo guardar. Revisa los datos e inténtalo de nuevo.',
      );
    } catch (_) {
      if (!mounted || !_sameSession(revision)) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo guardar. Revisa los datos e inténtalo de nuevo.',
      );
    } finally {
      if (_sameSession(revision)) setState(() => _isSaving = false);
    }
  }

  Future<void> _handleConnectDrive() async {
    final revision = SessionManager.revision.value;
    if (_driveStatus == _DriveStatus.connecting ||
        _driveStatus == _DriveStatus.disconnecting) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final declaredEmail = _googleEmailController.text.trim();
    if (declaredEmail.isEmpty) {
      showAppErrorDialog(
        context,
        message: 'Escribe tu correo de Google para conectar Drive',
      );
      return;
    }
    setState(() => _driveStatus = _DriveStatus.connecting);

    try {
      // Config OAuth desde el backend (.env raíz como única fuente).
      await GoogleDriveService.ensureConfigured(backendBaseUrl: authApiBaseUrl);
      if (!mounted || !_sameSession(revision)) return;
      // En web y móvil (Android/iOS) el navegador externo no vuelve a un
      // servidor loopback en segundo plano: se usa el diálogo pegar-código.
      final useManualCodeFlow =
          kIsWeb ||
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS;
      String? code;
      String? desktopRedirect;
      if (useManualCodeFlow) {
        code = await _askWebAuthCode(messenger, declaredEmail);
      } else {
        try {
          final auth = await GoogleDriveService().getDesktopAuthCode(
            loginHint: declaredEmail,
          );
          code = auth?.code;
          desktopRedirect = auth?.redirectUri;
        } on LocalPortBusyException {
          // Puerto ocupado: fallback manual con mensaje claro (no genérico).
          if (!mounted || !_sameSession(revision)) return;
          setState(() => _driveStatus = _DriveStatus.idle);
          showAppErrorDialog(
            context,
            message:
                'Puerto local ocupado por otra app: autoriza con el flujo manual.',
          );
          code = await _askWebAuthCode(messenger, declaredEmail);
          desktopRedirect = null;
        }
      }
      if (code == null) {
        if (!mounted || !_sameSession(revision)) return;
        setState(() => _driveStatus = _DriveStatus.idle);
        messenger.showSnackBar(
          const SnackBar(content: Text('Conexión con Drive cancelada')),
        );
        await _restoreDriveStatus();
        return;
      }
      if (!mounted || !_sameSession(revision)) return;
      final token = SessionManager.token;
      if (token == null) {
        if (!mounted || !_sameSession(revision)) return;
        setState(() => _driveStatus = _DriveStatus.idle);
        showAppErrorDialog(context, message: 'No hay sesión');
        return;
      }
      final result = await GoogleDriveService().connectDrive(
        backendBaseUrl: authApiBaseUrl,
        appAccessToken: token,
        oauthCode: code,
        expectedEmail: declaredEmail,
        redirectUri: desktopRedirect,
      );
      if (!mounted || !_sameSession(revision)) return;
      setState(
        () => _driveStatus = result.ok
            ? _DriveStatus.connected
            : _DriveStatus.error,
      );
      if (result.ok) {
        messenger.showSnackBar(SnackBar(content: Text(result.message)));
        DriveSyncSignal.requestSync();
      } else {
        showAppErrorDialog(context, message: result.message);
      }
      if (!result.ok) await _restoreDriveStatus();
    } catch (_) {
      if (!mounted || !_sameSession(revision)) return;
      setState(() => _driveStatus = _DriveStatus.error);
      showAppErrorDialog(
        context,
        message:
            'No se pudo conectar con Google Drive. Inténtalo nuevamente más tarde.',
      );
      await _restoreDriveStatus();
    }
  }

  /// Flujo web: abre Google en pestaña externa y pide pegar el ?code=
  /// de la URL de retorno (nada escucha localhost en el navegador).
  /// Retorna null si el usuario cancela.
  Future<String?> _askWebAuthCode(
    ScaffoldMessengerState messenger,
    String declaredEmail,
  ) async {
    final codeController = TextEditingController();
    try {
      await GoogleDriveService().openWebAuthUrl(loginHint: declaredEmail);
    } catch (_) {
      // Si ni siquiera abre el navegador, igual se ofrece el pegado manual.
    }
    if (!mounted) return null;
    final pasted = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('PEGA EL CÓDIGO DE GOOGLE'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Autoriza en la pestaña de Google. Cuando te redirija a una '
              'dirección que no carga (localhost:8081), copia ESA dirección '
              'completa (o solo el parámetro code=) y pégala aquí.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: codeController,
              decoration: const InputDecoration(
                labelText: 'URL O CÓDIGO',
                hintText: 'http://localhost:8081/...?code=4/0A...',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('CANCELAR'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(codeController.text.trim()),
            child: const Text('CONECTAR'),
          ),
        ],
      ),
    );
    // Acepta la URL completa, la query o el código crudo (y lo decodifica).
    final code = GoogleDriveService.extractOAuthCode(pasted ?? '');
    return code.isEmpty ? null : code;
  }

  Future<void> _handleDisconnectDrive() async {
    if (_driveStatus == _DriveStatus.connecting ||
        _driveStatus == _DriveStatus.disconnecting) {
      return;
    }
    final revision = SessionManager.revision.value;
    final messenger = ScaffoldMessenger.of(context);
    final choice = await showNeobrutalistDialog<String>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'Desconectar Google Drive',
        // Más ancho que un formulario: las tres acciones llevan texto largo.
        maxWidth: 620,
        // Sin «CANCELAR»: la «x» de la esquina sale del procedimiento.
        onClose: () => Navigator.pop(context),
        content: const Text(
          'Puedes guardar una copia local de tus apuntes y adjuntos antes de desconectar. '
          'Esa copia se conservará en este dispositivo y se sincronizará al conectar Drive nuevamente.',
        ),
        actions: [
          SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                NeobrutalistButton(
                  label: 'GUARDAR COPIA LOCAL Y DESCONECTAR',
                  variant: NeobrutalistButtonVariant.accent,
                  expand: true,
                  onPressed: () => Navigator.pop(context, 'backup'),
                ),
                const SizedBox(height: AppDimens.spaceSm),
                NeobrutalistButton(
                  label: 'DESCONECTAR',
                  variant: NeobrutalistButtonVariant.secondary,
                  expand: true,
                  onPressed: () => Navigator.pop(context, 'disconnect'),
                ),
                // Separación extra: la acción irreversible no debe quedar
                // pegada a la desconexión normal.
                const SizedBox(height: AppDimens.spaceMd),
                NeobrutalistButton(
                  label: 'BORRAR TODOS LOS APUNTES',
                  variant: NeobrutalistButtonVariant.danger,
                  expand: true,
                  onPressed: () => Navigator.pop(context, 'delete_all'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'delete_all') {
      final confirmedDelete = await showNeobrutalistDialog<bool>(
        context: context,
        dialog: NeobrutalistDialog(
          title: '¿Estás seguro?',
          content: const Text(
            'Esto también eliminará los apuntes de los grupos en los que los hayas compartido.',
          ),
          actions: [
            NeobrutalistButton(
              label: 'CANCELAR',
              variant: NeobrutalistButtonVariant.secondary,
              onPressed: () => Navigator.pop(context, false),
            ),
            NeobrutalistButton(
              label: 'ACEPTAR',
              variant: NeobrutalistButtonVariant.danger,
              onPressed: () => Navigator.pop(context, true),
            ),
          ],
        ),
      );
      if (confirmedDelete != true) return;
    }
    setState(() => _driveStatus = _DriveStatus.disconnecting);
    if (choice == 'delete_all') {
      try {
        await _deleteAllNotesBeforeDisconnect(revision);
      } catch (e) {
        if (!mounted || !_sameSession(revision)) return;
        setState(() => _driveStatus = _DriveStatus.connected);
        showAppErrorDialog(
          context,
          message:
              'No se desconectó Drive: no se pudieron borrar todos los apuntes ($e).',
        );
        return;
      }
    }
    _DriveLocalBackupSummary? backupSummary;
    if (choice == 'backup') {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Guardando los apuntes en este dispositivo…'),
          duration: Duration(minutes: 1),
        ),
      );
      try {
        backupSummary = await _backupDriveNotesLocally(revision);
        DriveSyncSignal.requestLocalRefresh();
        messenger.hideCurrentSnackBar();
      } catch (e) {
        messenger.hideCurrentSnackBar();
        if (!mounted || !_sameSession(revision)) return;
        setState(() => _driveStatus = _DriveStatus.connected);
        final message = e is OfflineAttachmentQuotaException
            ? 'No se desconectó Drive: ${e.toString()}'
            : 'No se desconectó Drive: no se pudo completar la copia local ($e).';
        showAppErrorDialog(context, message: message);
        return;
      }
    }
    var confirmed = false;
    try {
      final token = SessionManager.token;
      if (token != null && token.isNotEmpty) {
        final result = await GoogleDriveService().disconnectDrive(
          backendBaseUrl: authApiBaseUrl,
          appAccessToken: token,
        );
        confirmed = result.confirmed;
      }
    } catch (_) {
      // Se relee el estado remoto abajo; el fallo no confirma desconexión.
    }
    if (!mounted || !_sameSession(revision)) return;
    if (!confirmed && !(choice == 'backup' && backupSummary != null)) {
      showAppErrorDialog(
        context,
        message: 'No se pudo confirmar la desconexión de Drive.',
      );
    } else {
      final backup = backupSummary;
      final backupDetail = backup == null
          ? ''
          : 'Copia local guardada: ${backup.noteCount} apuntes y '
                '${backup.attachmentCount} adjuntos.';
      final message = confirmed
          ? (choice == 'delete_all'
                ? 'Todos los apuntes fueron borrados y Drive desconectado.'
                : backupDetail.isNotEmpty
                ? '$backupDetail Drive desconectado.'
                : 'Drive desconectado.')
          : '$backupDetail No se confirmó la desconexión de Drive.';
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
    // Relee el estado del backend incluso si falló la petición. Un error de
    // red no se presenta como desconexión de la autorización remota.
    await _restoreDriveStatus();
  }

  Future<void> _deleteAllNotesBeforeDisconnect(int sessionRevision) async {
    final ownerId = SessionManager.currentUserId;
    if (ownerId == null ||
        ownerId.isEmpty ||
        (SessionManager.token ?? '').isEmpty) {
      throw StateError('No hay una sesión de usuario activa.');
    }
    final db = await AppDatabaseManager.instance.acquire();
    final repo = LocalNotesRepository(db);
    try {
      var cursor = '';
      var pages = 0;
      final remoteIds = <String>{};
      do {
        if (SessionManager.revision.value != sessionRevision) {
          throw StateError('La sesión cambió.');
        }
        final query = cursor.isEmpty
            ? 'limit=100'
            : 'limit=100&cursor=${Uri.encodeQueryComponent(cursor)}';
        final response = await AuthedHttp.run(
          () => http
              .get(
                Uri.parse('$notesApiBaseUrl/notes/me?$query'),
                headers: {'Authorization': 'Bearer ${SessionManager.token}'},
              )
              .timeout(const Duration(seconds: 20)),
        );
        if (response.statusCode != 200) {
          throw StateError(
            'No se pudieron listar los apuntes (${response.statusCode}).',
          );
        }
        final body =
            jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        for (final item in (body['notes'] as List? ?? const [])) {
          if (item is Map && item['id'] != null) {
            remoteIds.add(item['id'].toString());
          }
        }
        cursor = body['next_cursor']?.toString() ?? '';
        pages++;
        if (pages > 100) {
          throw StateError('La paginación de apuntes no terminó.');
        }
      } while (cursor.isNotEmpty);

      // El backend elimina shares, permisos administrados y archivos Drive.
      for (final id in remoteIds) {
        if (SessionManager.revision.value != sessionRevision) {
          throw StateError('La sesión cambió.');
        }
        final response = await AuthedHttp.run(
          () => http
              .delete(
                Uri.parse('$notesApiBaseUrl/notes/$id'),
                headers: {'Authorization': 'Bearer ${SessionManager.token}'},
              )
              .timeout(const Duration(seconds: 30)),
        );
        if (response.statusCode != 200 &&
            response.statusCode != 204 &&
            response.statusCode != 404 &&
            response.statusCode != 410) {
          throw StateError(
            'No se pudo borrar el apunte $id (${response.statusCode}).',
          );
        }
        await repo.deleteNote(id);
      }
      final localNotes = await repo.getAllNotes(ownerId: ownerId);
      for (final note in localNotes) {
        await repo.deleteNote(note.id);
      }
      await (db.delete(
        db.noteTombstones,
      )..where((t) => t.ownerUserId.equals(ownerId))).go();
    } finally {
      AppDatabaseManager.instance.release();
    }
  }

  Future<_DriveLocalBackupSummary> _backupDriveNotesLocally(
    int sessionRevision,
  ) async {
    final token = SessionManager.token;
    final ownerId = SessionManager.currentUserId;
    if (token == null || token.isEmpty || ownerId == null || ownerId.isEmpty) {
      throw StateError('No hay una sesión de usuario activa.');
    }
    // Un apunte recién creado puede seguir subiendo sus adjuntos: esperar evita
    // guardar una copia sin el archivo que todavía no llegó al backend.
    await DriveSyncSignal.waitForPending(ownerId);
    if (SessionManager.revision.value != sessionRevision) {
      throw StateError('La sesión cambió.');
    }
    final db = await AppDatabaseManager.instance.acquire();
    final repo = LocalNotesRepository(db);
    try {
      final cachedNotes = await repo.getAllNotes(ownerId: ownerId);
      final cachedById = {for (final n in cachedNotes) n.id: n};
      final backedUpIds = <String>{};
      final manifestNotes = <Map<String, dynamic>>[];
      var attachmentCount = 0;
      var cursor = '';
      var pages = 0;
      do {
        if (SessionManager.revision.value != sessionRevision) {
          throw StateError('La sesión cambió.');
        }
        final query = cursor.isEmpty
            ? 'limit=100'
            : 'limit=100&cursor=${Uri.encodeQueryComponent(cursor)}';
        final response = await AuthedHttp.run(
          () => http
              .get(
                Uri.parse('$notesApiBaseUrl/notes/me?$query'),
                headers: {'Authorization': 'Bearer ${SessionManager.token}'},
              )
              .timeout(const Duration(seconds: 20)),
        );
        if (response.statusCode != 200) {
          throw StateError(
            'No se pudieron listar los apuntes (${response.statusCode}).',
          );
        }
        final body =
            jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        final notes = (body['notes'] as List? ?? const []).whereType<Map>().map(
          (e) => Map<String, dynamic>.from(e),
        );
        for (final summary in notes) {
          if (summary['is_own'] == false) continue;
          final id = summary['id']?.toString() ?? '';
          if (id.isEmpty) continue;
          final detailResponse = await AuthedHttp.run(
            () => http
                .get(
                  Uri.parse('$notesApiBaseUrl/notes/$id'),
                  headers: {'Authorization': 'Bearer ${SessionManager.token}'},
                )
                .timeout(const Duration(seconds: 20)),
          );
          if (detailResponse.statusCode != 200) {
            if (detailResponse.statusCode != 404 &&
                detailResponse.statusCode != 403) {
              throw StateError(
                'No se pudo leer el apunte $id (${detailResponse.statusCode}).',
              );
            }
            // Si Drive ya no sirve este archivo (cuenta cambiada o archivo
            // inaccesible), rescata la copia local y también la deja como
            // snapshot legible en disco.
            var cached = cachedById[id];
            if (cached == null) {
              final title = (summary['title']?.toString() ?? '').trim();
              final candidates = cachedNotes
                  .where(
                    (n) =>
                        n.title.trim() == title &&
                        !RegExp(
                          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
                        ).hasMatch(n.id),
                  )
                  .toList();
              if (candidates.length == 1) cached = candidates.single;
            }
            if (cached == null || cached.content.isEmpty) {
              throw StateError(
                'No se pudo leer el apunte $id (${detailResponse.statusCode}) y no hay copia local recuperable.',
              );
            }
            if (cached.id != id) {
              final promoted = await repo.promoteTempNote(
                cached.id,
                id,
                version: (summary['version'] as num?)?.toInt(),
              );
              cached = promoted ?? await repo.getNoteById(id);
              if (cached == null) {
                throw StateError(
                  'No se pudo asociar la copia local al apunte $id.',
                );
              }
            }
            final title = summary['title'] as String? ?? cached.title;
            final visibility =
                summary['visibility'] as String? ?? cached.visibility;
            final version =
                (summary['version'] as num?)?.toInt() ?? cached.version;
            await repo.upsertNote(
              LocalNote(
                id: id,
                version: version,
                title: title,
                content: cached.content,
                visibility: visibility,
                updatedAt: DateTime.now(),
                ownerUserId: ownerId,
                needsSync: true,
              ),
            );
            final manifestAttachments = <Map<String, dynamic>>[];
            for (final row in await repo.localAttachmentsForNote(
              noteId: id,
              ownerId: ownerId,
            )) {
              final attachmentId = attachmentIdFromUrl(row.placeholder);
              final path = await repo.snapshotStore.writeAttachment(
                ownerId: ownerId,
                attachmentId: attachmentId.isEmpty
                    ? row.placeholder
                    : attachmentId,
                fileName: row.fileName,
                mime: row.mime,
                bytes: row.bytes,
              );
              attachmentCount++;
              manifestAttachments.add({
                'attachment_id': attachmentId.isEmpty ? null : attachmentId,
                'placeholder': row.placeholder,
                'file_name': row.fileName,
                'mime': row.mime,
                'file': path,
              });
            }
            final noteFile = await repo.writeSnapshotNote(
              ownerId: ownerId,
              noteId: id,
              content: cached.content,
            );
            manifestNotes.add({
              'id': id,
              'title': title,
              'visibility': visibility,
              'version': version,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
              'file': noteFile,
              'remote': true,
              'attachments': manifestAttachments,
            });
            backedUpIds.add(id);
            continue;
          }
          final detail =
              jsonDecode(utf8.decode(detailResponse.bodyBytes))
                  as Map<String, dynamic>;
          final content = detail['content'] as String?;
          if (content == null) {
            throw StateError('El apunte $id no entregó contenido.');
          }
          final title = detail['title'] as String? ?? 'Sin título';
          final visibility = detail['visibility'] as String? ?? 'private';
          final version = (detail['version'] as num?)?.toInt();
          final updatedAt =
              DateTime.tryParse(detail['updated_at']?.toString() ?? '') ??
              DateTime.now();

          final attachmentsById = <String, Map<String, dynamic>>{};
          for (final raw in (detail['attachments'] as List? ?? const [])) {
            if (raw is! Map) continue;
            final a = Map<String, dynamic>.from(raw);
            final attachmentId =
                (a['id'] ?? a['attachment_id'])?.toString() ?? '';
            if (attachmentId.isEmpty) continue;
            attachmentsById[attachmentId] = a;
          }

          final referencedIds = attachmentIdsInMarkdown(content);
          final downloadedIds = <String>{};
          final manifestAttachments = <Map<String, dynamic>>[];
          for (final entry in attachmentsById.entries) {
            final attachmentId = entry.key;
            final a = entry.value;
            final fileName = a['file_name']?.toString() ?? 'adjunto';
            final mime =
                a['file_type']?.toString() ?? 'application/octet-stream';
            var bytes = Uint8List(0);
            final bytesResponse = await AuthedHttp.run(
              () => http
                  .get(
                    Uri.parse(
                      '$notesApiBaseUrl/notes/$id/attachments/$attachmentId/content',
                    ),
                    headers: {
                      'Authorization': 'Bearer ${SessionManager.token}',
                    },
                  )
                  .timeout(const Duration(seconds: 30)),
            );
            if (bytesResponse.statusCode == 200) {
              bytes = Uint8List.fromList(bytesResponse.bodyBytes);
            } else {
              final local = await repo.cachedAttachment(
                noteId: id,
                attachmentId: attachmentId,
                ownerId: ownerId,
              );
              if (local == null || local.bytes.isEmpty) {
                throw StateError(
                  'No se pudo descargar el adjunto $attachmentId '
                  '(${bytesResponse.statusCode}) y no hay copia local.',
                );
              }
              bytes = local.bytes;
            }
            final path = await repo.saveCachedRemoteAttachment(
              noteId: id,
              attachmentId: attachmentId,
              ownerId: ownerId,
              fileName: fileName,
              mime: mime,
              bytes: bytes,
            );
            downloadedIds.add(attachmentId);
            attachmentCount++;
            manifestAttachments.add({
              'attachment_id': attachmentId,
              'file_name': fileName,
              'mime': mime,
              'file': path,
              'referenced': referencedIds.contains(attachmentId.toLowerCase()),
              if (a['external_file_id'] != null)
                'external_file_id': a['external_file_id'],
              if (a['file_url'] != null) 'file_url': a['file_url'],
            });
          }

          final missing = referencedIds.difference({
            for (final id in downloadedIds) id.toLowerCase(),
          });
          if (missing.isNotEmpty) {
            throw StateError(
              'El apunte $id referencia adjuntos que no llegaron desde Drive: '
              '${missing.join(', ')}.',
            );
          }

          // El .md es la fuente del contenido; el mapa UUID→archivo se
          // reconstruye desde las filas guardadas y el manifest.
          await repo.deleteCachedAttachmentsExcept(
            noteId: id,
            ownerId: ownerId,
            keepAttachmentIds: downloadedIds,
          );
          await repo.upsertNote(
            LocalNote(
              id: id,
              version: version,
              title: title,
              content: content,
              visibility: visibility,
              updatedAt: updatedAt,
              ownerUserId: ownerId,
              needsSync: true,
            ),
          );
          final noteFile = await repo.writeSnapshotNote(
            ownerId: ownerId,
            noteId: id,
            content: content,
          );
          manifestNotes.add({
            'id': id,
            'title': title,
            'visibility': visibility,
            'version': version,
            'updated_at': updatedAt.toUtc().toIso8601String(),
            'file': noteFile,
            'remote': true,
            'attachments': manifestAttachments,
          });
          backedUpIds.add(id);
        }
        cursor = body['next_cursor']?.toString() ?? '';
        pages++;
        if (pages > 100) {
          throw StateError('La paginación de apuntes no terminó.');
        }
      } while (cursor.isNotEmpty);

      // Las notas temporales que nunca llegaron al backend ya están guardadas
      // en Drift. También se escriben en el snapshot para no perderlas.
      for (final cached in cachedNotes) {
        if (backedUpIds.contains(cached.id)) continue;
        await repo.upsertNote(cached.copyWith(needsSync: true));
        backedUpIds.add(cached.id);
        final manifestAttachments = <Map<String, dynamic>>[];
        for (final row in await repo.localAttachmentsForNote(
          noteId: cached.id,
          ownerId: ownerId,
        )) {
          final attachmentId = attachmentIdFromUrl(row.placeholder);
          final path = await repo.snapshotStore.writeAttachment(
            ownerId: ownerId,
            attachmentId: attachmentId.isEmpty ? row.placeholder : attachmentId,
            fileName: row.fileName,
            mime: row.mime,
            bytes: row.bytes,
          );
          attachmentCount++;
          manifestAttachments.add({
            'attachment_id': attachmentId.isEmpty ? null : attachmentId,
            'placeholder': row.placeholder,
            'file_name': row.fileName,
            'mime': row.mime,
            'file': path,
          });
        }
        final noteFile = await repo.writeSnapshotNote(
          ownerId: ownerId,
          noteId: cached.id,
          content: cached.content,
        );
        manifestNotes.add({
          'id': cached.id,
          'title': cached.title,
          'visibility': cached.visibility,
          'version': cached.version,
          'updated_at': cached.updatedAt.toUtc().toIso8601String(),
          'file': noteFile,
          'remote': false,
          'attachments': manifestAttachments,
        });
      }

      // Verifica en Drift que todas las notas procesadas quedaron realmente
      // persistidas antes de permitir que se desconecte Drive.
      final localNotes = await repo.getAllNotes(ownerId: ownerId);
      final localById = {for (final note in localNotes) note.id: note};
      for (final id in backedUpIds) {
        if (!localById.containsKey(id)) {
          throw StateError('La copia local del apunte $id no se persistió.');
        }
      }

      await repo.writeSnapshotManifest(
        ownerId: ownerId,
        manifest: {
          'version': 1,
          'owner_user_id': ownerId,
          'generated_at': DateTime.now().toUtc().toIso8601String(),
          'notes': manifestNotes,
        },
      );

      return _DriveLocalBackupSummary(
        noteCount: localNotes.length,
        attachmentCount: attachmentCount,
      );
    } finally {
      AppDatabaseManager.instance.release();
    }
  }

  /// «Compartir perfil»: copia SOLO el código público del perfil (nunca un
  /// enlace, el identificador interno ni otro dato personal). La otra persona
  /// lo escribe o pega en «Buscar perfil».
  Future<void> _handleShareProfile() async {
    final code = normalizePublicId(_profile?.publicId ?? '');
    if (code == null) {
      showAppErrorDialog(
        context,
        message:
            'No se pudo obtener el código de tu perfil. Vuelve a iniciar sesión.',
      );
      return;
    }

    try {
      await Clipboard.setData(ClipboardData(text: code));
    } catch (_) {
      if (!mounted) return;
      showAppErrorDialog(
        context,
        message: 'No se pudo copiar el código. Inténtalo nuevamente.',
      );
      return;
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Código del perfil copiado: $code'),
        backgroundColor: AppColors.border,
      ),
    );
  }

  Future<void> _handleLogout() async {
    final refreshToken = SessionManager.refreshToken;
    await SessionManager.clear();
    final auth = AuthService();
    unawaited(auth.logout(refreshToken).whenComplete(auth.dispose));
    if (!mounted) return;
    replaceStackWithLogin(Navigator.of(context));
  }

  AccountDeletionService get _deletionService =>
      widget._accountDeletionOverride ??
      (_ownedDeletionService ??= AccountDeletionService());

  /// 3_2_16: DELETE /auth/account con confirmación escrita. La sesión y los
  /// datos locales solo se limpian cuando Identity confirma (ver diálogo).
  Future<void> _handleDeleteAccount() async {
    if (_deletionDialogOpen) return;
    _deletionDialogOpen = true;
    final messenger = ScaffoldMessenger.of(context);
    final email = _profile?.email ?? SessionManager.user?['email'] as String?;
    final AccountDeletionExit exit;
    try {
      exit = await showAccountDeletionDialog(
        context,
        service: _deletionService,
        email: email,
      );
    } finally {
      _deletionDialogOpen = false;
    }
    if (!mounted) return;
    final String message;
    switch (exit) {
      case AccountDeletionExit.cancelled:
        return;
      case AccountDeletionExit.sessionExpired:
        await _handleLogout();
        return;
      case AccountDeletionExit.deleted:
        message = 'Tu cuenta fue eliminada.';
      case AccountDeletionExit.accountNotFound:
        message =
            'La cuenta ya no existe en el servidor. Se cerró la sesión en '
            'este dispositivo.';
      case AccountDeletionExit.pendingSignedOut:
        message =
            'La eliminación de tu cuenta sigue en curso en el servidor. Se '
            'cerró la sesión en este dispositivo.';
    }
    if (!mounted) return;
    // Idempotente: si la sesión expiró a la vez, el manejador global pudo
    // abrir ya el login.
    replaceStackWithLogin(Navigator.of(context));
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  // ---------------------------------------------------------------------
  // BUILD
  // ---------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final isDesktop = context.isDesktop;

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: _hasError
            ? _buildErrorState()
            : SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.symmetric(
                  horizontal: isDesktop ? AppDimens.spaceXl : AppDimens.spaceLg,
                  vertical: AppDimens.spaceXl,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: isDesktop ? AppDimens.contentMaxWidth : 640,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildHeader(isDesktop),
                        const SizedBox(height: AppDimens.spaceLg),
                        if (_isLoading)
                          _buildLoadingCard()
                        else if (_isEditing)
                          _buildEditMode(isDesktop)
                        else
                          ..._buildViewMode(isDesktop),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // ENCABEZADO
  // ---------------------------------------------------------------------
  Widget _buildHeader(bool isDesktop) {
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'MI PERFIL',
          style: TextStyle(
            color: AppColors.title,
            fontWeight: FontWeight.w900,
            fontSize: isDesktop ? 28 : 24,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Tu identidad académica dentro de Sigma Academy',
          style: TextStyle(
            color: AppColors.muted,
            fontWeight: FontWeight.w700,
            fontSize: 12.5,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );

    if (_isEditing) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: titleBlock),
          const SizedBox(width: AppDimens.spaceMd),
          const NeobrutalistBadge(
            label: 'Modo edición',
            tone: NeobrutalistTone.accent,
            icon: Icons.edit_rounded,
          ),
        ],
      );
    }

    final shareButton = NeobrutalistIconButton(
      key: const ValueKey('profile-share-link'),
      icon: Icons.share_rounded,
      tooltip: 'Compartir perfil',
      onPressed: _handleShareProfile,
    );

    // Salida rápida para tests: un tap, sin diálogos ni scroll.
    final quickLogoutButton = NeobrutalistIconButton(
      icon: Icons.logout_rounded,
      tooltip: 'Cerrar sesión',
      onPressed: _handleLogout,
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: titleBlock),
        const SizedBox(width: AppDimens.spaceSm),
        shareButton,
        const SizedBox(width: AppDimens.spaceSm),
        quickLogoutButton,
      ],
    );
  }

  // ---------------------------------------------------------------------
  // MODO VISTA: tarjetas neobrutalistas (avatar, datos, Google Drive)
  // ---------------------------------------------------------------------
  List<Widget> _buildViewMode(bool isDesktop) {
    if (_profile == null) return const [SizedBox.shrink()];
    return [
      _buildIdentityCard(isDesktop),
      const SizedBox(height: AppDimens.spaceLg),
      _buildPersonalDataCard(isDesktop),
      const SizedBox(height: AppDimens.spaceLg),
      KeyedSubtree(key: _driveCardKey, child: _buildDriveCard(isDesktop)),
      const SizedBox(height: AppDimens.spaceLg),
      _ProfileCard(
        title: 'Recordatorios de evaluaciones',
        child: EvaluationReminderSettings(api: widget.academicApi),
      ),
      const SizedBox(height: AppDimens.spaceXl),
      _buildAccountCard(isDesktop),
    ];
  }

  /// Zona de peligro al final del perfil, separada de las acciones comunes.
  Widget _buildAccountCard(bool isDesktop) {
    final deleteButton = NeobrutalistButton(
      key: const ValueKey('profile-delete-account'),
      label: 'ELIMINAR CUENTA',
      icon: Icons.delete_forever_rounded,
      variant: NeobrutalistButtonVariant.danger,
      borderWidth: AppDimens.borderWidthThick,
      expand: !isDesktop,
      semanticLabel: 'Eliminar cuenta de forma permanente',
      onPressed: _isSaving ? null : _handleDeleteAccount,
    );
    return _ProfileCard(
      title: 'Cuenta',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Align(
            alignment: Alignment.centerLeft,
            child: NeobrutalistBadge(
              label: 'Zona de peligro',
              tone: NeobrutalistTone.danger,
              icon: Icons.warning_amber_rounded,
            ),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          Text(
            'Eliminar tu cuenta borra tu perfil, tus sesiones y tu '
            'participación en grupos. Es permanente.',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.mutedStrong,
              height: 1.4,
            ),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          isDesktop
              ? Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(width: 240, child: deleteButton),
                )
              : deleteButton,
        ],
      ),
    );
  }

  Widget _buildIdentityCard(bool isDesktop) {
    final p = _profile!;
    final name = p.displayName.trim().isEmpty
        ? 'Sin nombre'
        : p.displayName.trim();
    final isPublic = p.visibility == 'public';
    final description = (p.description == null || p.description!.trim().isEmpty)
        ? 'Sin descripción. Agrega una presentación desde Editar perfil.'
        : p.description!.trim();

    final identityText = Column(
      crossAxisAlignment: isDesktop
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        Text(
          name,
          textAlign: isDesktop ? TextAlign.start : TextAlign.center,
          style: TextStyle(
            fontSize: isDesktop ? 22 : 18,
            fontWeight: FontWeight.w900,
            color: AppColors.text,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        NeobrutalistBadge(
          label: isPublic ? 'Perfil público' : 'Perfil privado',
          tone: isPublic ? NeobrutalistTone.info : NeobrutalistTone.pending,
          icon: isPublic
              ? Icons.visibility_rounded
              : Icons.visibility_off_rounded,
        ),
        const SizedBox(height: AppDimens.spaceMd),
        Text(
          description,
          textAlign: isDesktop ? TextAlign.start : TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: AppColors.mutedStrong,
            height: 1.4,
          ),
        ),
      ],
    );

    final avatar = _Avatar(
      key: const ValueKey('profile-avatar'),
      name: name,
      photoUrl: _photoPreviewUrl,
      size: isDesktop ? 112 : 88,
      onEdit: _canEdit ? () => _pickAndCropPhoto(saveImmediately: true) : null,
    );

    return _ProfileCard(
      title: 'Avatar e identidad',
      child: isDesktop
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                avatar,
                const SizedBox(width: AppDimens.spaceXl),
                Expanded(child: identityText),
              ],
            )
          : Column(
              children: [
                avatar,
                const SizedBox(height: AppDimens.spaceLg),
                identityText,
              ],
            ),
    );
  }

  Widget _buildPersonalDataCard(bool isDesktop) {
    final p = _profile!;
    final institution = (p.institution == null || p.institution!.trim().isEmpty)
        ? 'No informada'
        : p.institution!.trim();
    final career = (p.career == null || p.career!.trim().isEmpty)
        ? 'No informada'
        : p.career!.trim();
    final phone = (p.phone == null || p.phone!.trim().isEmpty)
        ? 'No informado'
        : p.phone!.trim();

    final editButton = NeobrutalistButton(
      label: 'EDITAR PERFIL',
      icon: Icons.edit_rounded,
      variant: NeobrutalistButtonVariant.accent,
      expand: !isDesktop,
      onPressed: _canEdit ? _startEditing : null,
    );

    return _ProfileCard(
      title: 'Datos personales',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SummaryRow(
            icon: Icons.apartment_rounded,
            label: 'INSTITUCIÓN',
            value: institution,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          _SummaryRow(
            icon: Icons.school_rounded,
            label: 'CARRERA',
            value: career,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          _SummaryRow(
            icon: Icons.phone_rounded,
            label: 'TELÉFONO',
            value: phone,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          _SummaryRow(
            icon: Icons.email_rounded,
            label: 'CORREO',
            value: (p.email == null || p.email!.trim().isEmpty)
                ? 'No informado'
                : p.email!.trim(),
          ),
          const SizedBox(height: AppDimens.spaceLg),
          Divider(
            color: AppColors.border,
            thickness: AppDimens.borderWidth,
            height: 1,
          ),
          const SizedBox(height: AppDimens.spaceMd),
          isDesktop
              ? Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(width: 220, child: editButton),
                )
              : editButton,
        ],
      ),
    );
  }

  Widget _buildDriveCard(bool isDesktop) {
    final connecting = _driveStatus == _DriveStatus.connecting;
    final connected = _driveStatus == _DriveStatus.connected;
    final disconnecting = _driveStatus == _DriveStatus.disconnecting;
    final busy =
        connecting || disconnecting || _driveStatus == _DriveStatus.checking;

    final connectButton = NeobrutalistButton(
      label: connecting ? 'CONECTANDO...' : 'CONECTAR DRIVE',
      icon: Icons.add_link_rounded,
      // CTA primaria de la tarjeta: amarillo resaltador, borde de acción.
      variant: NeobrutalistButtonVariant.accent,
      borderWidth: AppDimens.borderWidthAction,
      expand: !isDesktop,
      onPressed: busy ? null : _handleConnectDrive,
    );
    final disconnectButton = NeobrutalistButton(
      label: disconnecting ? 'DESCONECTANDO...' : 'DESCONECTAR',
      icon: Icons.link_off_rounded,
      variant: NeobrutalistButtonVariant.secondary,
      expand: !isDesktop,
      onPressed: busy ? null : _handleDisconnectDrive,
    );

    final Widget driveActions;
    if (!connected) {
      driveActions = isDesktop
          ? Align(
              alignment: Alignment.centerRight,
              child: SizedBox(width: 240, child: connectButton),
            )
          : connectButton;
    } else if (isDesktop) {
      driveActions = Align(
        alignment: Alignment.centerRight,
        child: SizedBox(width: 180, child: disconnectButton),
      );
    } else {
      driveActions = disconnectButton;
    }

    return _ProfileCard(
      title: 'Google Drive',
      trailing: _buildDriveBadge(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.accentYellow,
                  border: Border.all(
                    color: AppColors.outline,
                    width: AppDimens.borderWidth,
                  ),
                  borderRadius: BorderRadius.circular(AppDimens.radius),
                  boxShadow: AppShadows.badge,
                ),
                child: Icon(
                  Icons.cloud_rounded,
                  size: 22,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(width: AppDimens.spaceMd),
              Expanded(
                child: Text(
                  'Delega el respaldo de tus apuntes y archivos: la vinculación se autoriza por OAuth '
                  'y el backend guarda el acceso para sincronizar tu Drive.',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.mutedStrong,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceLg),
          if (!connected) ...[
            const AppFieldLabel('TU CORREO DE GOOGLE'),
            const SizedBox(height: AppDimens.spaceSm),
            // Caja neobrutalista: mismo decorado que el resto de inputs.
            DecoratedBox(
              decoration: BoxDecoration(boxShadow: AppShadows.badge),
              child: TextField(
                controller: _googleEmailController,
                keyboardType: TextInputType.emailAddress,
                enabled: !busy,
                decoration: appInputDecoration('tucorreo@gmail.com'),
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                  color: AppColors.text,
                ),
              ),
            ),
            const SizedBox(height: AppDimens.spaceSm),
            Text(
              'Se usa para abrir tu cuenta y verificar la conexión. Nunca se comparte.',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.mutedStrong,
              ),
            ),
            const SizedBox(height: AppDimens.spaceLg),
          ],
          driveActions,
        ],
      ),
    );
  }

  Widget _buildDriveBadge() {
    switch (_driveStatus) {
      case _DriveStatus.checking:
        return const NeobrutalistBadge(
          label: 'Consultando',
          tone: NeobrutalistTone.pending,
          icon: Icons.sync_rounded,
        );
      case _DriveStatus.connecting:
        return const NeobrutalistBadge(
          label: 'Conectando',
          tone: NeobrutalistTone.accent,
          icon: Icons.sync_rounded,
        );
      case _DriveStatus.disconnecting:
        return const NeobrutalistBadge(
          label: 'Desconectando',
          tone: NeobrutalistTone.pending,
          icon: Icons.sync_disabled_rounded,
        );
      case _DriveStatus.connected:
        return const NeobrutalistBadge(
          label: 'Conectado',
          tone: NeobrutalistTone.success,
          icon: Icons.check_circle_rounded,
        );
      case _DriveStatus.error:
        return const NeobrutalistBadge(
          label: 'Error',
          tone: NeobrutalistTone.danger,
          icon: Icons.error_rounded,
        );
      case _DriveStatus.idle:
        return const NeobrutalistBadge(
          label: 'Sin conectar',
          tone: NeobrutalistTone.pending,
          icon: Icons.cloud_off_rounded,
        );
    }
  }

  // ---------------------------------------------------------------------
  // MODO EDICIÓN IN-PLACE: Form + barra GUARDAR CAMBIOS / CANCELAR
  // ---------------------------------------------------------------------
  Widget _buildEditMode(bool isDesktop) {
    final formCard = _ProfileCard(
      title: 'Editar perfil',
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildEditPhotoSection(isDesktop),
            const SizedBox(height: AppDimens.spaceLg),
            _ProfileTextField(
              label: 'NOMBRE COMPLETO',
              controller: _nameController,
              hint: 'Ej. Miguel Fernández',
              prefixIcon: Icons.person_rounded,
              textInputAction: TextInputAction.next,
              maxLength: 100,
              validator: (value) {
                final v = value?.trim() ?? '';
                if (v.isEmpty) return 'El nombre no puede estar vacío';
                if (v.length > 100) return 'Máximo 100 caracteres';
                return null;
              },
            ),
            const SizedBox(height: AppDimens.spaceLg),
            const AppFieldLabel('INSTITUCIÓN'),
            const SizedBox(height: AppDimens.spaceSm),
            UniversityCombobox(
              controller: _institutionController,
              elevated: true,
            ),
            const SizedBox(height: AppDimens.spaceLg),
            const AppFieldLabel('CARRERA'),
            const SizedBox(height: AppDimens.spaceSm),
            CareerCombobox(
              controller: _careerController,
              elevated: true,
              inputKey: const ValueKey('profile-career-input'),
              suggestionsKey: const ValueKey('profile-career-suggestions'),
            ),
            const SizedBox(height: AppDimens.spaceLg),
            _ProfileTextField(
              label: 'TELÉFONO',
              controller: _phoneController,
              hint: 'Ej. +56 9 1234 5678',
              prefixIcon: Icons.phone_rounded,
              keyboardType: TextInputType.phone,
              textInputAction: TextInputAction.next,
              maxLength: 30,
              validator: (value) {
                if ((value?.trim().length ?? 0) > 30) {
                  return 'Máximo 30 caracteres';
                }
                return null;
              },
            ),
            const SizedBox(height: AppDimens.spaceLg),
            _ProfileTextField(
              label: 'DESCRIPCIÓN',
              controller: _descriptionController,
              hint: 'Cuéntanos sobre ti...',
              maxLines: 3,
              maxLength: 500,
              textInputAction: TextInputAction.newline,
            ),
            const SizedBox(height: AppDimens.spaceLg),
            const AppFieldLabel('VISIBILIDAD DEL PERFIL'),
            const SizedBox(height: AppDimens.spaceSm),
            _VisibilitySelector(
              value: _draftVisibility,
              onChanged: _isSaving
                  ? (_) {}
                  : (v) => setState(() => _draftVisibility = v),
            ),
          ],
        ),
      ),
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (!_isSaving) _handleSave();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (!_isSaving) _cancelEditing();
        },
      },
      child: Focus(
        autofocus: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            formCard,
            const SizedBox(height: AppDimens.spaceLg),
            _buildEditActionBar(isDesktop),
          ],
        ),
      ),
    );
  }

  Widget _buildEditPhotoSection(bool isDesktop) {
    final p = _profile!;
    final name = p.displayName.trim().isEmpty
        ? 'Sin nombre'
        : p.displayName.trim();
    final hasPhoto = _photoPreviewUrl.trim().isNotEmpty;
    final actions = Column(
      crossAxisAlignment: isDesktop
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        const AppFieldLabel('FOTO DE PERFIL'),
        const SizedBox(height: AppDimens.spaceSm),
        Text(
          'Si la imagen no es cuadrada, podrás elegir la porción que se verá '
          'en tu avatar antes de guardarla.',
          textAlign: TextAlign.start,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            height: 1.4,
            color: AppColors.mutedStrong,
          ),
        ),
        const SizedBox(height: AppDimens.spaceMd),
        Wrap(
          spacing: AppDimens.spaceSm,
          runSpacing: AppDimens.spaceSm,
          alignment: isDesktop ? WrapAlignment.start : WrapAlignment.center,
          children: [
            NeobrutalistButton(
              label: hasPhoto ? 'CAMBIAR FOTO' : 'AGREGAR FOTO',
              icon: Icons.photo_camera_rounded,
              variant: NeobrutalistButtonVariant.accent,
              onPressed: _isSaving
                  ? null
                  : () => _pickAndCropPhoto(saveImmediately: false),
            ),
            if (hasPhoto)
              NeobrutalistButton(
                label: 'QUITAR FOTO',
                icon: Icons.delete_outline_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _isSaving ? null : _removeDraftPhoto,
              ),
          ],
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
      ),
      child: isDesktop
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Avatar(
                  key: const ValueKey('profile-edit-avatar'),
                  name: name,
                  photoUrl: _photoPreviewUrl,
                  size: 96,
                  onEdit: _isSaving
                      ? null
                      : () => _pickAndCropPhoto(saveImmediately: false),
                ),
                const SizedBox(width: AppDimens.spaceLg),
                Expanded(child: actions),
              ],
            )
          : Column(
              children: [
                _Avatar(
                  key: const ValueKey('profile-edit-avatar'),
                  name: name,
                  photoUrl: _photoPreviewUrl,
                  size: 96,
                  onEdit: _isSaving
                      ? null
                      : () => _pickAndCropPhoto(saveImmediately: false),
                ),
                const SizedBox(height: AppDimens.spaceLg),
                actions,
              ],
            ),
    );
  }

  Widget _buildEditActionBar(bool isDesktop) {
    final saveButton = NeobrutalistButton(
      label: _isSaving ? 'GUARDANDO...' : 'GUARDAR CAMBIOS',
      icon: Icons.save_rounded,
      variant: NeobrutalistButtonVariant.accent,
      expand: !isDesktop,
      onPressed: _isSaving ? null : _handleSave,
    );
    final cancelButton = NeobrutalistButton(
      label: 'CANCELAR',
      icon: Icons.close_rounded,
      variant: NeobrutalistButtonVariant.secondary,
      expand: !isDesktop,
      onPressed: _isSaving ? null : _cancelEditing,
    );

    return Container(
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.button,
      ),
      child: isDesktop
          ? Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SizedBox(width: 180, child: cancelButton),
                const SizedBox(width: AppDimens.spaceMd),
                SizedBox(width: 220, child: saveButton),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                saveButton,
                const SizedBox(height: AppDimens.spaceSm),
                cancelButton,
              ],
            ),
    );
  }

  // ---------------------------------------------------------------------
  // ESTADOS DE CARGA Y ERROR
  // ---------------------------------------------------------------------
  Widget _buildLoadingCard() {
    return Container(
      height: 220,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircularProgressIndicator(color: AppColors.text),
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
    );
  }

  Widget _buildErrorState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppDimens.spaceXl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 48, color: AppColors.text),
            const SizedBox(height: AppDimens.spaceMd),
            Text(
              'NO SE PUDO CARGAR TU PERFIL',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 16,
                color: AppColors.text,
              ),
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: AppDimens.spaceSm),
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                  color: AppColors.mutedStrong,
                ),
              ),
            ],
            const SizedBox(height: AppDimens.spaceLg),
            SizedBox(
              width: 220,
              child: NeobrutalistButton(
                label: 'REINTENTAR',
                icon: Icons.refresh_rounded,
                variant: NeobrutalistButtonVariant.primary,
                expand: true,
                onPressed: _loadProfile,
              ),
            ),
            const SizedBox(height: AppDimens.spaceSm),
            SizedBox(
              width: 220,
              child: NeobrutalistButton(
                label: 'CERRAR SESIÓN',
                icon: Icons.logout_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                expand: true,
                onPressed: _handleLogout,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------
// WIDGETS AUXILIARES PRIVADOS (tarjetas, campos y filas neobrutalistas)
// ---------------------------------------------------------------------

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.title, required this.child, this.trailing});

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.card,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppDimens.spaceLg,
              14,
              AppDimens.spaceLg,
              AppDimens.spaceMd,
            ),
            // Con texto ampliado el badge (p. ej. el estado de Drive) baja a
            // su propia línea en vez de partirse.
            child: NeobrutalistTitleRow(
              title: Text(
                title.toUpperCase(),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.6,
                  color: AppColors.text,
                ),
              ),
              trailing: trailing,
            ),
          ),
          Divider(
            color: AppColors.border,
            thickness: AppDimens.borderWidth,
            height: 1,
          ),
          Padding(
            padding: const EdgeInsets.all(AppDimens.spaceLg),
            child: child,
          ),
        ],
      ),
    );
  }
}

class _ProfileTextField extends StatelessWidget {
  const _ProfileTextField({
    required this.label,
    required this.controller,
    this.hint,
    this.prefixIcon,
    this.keyboardType,
    this.textInputAction,
    this.maxLines = 1,
    this.maxLength,
    this.validator,
  });

  final String label;
  final TextEditingController controller;
  final String? hint;
  final IconData? prefixIcon;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final int maxLines;
  final int? maxLength;
  final String? Function(String?)? validator;

  @override
  Widget build(BuildContext context) {
    final base = appInputDecoration(hint ?? '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppFieldLabel(label),
        const SizedBox(height: AppDimens.spaceSm),
        TextFormField(
          controller: controller,
          keyboardType: keyboardType,
          textInputAction: textInputAction,
          maxLines: maxLines,
          maxLength: maxLength,
          validator: validator,
          cursorColor: AppColors.text,
          style: TextStyle(
            color: AppColors.text,
            fontWeight: FontWeight.w700,
            fontSize: 14,
          ),
          decoration: base.copyWith(
            enabledBorder: _ShadowedInputBorder.of(base.enabledBorder),
            focusedBorder: _ShadowedInputBorder.of(base.focusedBorder),
            errorBorder: _ShadowedInputBorder.of(base.errorBorder),
            focusedErrorBorder: _ShadowedInputBorder.of(
              base.focusedErrorBorder,
            ),
            prefixIcon: prefixIcon == null
                ? null
                : Icon(prefixIcon, size: 18, color: AppColors.text),
            counterStyle: TextStyle(
              color: AppColors.mutedStrong,
              fontWeight: FontWeight.w700,
              fontSize: 11,
            ),
          ),
        ),
      ],
    );
  }
}

/// Borde de campo con su sombra dura. Con la sombra en un contenedor por fuera,
/// el contador y el mensaje de error quedaban encima de ella y no se leían.
class _ShadowedInputBorder extends OutlineInputBorder {
  const _ShadowedInputBorder({
    super.borderSide,
    super.borderRadius,
    super.gapPadding,
  });

  static InputBorder? of(InputBorder? border) => border is OutlineInputBorder
      ? _ShadowedInputBorder(
          borderSide: border.borderSide,
          borderRadius: border.borderRadius,
          gapPadding: border.gapPadding,
        )
      : border;

  @override
  _ShadowedInputBorder copyWith({
    BorderSide? borderSide,
    BorderRadius? borderRadius,
    double? gapPadding,
  }) => _ShadowedInputBorder(
    borderSide: borderSide ?? this.borderSide,
    borderRadius: borderRadius ?? this.borderRadius,
    gapPadding: gapPadding ?? this.gapPadding,
  );

  // Sin esto la sombra desaparecería mientras el campo gana o pierde el foco.
  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => a is OutlineInputBorder
      ? copyWith(borderSide: BorderSide.lerp(a.borderSide, borderSide, t))
      : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) => b is OutlineInputBorder
      ? copyWith(borderSide: BorderSide.lerp(borderSide, b.borderSide, t))
      : super.lerpTo(b, t);

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) {
    final box = borderRadius.toRRect(rect);
    for (final shadow in AppShadows.badge) {
      // Solo la parte que asoma: el fondo del campo ya está pintado.
      canvas.drawPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRRect(box.shift(shadow.offset)),
          Path()..addRRect(box),
        ),
        Paint()..color = shadow.color,
      );
    }
    super.paint(
      canvas,
      rect,
      gapStart: gapStart,
      gapExtent: gapExtent,
      gapPercentage: gapPercentage,
      textDirection: textDirection,
    );
  }
}

class _Avatar extends StatefulWidget {
  final String name;
  final String photoUrl;
  final double size;
  final VoidCallback? onEdit;
  const _Avatar({
    super.key,
    required this.name,
    this.photoUrl = '',
    this.size = 84,
    this.onEdit,
  });

  @override
  State<_Avatar> createState() => _AvatarState();
}

class _AvatarState extends State<_Avatar> {
  bool _hovering = false;

  @override
  void didUpdateWidget(_Avatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onEdit == null) _hovering = false;
  }

  ImageProvider<Object>? get _photoProvider {
    final url = widget.photoUrl.trim();
    if (url.isEmpty) return null;
    const marker = ';base64,';
    if (url.startsWith('data:image/')) {
      final comma = url.indexOf(marker);
      if (comma <= 0) return null;
      try {
        return MemoryImage(base64Decode(url.substring(comma + marker.length)));
      } on FormatException {
        return null;
      }
    }
    return NetworkImage(url);
  }

  @override
  Widget build(BuildContext context) {
    final initials = widget.name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .take(2)
        .map((p) => p[0].toUpperCase())
        .join();

    final fallback = Text(
      initials.isEmpty ? 'U' : initials,
      style: TextStyle(
        fontSize: widget.size * 0.32,
        fontWeight: FontWeight.w900,
        color: AppColors.text,
      ),
    );
    final provider = _photoProvider;

    return MouseRegion(
      cursor: widget.onEdit == null
          ? MouseCursor.defer
          : SystemMouseCursors.click,
      onEnter: widget.onEdit == null
          ? null
          : (_) => setState(() => _hovering = true),
      onExit: widget.onEdit == null
          ? null
          : (_) => setState(() => _hovering = false),
      child: SizedBox.square(
        dimension: widget.size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Container(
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
              child: provider == null
                  ? fallback
                  : Image(
                      image: provider,
                      fit: BoxFit.cover,
                      width: widget.size,
                      height: widget.size,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => fallback,
                    ),
            ),
            if (_hovering && widget.onEdit != null)
              Positioned.fill(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppDimens.radiusSoft),
                  child: Semantics(
                    button: true,
                    label: 'Cambiar foto de perfil',
                    child: GestureDetector(
                      key: const ValueKey('profile-photo-edit'),
                      onTap: widget.onEdit,
                      child: Container(
                        color: AppColors.border.withAlpha(95),
                        alignment: Alignment.center,
                        child: Container(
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
                          child: Icon(
                            Icons.edit_rounded,
                            size: 19,
                            color: AppColors.text,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _VisibilitySelector extends StatelessWidget {
  final String value;
  final ValueChanged<String> onChanged;

  const _VisibilitySelector({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _VisibilityOption(
            label: 'PÚBLICO',
            icon: Icons.visibility_rounded,
            active: value == 'public',
            onTap: () => onChanged('public'),
          ),
        ),
        const SizedBox(width: AppDimens.spaceSm),
        Expanded(
          child: _VisibilityOption(
            label: 'PRIVADO',
            icon: Icons.visibility_off_rounded,
            active: value == 'private',
            onTap: () => onChanged('private'),
          ),
        ),
      ],
    );
  }
}

class _VisibilityOption extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  const _VisibilityOption({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: AppMotion.fast,
            curve: AppMotion.standard,
            padding: const EdgeInsets.symmetric(vertical: AppDimens.spaceMd),
            decoration: BoxDecoration(
              color: active ? AppColors.accentYellow : AppColors.bg,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radius),
              boxShadow: active ? AppShadows.badge : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 16, color: AppColors.text),
                const SizedBox(width: AppDimens.spaceXs),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                    letterSpacing: 0.4,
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

class _SummaryRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  const _SummaryRow({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.bg,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radiusSoft),
          ),
          child: Icon(icon, size: 16, color: AppColors.text),
        ),
        const SizedBox(width: AppDimens.spaceSm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: AppColors.muted,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.text,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

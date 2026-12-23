// Modelos mínimos para contratos reales de Social (Benjamín).
// Ver back/social/internal/model/group.go, views.go y handlers:
// - GET /me/overview -> MyOverview
// - GET /groups/:id -> GroupView
// - GET /groups/:id/workspace -> Workspace
// - GET /groups/:id/todo -> todoToJSON
// - GET /groups/:id/sprint-sheet -> sprintTaskToJSON
// No inventa campos que el backend no entregue (ej. subject, avatares).

import 'profile_models.dart' show normalizePublicId;

class SocialApiException implements Exception {
  SocialApiException(this.message, {this.statusCode, this.code});

  final String message;
  final int? statusCode;
  final String? code;

  @override
  String toString() {
    final c = code ?? 'error';
    final s = statusCode?.toString() ?? '?';
    return '[$c:$s] $message';
  }
}

String _str(Map<String, dynamic> j, String key, [String fallback = '']) {
  final v = j[key];
  if (v is String) return v;
  return fallback;
}

int _int(Map<String, dynamic> j, String key, [int fallback = 0]) {
  final v = j[key];
  if (v is int) return v;
  if (v is num) return v.toInt();
  return fallback;
}

String? _optionalPhoto(Object? raw) {
  if (raw is! String) return null;
  final value = raw.trim();
  return value.isEmpty ? null : value;
}

class GroupCard {
  GroupCard({
    required this.groupId,
    required this.name,
    this.description,
    this.photoThumbUrl,
    required this.role,
    required this.memberCount,
    this.joinedAt,
  });

  final String groupId;
  final String name;
  final String? description;
  final String? photoThumbUrl;
  final String role;
  final int memberCount;
  final DateTime? joinedAt;

  factory GroupCard.fromJson(Map<String, dynamic> j) {
    DateTime? joined;
    final raw = j['joined_at'];
    if (raw is String) joined = DateTime.tryParse(raw);
    return GroupCard(
      groupId: _str(j, 'group_id'),
      name: _str(j, 'name', 'Grupo'),
      description: j['description'] as String?,
      photoThumbUrl: _optionalPhoto(j['photo_thumb_url']),
      role: _str(j, 'role', 'member'),
      memberCount: _int(j, 'member_count'),
      joinedAt: joined,
    );
  }
}

class SidebarGroup {
  SidebarGroup({required this.groupId, required this.name, required this.role});

  final String groupId;
  final String name;
  final String role;

  factory SidebarGroup.fromJson(Map<String, dynamic> j) => SidebarGroup(
    groupId: _str(j, 'group_id'),
    name: _str(j, 'name', 'Grupo'),
    role: _str(j, 'role', 'member'),
  );
}

/// Grupo al que pertenece el usuario autenticado (GET /groups/me).
class MyGroup {
  const MyGroup({
    required this.groupId,
    required this.name,
    required this.role,
  });

  final String groupId;
  final String name;
  final String role;

  bool get isAdmin => role == 'admin';

  factory MyGroup.fromJson(Map<String, dynamic> j) => MyGroup(
    groupId: _str(j, 'group_id'),
    name: _str(j, 'name', 'Grupo'),
    role: _str(j, 'role', 'member'),
  );
}

class Overview {
  Overview({
    required this.userId,
    required this.sidebarGroups,
    required this.groups,
    required this.groupsCount,
    required this.adminGroupsCount,
  });

  final String userId;
  final List<SidebarGroup> sidebarGroups;
  final List<GroupCard> groups;
  final int groupsCount;
  final int adminGroupsCount;

  factory Overview.fromJson(Map<String, dynamic> j) {
    final sidebar =
        (j['sidebar'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final sideRaw = (sidebar['groups'] as List?) ?? const [];
    final groupsRaw = (j['groups'] as List?) ?? const [];
    final stats =
        (j['stats'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    return Overview(
      userId: _str(j, 'user_id'),
      sidebarGroups: sideRaw
          .whereType<Map>()
          .map(
            (e) => SidebarGroup.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      groups: groupsRaw
          .whereType<Map>()
          .map((e) => GroupCard.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      groupsCount: _int(stats, 'groups_count'),
      adminGroupsCount: _int(stats, 'admin_groups_count'),
    );
  }
}

// POST /groups/join -> {group_id, name, already_member} (group_handler.go
// JoinByCode). already_member=true si quien usó el código ya era integrante.
class JoinGroupResult {
  const JoinGroupResult({
    required this.groupId,
    required this.name,
    this.alreadyMember = false,
  });

  final String groupId;
  final String name;
  final bool alreadyMember;

  factory JoinGroupResult.fromJson(Map<String, dynamic> j) => JoinGroupResult(
    groupId: _str(j, 'group_id'),
    name: _str(j, 'name', 'Grupo'),
    alreadyMember: j['already_member'] == true,
  );
}

final RegExp _inviteCodePattern = RegExp(
  r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}',
);

/// Extrae el código de invitación de lo que pegó el usuario.
///
/// Acepta el código solo, con espacios o saltos de línea, o un mensaje que lo
/// contenga. También acepta el formato antiguo «id-del-grupo código» que
/// copiaba el botón «Copiar datos de invitación»: en ese caso el código es el
/// último UUID. Devuelve null si no encuentra ninguno.
String? extractInviteCode(String raw) {
  final matches = _inviteCodePattern.allMatches(raw).toList();
  if (matches.isEmpty) return null;
  return matches.last.group(0)!.toLowerCase();
}

// GET /groups/:id -> GroupView (group_handler.go Get).
// Campos reales: id, name, description?, owner_user_id,
// notes_restricted_to_staff, invite_token? (solo admin), created_at, role,
// member_count. No trae subject: no mostrarlo como real.
class GroupDetail {
  GroupDetail({
    required this.id,
    required this.name,
    this.description,
    this.photoUrl,
    this.photoThumbUrl,
    required this.ownerUserId,
    required this.notesRestrictedToStaff,
    this.inviteToken,
    this.createdAt,
    required this.role,
    this.memberCount = 0,
  });

  final String id;
  final String name;
  final String? description;
  final String? photoUrl;
  final String? photoThumbUrl;
  final String ownerUserId;
  final bool notesRestrictedToStaff;
  final String? inviteToken;
  final DateTime? createdAt;
  final String role;
  final int memberCount;

  factory GroupDetail.fromJson(Map<String, dynamic> j) {
    DateTime? created;
    final raw = j['created_at'];
    if (raw is String) created = DateTime.tryParse(raw);
    final notesRestricted = j['notes_restricted_to_staff'];
    return GroupDetail(
      id: _str(j, 'id'),
      name: _str(j, 'name', 'Grupo'),
      description: j['description'] as String?,
      photoUrl: _optionalPhoto(j['photo_url']),
      photoThumbUrl: _optionalPhoto(j['photo_thumb_url']),
      ownerUserId: _str(j, 'owner_user_id'),
      notesRestrictedToStaff: notesRestricted is bool ? notesRestricted : false,
      inviteToken: j['invite_token'] as String?,
      createdAt: created,
      role: _str(j, 'role', 'member'),
      memberCount: _int(j, 'member_count'),
    );
  }
}

class WorkspaceGroup {
  WorkspaceGroup({
    required this.id,
    required this.name,
    this.description,
    required this.role,
  });

  final String id;
  final String name;
  final String? description;
  final String role;

  factory WorkspaceGroup.fromJson(Map<String, dynamic> j) => WorkspaceGroup(
    id: _str(j, 'id'),
    name: _str(j, 'name', 'Grupo'),
    description: j['description'] as String?,
    role: _str(j, 'role', 'member'),
  );
}

class TodoTask {
  TodoTask({
    required this.id,
    required this.groupId,
    required this.boardId,
    required this.boardName,
    required this.title,
    required this.status,
    this.assignedTo,
    this.dueDate,
    this.description,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String groupId;
  final String boardId;
  final String boardName;
  final String title;
  final String status;
  final String? assignedTo;
  final String? dueDate;
  final String? description;
  final String? createdAt;
  final String? updatedAt;

  factory TodoTask.fromJson(Map<String, dynamic> j) => TodoTask(
    id: _str(j, 'id'),
    groupId: _str(j, 'group_id'),
    boardId: _str(j, 'board_id'),
    boardName: _str(j, 'board_name', 'General'),
    title: _str(j, 'title', 'Sin título'),
    status: _str(j, 'status', 'todo'),
    assignedTo: j['assigned_to'] as String?,
    dueDate: j['due_date'] as String?,
    description: j['description'] as String?,
    createdAt: j['created_at'] as String?,
    updatedAt: j['updated_at'] as String?,
  );
}

class SprintSheetInfo {
  SprintSheetInfo({
    required this.id,
    required this.name,
    this.periodStart,
    this.periodEnd,
  });

  final String id;
  final String name;
  final String? periodStart;
  final String? periodEnd;

  factory SprintSheetInfo.fromJson(Map<String, dynamic> j) => SprintSheetInfo(
    id: _str(j, 'id'),
    name: _str(j, 'name', 'Sprint'),
    periodStart: j['period_start'] as String?,
    periodEnd: j['period_end'] as String?,
  );
}

class SprintTask {
  SprintTask({
    required this.id,
    required this.groupId,
    required this.sheetId,
    required this.sheetName,
    required this.title,
    required this.assignedTo,
    required this.priority,
    required this.status,
    required this.estimatedHours,
    this.description,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String groupId;
  final String sheetId;
  final String sheetName;
  final String title;
  final String assignedTo;
  final String priority;
  final String status;
  final double estimatedHours;
  final String? description;
  final String? createdAt;
  final String? updatedAt;

  factory SprintTask.fromJson(Map<String, dynamic> j) {
    final raw = j['estimated_hours'];
    double hours = 0;
    if (raw is num) hours = raw.toDouble();
    return SprintTask(
      id: _str(j, 'id'),
      groupId: _str(j, 'group_id'),
      sheetId: _str(j, 'sheet_id'),
      sheetName: _str(j, 'sheet_name', ''),
      title: _str(j, 'title', 'Sin título'),
      assignedTo: _str(j, 'assigned_to'),
      priority: _str(j, 'priority', 'media'),
      status: _str(j, 'status', 'sin_empezar'),
      estimatedHours: hours,
      description: j['description'] as String?,
      createdAt: j['created_at'] as String?,
      updatedAt: j['updated_at'] as String?,
    );
  }
}

// GET /groups/:id/members -> lista directa de GroupMembership,
// enriquecida con display_name/email/public_id cuando Identity los resuelve
// (campos omitidos si no). public_id es el código público del perfil: es lo
// que se muestra en la ficha; user_id es interno y solo se usa en la lógica.
class GroupMember {
  GroupMember({
    required this.id,
    required this.groupId,
    required this.userId,
    required this.role,
    this.joinedAt,
    this.displayName,
    this.email,
    this.photoThumbUrl,
    this.canShareNotes = false,
    this.canCreateMeetings = false,
    this.canEditKanban = false,
    this.denyShareNotes = false,
    this.denyCreateMeetings = false,
    this.denyEditKanban = false,
    this.publicId,
  });

  final String id;
  final String groupId;
  final String userId;
  final String role;
  final DateTime? joinedAt;

  /// Permisos que un admin delegó a este miembro común (los admins ya pueden
  /// todo sin necesitarlos).
  final bool canShareNotes;
  final bool canCreateMeetings;
  final bool canEditKanban;

  /// Retiro explícito de un permiso a este miembro aunque el grupo lo tenga
  /// habilitado para todos (lo decide un admin desde «Permisos»).
  final bool denyShareNotes;
  final bool denyCreateMeetings;
  final bool denyEditKanban;
  final String? displayName;
  final String? email;
  final String? photoThumbUrl;

  /// Código público del perfil (12 caracteres) o null si no se resolvió.
  final String? publicId;

  /// Nombre humano sin inventar: display_name, email o id corto.
  /// Nunca es un UUID desnudo como etiqueta principal.
  String get displayLabel {
    final name = displayName?.trim() ?? '';
    if (name.isNotEmpty) return name;
    final mail = email?.trim() ?? '';
    if (mail.isNotEmpty) return mail;
    return shortLabel;
  }

  /// Etiqueta mínima cuando no hay nombre ni correo.
  String get shortLabel {
    final code = publicId;
    if (code != null) return '$code · $role';
    final short = userId.length > 8 ? '${userId.substring(0, 8)}…' : userId;
    return '$short · $role';
  }

  /// Permiso real de un miembro común: (propio OR grupo) salvo retiro
  /// individual. Los admins pueden todo, pero esta vista solo se usa para
  /// miembros comunes.
  bool sharesNotesWith(GroupMemberDefaults defaults) =>
      (canShareNotes || defaults.canShareNotes) && !denyShareNotes;

  bool createsMeetingsWith(GroupMemberDefaults defaults) =>
      (canCreateMeetings || defaults.canCreateMeetings) && !denyCreateMeetings;

  bool editsKanbanWith(GroupMemberDefaults defaults) =>
      (canEditKanban || defaults.canEditKanban) && !denyEditKanban;

  factory GroupMember.fromJson(Map<String, dynamic> j) {
    DateTime? joined;
    final raw = j['joined_at'];
    if (raw is String) joined = DateTime.tryParse(raw);
    String? name = j['display_name'] as String?;
    if (name != null && name.trim().isEmpty) name = null;
    String? mail = j['email'] as String?;
    if (mail != null && mail.trim().isEmpty) mail = null;
    String? photo = j['photo_thumb_url'] as String?;
    if (photo != null && photo.trim().isEmpty) photo = null;
    return GroupMember(
      id: _str(j, 'id'),
      groupId: _str(j, 'group_id'),
      userId: _str(j, 'user_id'),
      role: _str(j, 'role', 'member'),
      joinedAt: joined,
      displayName: name,
      email: mail,
      photoThumbUrl: photo,
      canShareNotes: j['can_share_notes'] == true,
      canCreateMeetings: j['can_create_meetings'] == true,
      canEditKanban: j['can_edit_kanban'] == true,
      denyShareNotes: j['deny_share_notes'] == true,
      denyCreateMeetings: j['deny_create_meetings'] == true,
      denyEditKanban: j['deny_edit_kanban'] == true,
      // Solo se acepta con formato de código público: nunca un UUID.
      publicId: normalizePublicId((j['public_id'] as String?) ?? ''),
    );
  }
}

// GET|PATCH /groups/:id/permissions -> permisos habilitados para TODOS los
// miembros del grupo (los cambia un admin; se suman a los de cada miembro).
class GroupMemberDefaults {
  const GroupMemberDefaults({
    this.canShareNotes = false,
    this.canCreateMeetings = false,
    this.canEditKanban = false,
  });

  final bool canShareNotes;
  final bool canCreateMeetings;
  final bool canEditKanban;

  factory GroupMemberDefaults.fromJson(Map<String, dynamic> j) =>
      GroupMemberDefaults(
        canShareNotes: j['can_share_notes'] == true,
        canCreateMeetings: j['can_create_meetings'] == true,
        canEditKanban: j['can_edit_kanban'] == true,
      );
}

// GET /groups/:id/stream-token -> 200 {token, channel_id, api_key?}.
// api_key es pública por diseño de Stream; el secret jamás sale del backend.
class StreamToken {
  StreamToken({required this.token, required this.channelId, this.apiKey});

  final String token;
  final String channelId;
  final String? apiKey;

  factory StreamToken.fromJson(Map<String, dynamic> j) {
    String? key = j['api_key'] as String?;
    if (key != null && key.trim().isEmpty) key = null;
    return StreamToken(
      token: _str(j, 'token'),
      channelId: _str(j, 'channel_id'),
      apiKey: key,
    );
  }
}

// Horas de una tarea de sprint en una fecha (YYYY-MM-DD).
// Ver back/social/internal/handler/http/hours_handler.go:131 dailyHoursToJSON.
class SprintHours {
  SprintHours({required this.taskId, this.logDate, required this.hours});

  final String taskId;
  final String? logDate;
  final double hours;

  factory SprintHours.fromJson(Map<String, dynamic> j) {
    final raw = j['hours'];
    double h = 0;
    if (raw is num) h = raw.toDouble();
    return SprintHours(
      taskId: _str(j, 'task_id'),
      logDate: j['log_date'] as String?,
      hours: h,
    );
  }
}

// GET /sprint-sheet/:taskId/hours -> 200 {data: [...], total_hours}.
class SprintHoursList {
  SprintHoursList({required this.entries, required this.totalHours});

  final List<SprintHours> entries;
  final double totalHours;

  factory SprintHoursList.fromJson(Map<String, dynamic> j) {
    final raw = (j['data'] as List?) ?? const [];
    final total = j['total_hours'];
    double t = 0;
    if (total is num) t = total.toDouble();
    return SprintHoursList(
      entries: raw
          .whereType<Map>()
          .map((e) => SprintHours.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      totalHours: t,
    );
  }
}

// GET /groups/:id/discord-config -> 200 {server_name, invite_url,
// webhook_url?}. 404 discord_not_configured si nunca se configuró.
class DiscordConfig {
  DiscordConfig({
    required this.serverName,
    required this.inviteUrl,
    this.webhookUrl,
  });

  final String serverName;
  final String inviteUrl;
  final String? webhookUrl;

  factory DiscordConfig.fromJson(Map<String, dynamic> j) => DiscordConfig(
    serverName: _str(j, 'server_name'),
    inviteUrl: _str(j, 'invite_url'),
    webhookUrl: j['webhook_url'] as String?,
  );
}

class MeetingItem {
  MeetingItem({
    required this.id,
    required this.title,
    this.description,
    this.link,
    required this.scheduledAt,
  });

  final String id;
  final String title;
  final String? description;
  final String? link;
  final DateTime scheduledAt;

  factory MeetingItem.fromJson(Map<String, dynamic> j) {
    DateTime when = DateTime.now();
    final raw = j['scheduled_at'];
    if (raw is String) when = DateTime.tryParse(raw) ?? when;
    return MeetingItem(
      id: _str(j, 'id'),
      title: _str(j, 'title', 'Reunión'),
      description: j['description'] as String?,
      link: j['link'] as String?,
      scheduledAt: when,
    );
  }
}

/// Notificación in-app de reunión (tarea 3_5_14).
/// Backend: GET /notifications/me, POST /notifications/:id/read,
/// DELETE /notifications/:id.
class MeetingNotification {
  MeetingNotification({
    required this.id,
    required this.meetingId,
    required this.groupId,
    required this.title,
    required this.scheduledAt,
    required this.read,
    this.readAt,
    required this.createdAt,
    this.description,
    this.link,
    this.groupName,
  });

  final String id;
  final String meetingId;
  final String groupId;
  final String title;
  final DateTime scheduledAt;
  final bool read;
  final DateTime? readAt;
  final DateTime createdAt;
  final String? description;
  final String? link;
  final String? groupName;

  factory MeetingNotification.fromJson(Map<String, dynamic> j) {
    DateTime when = DateTime.now();
    final raw = j['scheduled_at'];
    if (raw is String) when = DateTime.tryParse(raw) ?? when;
    DateTime? readAt;
    final rawRead = j['read_at'];
    if (rawRead is String) readAt = DateTime.tryParse(rawRead);
    DateTime created = DateTime.now();
    final rawCreated = j['created_at'];
    if (rawCreated is String)
      created = DateTime.tryParse(rawCreated) ?? created;
    final read = j['read'] is bool ? j['read'] as bool : readAt != null;
    return MeetingNotification(
      id: _str(j, 'id'),
      meetingId: _str(j, 'meeting_id'),
      groupId: _str(j, 'group_id'),
      title: _str(j, 'title', 'Reunión'),
      scheduledAt: when,
      read: read,
      readAt: readAt,
      createdAt: created,
      description: j['description'] as String?,
      link: j['link'] as String?,
      groupName: j['group_name'] as String?,
    );
  }
}

class Workspace {
  Workspace({
    required this.group,
    required this.todo,
    required this.inProgress,
    required this.done,
    required this.sheets,
    required this.sprintTasks,
    required this.upcomingMeetings,
    required this.chatProvider,
    required this.chatTokenEndpoint,
  });

  final WorkspaceGroup group;
  final List<TodoTask> todo;
  final List<TodoTask> inProgress;
  final List<TodoTask> done;
  final List<SprintSheetInfo> sheets;
  final List<SprintTask> sprintTasks;
  final List<MeetingItem> upcomingMeetings;
  final String chatProvider;
  final String chatTokenEndpoint;

  factory Workspace.fromJson(Map<String, dynamic> j) {
    final g =
        (j['group'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final kanban =
        (j['kanban'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final sprint =
        (j['sprint_sheet'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};
    final meetings =
        (j['meetings'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final chat =
        (j['chat'] as Map<String, dynamic>?) ?? const <String, dynamic>{};

    List<TodoTask> todos(String key) {
      final raw = (kanban[key] as List?) ?? const [];
      return raw
          .whereType<Map>()
          .map((e) => TodoTask.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    }

    final sheetsRaw = (sprint['sheets'] as List?) ?? const [];
    final tasksRaw = (sprint['tasks'] as List?) ?? const [];
    final upcomingRaw = (meetings['upcoming'] as List?) ?? const [];

    return Workspace(
      group: WorkspaceGroup.fromJson(g),
      todo: todos('todo'),
      inProgress: todos('in_progress'),
      done: todos('done'),
      sheets: sheetsRaw
          .whereType<Map>()
          .map(
            (e) =>
                SprintSheetInfo.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList(),
      sprintTasks: tasksRaw
          .whereType<Map>()
          .map((e) => SprintTask.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      upcomingMeetings: upcomingRaw
          .whereType<Map>()
          .map((e) => MeetingItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      chatProvider: _str(chat, 'provider', 'stream'),
      chatTokenEndpoint: _str(chat, 'token_endpoint'),
    );
  }
}

/// Invitación de grupo pendiente (viene de GET /group-invitations/pending).
/// El usuario autenticado es el invitado: puede aceptar o rechazar.
class GroupInvitation {
  const GroupInvitation({
    required this.id,
    required this.groupId,
    required this.groupName,
    required this.invitedByUserId,
    this.invitedByName,
    required this.status, // pending, accepted, rejected
    required this.createdAt,
  });

  final String id;
  final String groupId;
  final String groupName;
  final String invitedByUserId;
  final String? invitedByName;
  final String status;
  final DateTime createdAt;

  factory GroupInvitation.fromJson(Map<String, dynamic> j) {
    DateTime created = DateTime.now();
    final raw = j['created_at'];
    if (raw is String) {
      created = DateTime.tryParse(raw) ?? created;
    }
    return GroupInvitation(
      id: _str(j, 'id'),
      groupId: _str(j, 'group_id'),
      groupName: _str(j, 'group_name', 'Grupo'),
      invitedByUserId: _str(j, 'invited_by_user_id'),
      invitedByName: j['invited_by_name'] as String?,
      status: _str(j, 'status', 'pending'),
      createdAt: created,
    );
  }

  bool get isPending => status == 'pending';
  bool get isAccepted => status == 'accepted';
  bool get isRejected => status == 'rejected';
}

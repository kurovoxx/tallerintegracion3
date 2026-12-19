package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"net/url"
	"os"
	"strings"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/utils"
)

// ServiceError representa error de dominio mapeable a HTTP (mismo patrón que notes).
type ServiceError struct {
	Code    string
	Message string
}

var (
	ErrNotFound           = errors.New("group_not_found")
	ErrUnauthorized       = errors.New("unauthorized")
	ErrForbidden          = errors.New("forbidden")
	ErrBanned             = errors.New("user_banned")
	ErrInvalidInviteToken = errors.New("invalid_invite_token")
	ErrCannotModifySelf   = errors.New("cannot_modify_self")
	ErrTargetIsAdmin      = errors.New("target_is_admin")
	ErrTargetNotFound     = errors.New("target_not_found")
	ErrInvalidRole        = errors.New("invalid_role")
)

func (e *ServiceError) Error() string { return e.Code + ": " + e.Message }

func newServiceError(code string) *ServiceError {
	return &ServiceError{Code: code, Message: utils.MessageForCode(code)}
}

// GroupStore es la persistencia de grupos. Las implementaciones (Postgres y
// memoria) aplican las reglas de autorización de cada operación y devuelven
// errores con los textos de storeErrors.
type GroupStore interface {
	LeaveGroup(ctx context.Context, groupID, userID string) (model.SuccessionResult, error)
	CreateWithOwner(ctx context.Context, name string, description *string, ownerUserID string) (*model.Group, error)
	GetByID(ctx context.Context, id string) (*model.Group, error)
	ListMyGroups(ctx context.Context, userID string) ([]*model.MyGroup, error)
	ListMyGroupsDetailed(ctx context.Context, userID string) ([]*model.GroupCard, error)
	JoinWithInviteToken(ctx context.Context, groupID string, inviteToken string, userID string) error
	// FindByInviteToken devuelve el grupo cuyo invite_token vigente es el
	// indicado, o nil si ninguno lo tiene (invite_token es UNIQUE).
	FindByInviteToken(ctx context.Context, inviteToken string) (*model.Group, error)
	RegenerateInviteToken(ctx context.Context, groupID string, userID string) (string, error)
	IsMember(ctx context.Context, groupID string, userID string) (bool, error)
	ListMembers(ctx context.Context, groupID string) ([]*model.GroupMembership, error)
	// ListMembersLimit lista como máximo limit miembros (limit <= 0 = todos).
	ListMembersLimit(ctx context.Context, groupID string, limit int) ([]*model.GroupMembership, error)
	CountMembers(ctx context.Context, groupID string) (int, error)
	KickMember(ctx context.Context, groupID, adminID, targetUserID string) error
	BanMember(ctx context.Context, groupID, adminID, targetUserID string) error
	ChangeMemberRole(ctx context.Context, groupID, adminID, targetUserID, newRole string) error
	TransferAdmin(ctx context.Context, groupID, currentAdminID, newAdminID string) error
	GetMemberRole(ctx context.Context, groupID, userID string) (string, error)
	// SetMemberPermissions delega permisos a un miembro común. Solo admins.
	SetMemberPermissions(ctx context.Context, groupID, adminID, targetUserID string, upd model.MemberPermissionsUpdate) (model.MemberPermissions, error)
	// GetMemberDefaults / SetMemberDefaults manejan los permisos habilitados
	// para todos los miembros del grupo (set: solo admins).
	GetMemberDefaults(ctx context.Context, groupID string) (model.MemberPermissions, error)
	SetMemberDefaults(ctx context.Context, groupID, adminID string, upd model.MemberPermissionsUpdate) (model.MemberPermissions, error)
	CountAdmins(ctx context.Context, groupID string) (int, error)
	RemoveMember(ctx context.Context, groupID, userID string) error
	DeleteGroup(ctx context.Context, groupID string) error
	// UpdateGroup modifica nombre, descripción y foto. Solo admins.
	UpdateGroup(ctx context.Context, groupID, userID string, update model.GroupUpdate) (*model.Group, error)
	// HandleAccountDeletion saca al usuario de todos sus grupos aplicando la
	// sucesión automática de admin. Es idempotente.
	HandleAccountDeletion(ctx context.Context, userID string) ([]model.SuccessionResult, error)
}

// storeErrors traduce los errores de texto de la capa de persistencia a los
// errores de dominio del servicio.
var storeErrors = map[string]error{
	"forbidden":            ErrForbidden,
	"not_member":           ErrForbidden,
	"group_not_found":      ErrNotFound,
	"user_banned":          ErrBanned,
	"invalid_invite_token": ErrInvalidInviteToken,
	"cannot_modify_self":   ErrCannotModifySelf,
	"target_not_found":     ErrTargetNotFound,
	"target_is_admin":      ErrTargetIsAdmin,
	"invalid_role":         ErrInvalidRole,
}

func mapStoreErr(err error) error {
	if err == nil {
		return nil
	}
	if mapped, ok := storeErrors[err.Error()]; ok {
		return mapped
	}
	return err
}

// GroupCreatedNotifier dispara integraciones best-effort al crear un grupo
type GroupCreatedNotifier interface {
	OnGroupCreated(ctx context.Context, groupID string)
}

type NoopGroupCreatedNotifier struct{}

func (NoopGroupCreatedNotifier) OnGroupCreated(ctx context.Context, groupID string) {}

const defaultNotesBaseURL = "http://localhost:8082"

const (
	maxGroupPhotoURLLength        = 500
	maxGroupPhotoDataURLLen       = 2_000_000
	maxGroupPhotoThumbDataURLLen  = 120_000
	groupPhotoDataURLPrefix       = "data:image/"
	groupPhotoDataURLBase64Marker = ";base64,"
)

// validGroupPhotoURL acepta URLs http(s) cortas o data URLs de imagen
// recortadas por el cliente. El límite se ajusta para foto completa o miniatura.
func validGroupPhotoURL(v string, maxDataURLLen int) bool {
	if v == "" {
		return true
	}
	if strings.HasPrefix(v, "data:") {
		return strings.HasPrefix(v, groupPhotoDataURLPrefix) &&
			strings.Contains(v, groupPhotoDataURLBase64Marker) &&
			len(v) <= maxDataURLLen
	}
	if len(v) > maxGroupPhotoURLLength {
		return false
	}
	u, err := url.Parse(v)
	return err == nil && (u.Scheme == "http" || u.Scheme == "https") && u.Host != ""
}

type GroupService struct {
	groups       GroupStore
	notifier     GroupCreatedNotifier
	notesBaseURL string
	// unsharer es el transporte de limpieza de apuntes (gRPC por defecto, con
	// fallback HTTP interno). Inyectable para tests.
	unsharer NotesUnsharer
	// reconciler notifica cambios de membresía a Notes (best-effort gRPC).
	// Inyectable/desactivable para tests.
	reconciler        NotesGroupReconciler
	users             UserDirectory
	accountTargetGate AccountTargetGate
	// chat es opcional: quita del canal Stream a quien deja el grupo.
	// Nil = sin limpieza del chat (tests que no la necesitan).
	chat ChatMembership
}

// AccountTargetGate serializes third-party membership/admin changes against an
// account deletion. The actor is protected separately by HTTP auth middleware.
type AccountTargetGate interface {
	AcquireTargetRequest(context.Context, string) (release func(), active bool, err error)
}

// ChatMembership retira miembros del canal de chat del grupo (stream.Client
// en producción). Interfaz mínima para no exigir el cliente completo.
type ChatMembership interface {
	RemoveMember(ctx context.Context, channelType, channelID, userID string) error
}

// SetChatMembership configura la limpieza del canal Stream al salir del grupo.
func (s *GroupService) SetChatMembership(c ChatMembership) {
	s.chat = c
}

// removeFromChat quita al usuario del canal Stream del grupo (best-effort, en
// background). Sin membresía en el canal deja de leer y escribir aunque
// conserve un token anterior (RN-SOCIAL-03). El canal siempre se crea con
// ChannelIDForGroup, así que no hace falta leer social.stream_channels (que
// además desaparece en cascada si el grupo se eliminó).
func (s *GroupService) removeFromChat(userID, groupID string) {
	removeChatMember(s.chat, userID, groupID)
}

func removeChatMember(chat ChatMembership, userID, groupID string) {
	if chat == nil {
		return
	}
	GoBestEffort("chat-remove-member", func(ctx context.Context) {
		channelID := ChannelIDForGroup(groupID)
		if err := chat.RemoveMember(ctx, ChannelTypeStream, channelID, userID); err != nil {
			logChannelSync("remove-member", channelID, err)
		}
	})
}

func NewGroupService(groups GroupStore, notifier GroupCreatedNotifier) *GroupService {
	if notifier == nil {
		notifier = NoopGroupCreatedNotifier{}
	}
	notesURL := strings.TrimRight(strings.TrimSpace(os.Getenv("NOTES_URL")), "/")
	if notesURL == "" {
		notesURL = defaultNotesBaseURL
	}
	notesClient := newNotesGRPCUnsharer(os.Getenv("NOTES_GRPC_URL"), os.Getenv("INTERNAL_API_KEY"))
	return &GroupService{
		groups:       groups,
		notifier:     notifier,
		notesBaseURL: notesURL,
		unsharer:     notesClient,
		reconciler:   notesClient,
	}
}

// SetNotesBaseURL cambia la URL base del servicio Notes (usado por tests).
func (s *GroupService) SetNotesBaseURL(url string) {
	s.notesBaseURL = strings.TrimRight(url, "/")
}

// SetNotesUnsharer sustituye el transporte de limpieza (tests): nil desactiva
// gRPC y fuerza el fallback HTTP.
func (s *GroupService) SetNotesUnsharer(u NotesUnsharer) {
	s.unsharer = u
}

// SetNotesReconciler sustituye/desactiva la notificación de cambios de
// membresía a Notes (tests).
func (s *GroupService) SetNotesReconciler(r NotesGroupReconciler) {
	s.reconciler = r
}

// reconcileGroupPermissions avisa a Notes del cambio de membresía para que
// reconverja el ACL de Drive de las notas compartidas con el grupo. Best-effort
// en background: un fallo solo se registra y la convergencia periódica de
// Notes cubre la recuperación.
func (s *GroupService) reconcileGroupPermissions(groupID string) {
	reconciler := s.reconciler
	if reconciler == nil {
		return
	}
	GoBestEffort("notes-reconcile-group", func(ctx context.Context) {
		callCtx, cancel := context.WithTimeout(ctx, notesReconcileTimeout)
		defer cancel()
		if err := reconciler.ReconcileGroupPermissions(callCtx, groupID); err != nil {
			log.Printf("social: reconciliación de permisos Notes grupo %s falló: %v", groupID, err)
		}
	})
}

// SetUserDirectory inyecta el directorio Identity (usado por tests y main).
func (s *GroupService) SetUserDirectory(d UserDirectory) {
	s.users = d
}

func (s *GroupService) SetAccountTargetGate(gate AccountTargetGate) {
	s.accountTargetGate = gate
}

func (s *GroupService) withTargetAccount(ctx context.Context, userID string, operation func() error) error {
	if s.accountTargetGate == nil {
		return operation()
	}
	release, active, err := s.accountTargetGate.AcquireTargetRequest(ctx, userID)
	if err != nil {
		return err
	}
	if !active {
		return ErrForbidden
	}
	defer release()
	return operation()
}

func validateName(name string) error {
	if !utils.ValidateName(name) {
		return newServiceError(utils.ErrInvalidName)
	}
	return nil
}

// Create valida el payload, crea el grupo con el creador como admin
func (s *GroupService) Create(ctx context.Context, userID string, name string, description *string) (*model.Group, error) {
	name = utils.NormalizeName(name)
	if err := validateName(name); err != nil {
		return nil, err
	}
	if description != nil {
		trimmed := strings.TrimSpace(*description)
		if trimmed == "" {
			description = nil
		} else {
			description = &trimmed
		}
	}

	group, err := s.groups.CreateWithOwner(ctx, name, description, userID)
	if err != nil {
		log.Printf("social: error creando grupo: %v", err)
		return nil, newServiceError(utils.ErrInternal)
	}

	GoBestEffort("group-channel", func(ctx context.Context) {
		s.notifier.OnGroupCreated(ctx, group.ID)
	})

	return group, nil
}

// GetGroup devuelve el grupo solo a sus miembros. El invite_token se incluye
// únicamente para admins (ver model.GroupView).
func (s *GroupService) GetGroup(ctx context.Context, groupID, userID string) (*model.GroupView, error) {
	if userID == "" {
		return nil, ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return nil, ErrNotFound
	}
	group, err := s.groups.GetByID(ctx, groupID)
	if err != nil {
		return nil, err
	}
	if group == nil {
		return nil, ErrNotFound
	}
	role, err := s.groups.GetMemberRole(ctx, groupID, userID)
	if err != nil {
		return nil, mapStoreErr(err)
	}
	memberCount, err := s.groups.CountMembers(ctx, groupID)
	if err != nil {
		return nil, mapStoreErr(err)
	}

	view := &model.GroupView{
		ID:                     group.ID,
		Name:                   group.Name,
		Description:            group.Description,
		PhotoURL:               group.PhotoURL,
		PhotoThumbURL:          group.PhotoThumbURL,
		OwnerUserID:            group.OwnerUserID,
		NotesRestrictedToStaff: group.NotesRestrictedToStaff,
		CreatedAt:              group.CreatedAt,
		Role:                   role,
		MemberCount:            memberCount,
	}
	if role == model.RoleAdmin {
		view.InviteToken = group.InviteToken
	}
	return view, nil
}

func (s *GroupService) ListMyGroups(ctx context.Context, userID string) ([]*model.MyGroup, error) {
	if userID == "" {
		return nil, ErrUnauthorized
	}

	groups, err := s.groups.ListMyGroups(ctx, userID)
	if err != nil {
		return nil, err
	}

	if groups == nil {
		return []*model.MyGroup{}, nil
	}
	return groups, nil
}

// MyOverview arma el payload de la vista principal (grupos + barra lateral).
// Los slices salen siempre vacíos y nunca nil para que el JSON sea [] y no null.
func (s *GroupService) MyOverview(ctx context.Context, userID string) (*model.MyOverview, error) {
	if userID == "" {
		return nil, ErrUnauthorized
	}
	cards, err := s.groups.ListMyGroupsDetailed(ctx, userID)
	if err != nil {
		return nil, err
	}
	ov := &model.MyOverview{
		UserID:  userID,
		Sidebar: model.OverviewSidebar{Groups: []model.SidebarGroup{}},
		Groups:  []model.GroupCard{},
	}
	for _, c := range cards {
		ov.Groups = append(ov.Groups, *c)
		ov.Sidebar.Groups = append(ov.Sidebar.Groups, model.SidebarGroup{GroupID: c.GroupID, Name: c.Name, Role: c.Role})
		if c.Role == model.RoleAdmin {
			ov.Stats.AdminGroupsCount++
		}
	}
	ov.Stats.GroupsCount = len(ov.Groups)
	return ov, nil
}

// MemberRole devuelve el rol del usuario en el grupo o ErrForbidden si no es
// miembro. Lo usan los payloads de vistas para exigir membresía.
func (s *GroupService) MemberRole(ctx context.Context, groupID, userID string) (string, error) {
	if userID == "" {
		return "", ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return "", ErrNotFound
	}
	role, err := s.groups.GetMemberRole(ctx, groupID, userID)
	if err != nil {
		return "", mapStoreErr(err)
	}
	return role, nil
}

func (s *GroupService) RegenerateInvite(ctx context.Context, groupID string, userID string) (string, error) {
	if userID == "" {
		return "", ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return "", ErrNotFound
	}
	token, err := s.groups.RegenerateInviteToken(ctx, groupID, userID)
	if err != nil {
		return "", mapStoreErr(err)
	}
	return token, nil
}

func (s *GroupService) JoinGroup(ctx context.Context, groupID string, inviteToken string, userID string) error {
	if userID == "" {
		return ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return ErrNotFound
	}
	// Un token mal formado nunca puede ser válido: evita que llegue a Postgres
	// como cast a uuid (500) y responde 404 como cualquier token inválido.
	if !utils.ValidateUUID(inviteToken) {
		return ErrInvalidInviteToken
	}
	if err := mapStoreErr(s.groups.JoinWithInviteToken(ctx, groupID, inviteToken, userID)); err != nil {
		return err
	}
	s.reconcileGroupPermissions(groupID)
	return nil
}

// JoinByInviteCode une al usuario a un grupo usando solo el código de
// invitación. El invite_token es un UUID aleatorio y UNIQUE en social.groups,
// así que identifica al grupo sin pedir además su id. Tras resolver el grupo
// se delega en JoinWithInviteToken, que vuelve a validar el token bajo el lock
// del grupo (rotación concurrente) y aplica el baneo: las reglas son las
// mismas que las de POST /groups/:id/join.
func (s *GroupService) JoinByInviteCode(ctx context.Context, code string, userID string) (*model.JoinResult, error) {
	if userID == "" {
		return nil, ErrUnauthorized
	}
	parsed, err := uuid.Parse(strings.TrimSpace(code))
	if err != nil {
		return nil, ErrInvalidInviteToken
	}
	token := parsed.String() // forma canónica en minúsculas
	group, err := s.groups.FindByInviteToken(ctx, token)
	if err != nil {
		return nil, err
	}
	if group == nil {
		return nil, ErrInvalidInviteToken
	}
	// Solo informativo (mensaje en la app); la inserción sigue siendo
	// idempotente aunque otra petición se adelante.
	wasMember, err := s.groups.IsMember(ctx, group.ID, userID)
	if err != nil {
		return nil, mapStoreErr(err)
	}
	if err := s.groups.JoinWithInviteToken(ctx, group.ID, token, userID); err != nil {
		return nil, mapStoreErr(err)
	}
	s.reconcileGroupPermissions(group.ID)
	return &model.JoinResult{GroupID: group.ID, Name: group.Name, AlreadyMember: wasMember}, nil
}

func (s *GroupService) ListMembers(ctx context.Context, groupID string, userID string) ([]*model.GroupMembership, error) {
	return s.ListMembersLimit(ctx, groupID, userID, 0)
}

// ListMembersLimit es ListMembers con un tope opcional para la vista previa
// de grupos. limit <= 0 devuelve todos; el tope se aplica antes de enriquecer
// con Identity para no resolver ni serializar fotos que no se van a mostrar.
func (s *GroupService) ListMembersLimit(ctx context.Context, groupID string, userID string, limit int) ([]*model.GroupMembership, error) {
	if userID == "" {
		return nil, ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return nil, ErrNotFound
	}

	isMember, err := s.groups.IsMember(ctx, groupID, userID)
	if err != nil {
		return nil, err
	}
	if !isMember {
		return nil, ErrForbidden
	}

	members, err := s.groups.ListMembersLimit(ctx, groupID, limit)
	if err != nil {
		return nil, mapStoreErr(err)
	}
	return members, nil
}

// ListMembersInternal lista miembros sin exigir membresía del solicitante.
// Solo para consumo servicio-a-servicio tras RequireInternalKey (tarea 3_5_4:
// checks is_admin/member de Notes). Grupo inexistente → ErrNotFound.
func (s *GroupService) ListMembersInternal(ctx context.Context, groupID string) ([]*model.GroupMembership, error) {
	if !utils.ValidateUUID(groupID) {
		return nil, ErrNotFound
	}
	members, err := s.groups.ListMembers(ctx, groupID)
	if err != nil {
		return nil, mapStoreErr(err)
	}
	if members == nil {
		members = []*model.GroupMembership{}
	}
	return members, nil
}

// ListMemberEmailsInternal resuelve los emails de los miembros para shares
// restricted de Notes. Fail-closed: sin directorio o con fallo de Identity
// devuelve error (Notes no debe calcular permisos sobre listas incompletas).
func (s *GroupService) ListMemberEmailsInternal(ctx context.Context, groupID string) ([]string, error) {
	members, err := s.ListMembersInternal(ctx, groupID)
	if err != nil {
		return nil, err
	}
	if s.users == nil {
		return nil, newServiceError(utils.ErrInternal)
	}
	ids := make([]string, 0, len(members))
	for _, m := range members {
		if m != nil && strings.TrimSpace(m.UserID) != "" {
			ids = append(ids, m.UserID)
		}
	}
	return s.users.LookupEmailsStrict(ctx, ids)
}

// ListMembersEnriched igual que ListMembers pero con display_name/email
// resueltos vía Identity cuando el directorio está configurado.
// Best-effort: si el directorio falla, devuelve miembros sin nombres
// (campos omitidos por omitempty, backward-compatible).
func (s *GroupService) ListMembersEnriched(ctx context.Context, groupID string, userID string) ([]model.MemberView, error) {
	return s.ListMembersEnrichedLimit(ctx, groupID, userID, 0)
}

// ListMembersEnrichedLimit aplica el tope antes del lookup a Identity. Se usa
// en la vista previa de grupos (p. ej. limit=3) para no traer miniaturas de
// todos los integrantes hasta que se abra la pestaña MIEMBROS.
func (s *GroupService) ListMembersEnrichedLimit(ctx context.Context, groupID string, userID string, limit int) ([]model.MemberView, error) {
	members, err := s.ListMembersLimit(ctx, groupID, userID, limit)
	if err != nil {
		return nil, err
	}
	return s.enrichMembers(ctx, members), nil
}

// GroupMembers lista los miembros enriquecidos sin exigir que quien consulta
// sea miembro: solo para llamadas servicio-a-servicio (gRPC con clave interna).
func (s *GroupService) GroupMembers(ctx context.Context, groupID string) ([]model.MemberView, error) {
	members, err := s.ListMembersInternal(ctx, groupID)
	if err != nil {
		return nil, err
	}
	return s.enrichMembers(ctx, members), nil
}

// MembershipRole devuelve el rol del usuario en el grupo, "" si no es miembro
// y ErrNotFound si el grupo no existe. Solo servicio-a-servicio.
func (s *GroupService) MembershipRole(ctx context.Context, groupID, userID string) (string, error) {
	if !utils.ValidateUUID(groupID) {
		return "", ErrNotFound
	}
	g, err := s.groups.GetByID(ctx, groupID)
	if err != nil {
		return "", err
	}
	if g == nil {
		return "", ErrNotFound
	}
	role, err := s.groups.GetMemberRole(ctx, groupID, userID)
	if err != nil {
		if err.Error() == "not_member" {
			return "", nil
		}
		return "", err
	}
	return role, nil
}

func (s *GroupService) enrichMembers(ctx context.Context, members []*model.GroupMembership) []model.MemberView {
	views := make([]model.MemberView, 0, len(members))
	if len(members) == 0 {
		return views
	}
	var names map[string]UserPublic
	if s.users != nil {
		ids := make([]string, 0, len(members))
		for _, m := range members {
			if m != nil {
				ids = append(ids, m.UserID)
			}
		}
		if got, derr := s.users.LookupUsers(ctx, ids); derr == nil {
			names = got
		}
	}
	for _, m := range members {
		if m == nil {
			continue
		}
		v := model.MemberView{
			ID:                      m.ID,
			GroupID:                 m.GroupID,
			UserID:                  m.UserID,
			Role:                    m.Role,
			JoinedAt:                m.JoinedAt,
			MemberPermissions:       m.MemberPermissions,
			MemberPermissionDenials: m.MemberPermissionDenials,
		}
		if p, ok := names[m.UserID]; ok {
			v.DisplayName = p.DisplayName
			v.PhotoThumbURL = p.PhotoThumbURL
			if p.PublicID != nil && strings.TrimSpace(*p.PublicID) != "" {
				v.PublicID = p.PublicID
			}
			if strings.TrimSpace(p.Email) != "" {
				v.Email = &p.Email
			}
		}
		views = append(views, v)
	}
	return views
}

// checkAdminAction valida los ids comunes a las acciones administrativas sobre
// un miembro (expulsar, banear, cambiar rol, transferir).
func checkAdminAction(groupID, adminID, targetUserID string) error {
	if adminID == "" {
		return ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return ErrNotFound
	}
	if !utils.ValidateUUID(targetUserID) {
		return ErrTargetNotFound
	}
	return nil
}

// KickMember expulsa a un miembro. Solo admins; no se puede expulsar a otro admin.
// Con cleanupSharedNotes pide a Notes retirar los apuntes del expulsado
// (best-effort, con el JWT del admin actor: Notes lo autoriza vía IsGroupAdmin).
func (s *GroupService) KickMember(ctx context.Context, groupID, adminID, targetUserID string, cleanupSharedNotes bool, token string) error {
	if err := checkAdminAction(groupID, adminID, targetUserID); err != nil {
		return err
	}
	if err := s.withTargetAccount(ctx, targetUserID, func() error {
		return mapStoreErr(s.groups.KickMember(ctx, groupID, adminID, targetUserID))
	}); err != nil {
		return err
	}
	s.removeFromChat(targetUserID, groupID)
	s.reconcileGroupPermissions(groupID)
	if cleanupSharedNotes {
		go s.unshareNotes(targetUserID, groupID, token)
	}
	return nil
}

// BanMember expulsa y bloquea el reingreso de un miembro. Solo admins.
// Limpieza en Notes igual que KickMember.
func (s *GroupService) BanMember(ctx context.Context, groupID, adminID, targetUserID string, cleanupSharedNotes bool, token string) error {
	if err := checkAdminAction(groupID, adminID, targetUserID); err != nil {
		return err
	}
	if err := s.withTargetAccount(ctx, targetUserID, func() error {
		return mapStoreErr(s.groups.BanMember(ctx, groupID, adminID, targetUserID))
	}); err != nil {
		return err
	}
	s.removeFromChat(targetUserID, groupID)
	s.reconcileGroupPermissions(groupID)
	if cleanupSharedNotes {
		go s.unshareNotes(targetUserID, groupID, token)
	}
	return nil
}

func (s *GroupService) ChangeRole(ctx context.Context, groupID, adminID, targetUserID, newRole string) error {
	if err := checkAdminAction(groupID, adminID, targetUserID); err != nil {
		return err
	}
	return s.withTargetAccount(ctx, targetUserID, func() error {
		return mapStoreErr(s.groups.ChangeMemberRole(ctx, groupID, adminID, targetUserID, newRole))
	})
}

// SetMemberPermissions delega (o retira) permisos a un miembro común: compartir
// apuntes, agendar reuniones y editar el kanban. Solo admins; no aplica a
// admins (ya pueden todo) ni a uno mismo.
func (s *GroupService) SetMemberPermissions(ctx context.Context, groupID, adminID, targetUserID string, upd model.MemberPermissionsUpdate) (model.MemberPermissions, error) {
	if err := checkAdminAction(groupID, adminID, targetUserID); err != nil {
		return model.MemberPermissions{}, err
	}
	if upd.CanShareNotes == nil && upd.CanCreateMeetings == nil && upd.CanEditKanban == nil {
		return model.MemberPermissions{}, newServiceError(utils.ErrInvalidPermissions)
	}
	var out model.MemberPermissions
	err := s.withTargetAccount(ctx, targetUserID, func() error {
		perms, err := s.groups.SetMemberPermissions(ctx, groupID, adminID, targetUserID, upd)
		out = perms
		return mapStoreErr(err)
	})
	return out, err
}

// GetMemberDefaults devuelve los permisos habilitados para todos los miembros.
// Lo puede consultar cualquier miembro del grupo.
func (s *GroupService) GetMemberDefaults(ctx context.Context, groupID, userID string) (model.MemberPermissions, error) {
	if userID == "" {
		return model.MemberPermissions{}, ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return model.MemberPermissions{}, ErrNotFound
	}
	if _, err := s.groups.GetMemberRole(ctx, groupID, userID); err != nil {
		return model.MemberPermissions{}, mapStoreErr(err)
	}
	perms, err := s.groups.GetMemberDefaults(ctx, groupID)
	return perms, mapStoreErr(err)
}

// GetMemberDefaultsInternal es la versión servicio-a-servicio (sin membresía
// del solicitante): la usa el endpoint interno que consume Notes.
func (s *GroupService) GetMemberDefaultsInternal(ctx context.Context, groupID string) (model.MemberPermissions, error) {
	if !utils.ValidateUUID(groupID) {
		return model.MemberPermissions{}, ErrNotFound
	}
	perms, err := s.groups.GetMemberDefaults(ctx, groupID)
	return perms, mapStoreErr(err)
}

// SetMemberDefaults habilita o retira, para TODOS los miembros del grupo, los
// permisos de compartir apuntes, agendar reuniones y editar el kanban. Solo
// admins. Los campos nil no se modifican.
func (s *GroupService) SetMemberDefaults(ctx context.Context, groupID, adminID string, upd model.MemberPermissionsUpdate) (model.MemberPermissions, error) {
	if adminID == "" {
		return model.MemberPermissions{}, ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return model.MemberPermissions{}, ErrNotFound
	}
	if upd.CanShareNotes == nil && upd.CanCreateMeetings == nil && upd.CanEditKanban == nil {
		return model.MemberPermissions{}, newServiceError(utils.ErrInvalidPermissions)
	}
	perms, err := s.groups.SetMemberDefaults(ctx, groupID, adminID, upd)
	return perms, mapStoreErr(err)
}

func (s *GroupService) TransferAdmin(ctx context.Context, groupID, currentAdminID, newAdminID string) error {
	if err := checkAdminAction(groupID, currentAdminID, newAdminID); err != nil {
		return err
	}
	return s.withTargetAccount(ctx, newAdminID, func() error {
		return mapStoreErr(s.groups.TransferAdmin(ctx, groupID, currentAdminID, newAdminID))
	})
}

// UpdateGroup modifica nombre, descripción y foto del grupo. Solo admins.
func (s *GroupService) UpdateGroup(ctx context.Context, groupID, userID string, update model.GroupUpdate) (*model.Group, error) {
	if userID == "" {
		return nil, ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return nil, ErrNotFound
	}

	update.Name = utils.NormalizeName(update.Name)
	if err := validateName(update.Name); err != nil {
		return nil, err
	}

	if update.Description != nil {
		trimmed := strings.TrimSpace(*update.Description)
		if trimmed == "" {
			update.Description = nil
		} else {
			update.Description = &trimmed
		}
	}

	// photo_url: "" borra la foto; si cambia sin mandar miniatura, se borra
	// la miniatura anterior para no dejar un recorte viejo.
	if update.UpdatePhotoURL {
		v := ""
		if update.PhotoURL != nil {
			v = strings.TrimSpace(*update.PhotoURL)
		}
		if !validGroupPhotoURL(v, maxGroupPhotoDataURLLen) {
			return nil, newServiceError(utils.ErrInvalidPhotoURL)
		}
		update.PhotoURL = nil
		if v != "" {
			update.PhotoURL = &v
		}
		if !update.UpdatePhotoThumb {
			update.UpdatePhotoThumb = true
			update.PhotoThumbURL = nil
		}
	}
	if update.UpdatePhotoThumb {
		v := ""
		if update.PhotoThumbURL != nil {
			v = strings.TrimSpace(*update.PhotoThumbURL)
		}
		if !validGroupPhotoURL(v, maxGroupPhotoThumbDataURLLen) {
			return nil, newServiceError(utils.ErrInvalidPhotoThumbURL)
		}
		update.PhotoThumbURL = nil
		if v != "" {
			update.PhotoThumbURL = &v
		}
	}

	group, err := s.groups.UpdateGroup(ctx, groupID, userID, update)
	if err != nil {
		return nil, mapStoreErr(err)
	}
	return group, nil
}

// LeaveGroup realiza la salida y sucesión atómicas antes del cleanup best-effort.
func (s *GroupService) LeaveGroup(ctx context.Context, groupID string, userID string, cleanupSharedNotes bool, token string) error {
	if userID == "" {
		return ErrUnauthorized
	}
	if !utils.ValidateUUID(groupID) {
		return ErrNotFound
	}
	if _, err := s.groups.LeaveGroup(ctx, groupID, userID); err != nil {
		return mapStoreErr(err)
	}
	s.removeFromChat(userID, groupID)
	s.reconcileGroupPermissions(groupID)
	if cleanupSharedNotes {
		go s.unshareNotes(userID, groupID, token)
	}
	return nil
}

// unshareNotes pide a Notes retirar los apuntes que el usuario compartió en el
// grupo. Best-effort: un fallo solo se registra.
//
// Durante la migración el transporte primario es gRPC
// (notes.v1.NotesService/UnshareAll con x-internal-key); si la conexión gRPC
// falla, cae al HTTP POST /notes/unshare-all reenviando el JWT del usuario,
// mientras Notes siga sirviendo ambos (dual-serve).
func (s *GroupService) unshareNotes(userID, groupID, token string) {
	if s.unsharer != nil {
		ctx, cancel := context.WithTimeout(context.Background(), notesUnshareTimeout)
		err := s.unsharer.UnshareAll(ctx, userID, groupID)
		cancel()
		if err == nil {
			return
		}
		log.Printf("social: unshare-all gRPC falló, reintentando por HTTP: %v", err)
	}
	s.unshareNotesHTTP(userID, groupID, token)
}

// unshareNotesHTTP es el transporte legacy de limpieza a Notes (endpoint HTTP
// POST /notes/unshare-all, deprecado). Se mantiene solo como fallback
// controlado durante la migración a gRPC; reenvía el JWT del usuario para
// pasar el middleware de Notes.
func (s *GroupService) unshareNotesHTTP(userID, groupID, token string) {
	payload, err := json.Marshal(map[string]string{"user_id": userID, "group_id": groupID})
	if err != nil {
		return
	}
	req, err := http.NewRequest(http.MethodPost, s.notesBaseURL+"/notes/unshare-all", bytes.NewReader(payload))
	if err != nil {
		log.Printf("social: error armando notes/unshare-all: %v", err)
		return
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := (&http.Client{Timeout: notesUnshareTimeout}).Do(req)
	if err != nil {
		log.Printf("social: error llamando a notes/unshare-all: %v", err)
		return
	}
	resp.Body.Close()
}

// HandleAccountDeletion aplica la sucesión automática de admin cuando el
// usuario elimina su cuenta: en cada grupo donde es el único admin se promueve
// al miembro más antiguo; si era el último miembro, el grupo se elimina.
// Es idempotente: sin membresías restantes no hace nada.
// Con token (JWT vigente reenviado por Identity vía gRPC, tarea 3_5_7) pide
// además a Notes retirar los apuntes del usuario en CADA grupo afectado
// (best-effort, caller == user). Sin token solo hace sucesión.
func (s *GroupService) HandleAccountDeletion(ctx context.Context, userID string, token string) ([]model.SuccessionResult, error) {
	if userID == "" {
		return nil, ErrUnauthorized
	}
	results, err := s.groups.HandleAccountDeletion(ctx, userID)
	// El repositorio confirma por grupo: incluso con error parcial hay que
	// limpiar los grupos completados, que no aparecerán en el reintento.
	for _, r := range results {
		switch {
		case r.PromotedUserID != nil:
			log.Printf("social: grupo %s: admin %s eliminó su cuenta, se promovió a %s", r.GroupID, userID, *r.PromotedUserID)
		case r.GroupDeleted:
			log.Printf("social: grupo %s eliminado: %s era el último miembro", r.GroupID, userID)
		}
		s.removeFromChat(userID, r.GroupID)
		s.reconcileGroupPermissions(r.GroupID)
		if strings.TrimSpace(token) != "" {
			go s.unshareNotes(userID, r.GroupID, token)
		}
	}
	if results == nil {
		results = []model.SuccessionResult{}
	}
	return results, err
}

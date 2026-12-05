package service

import (
	"context"
	"errors"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/repository/sqlc"
)

var (
	ErrMeetingNotFound     = errors.New("meeting not found")
	ErrScheduledAtRequired = errors.New("scheduled_at is required")
	ErrInvalidScheduledAt  = errors.New("invalid scheduled_at: must be RFC3339 (e.g. 2026-09-20T15:00:00Z)")
	// ErrInvalidAttendeeEmail exige emails válidos en attendees (regla: invitados por email).
	ErrInvalidAttendeeEmail = errors.New("invalid attendee email")
	// ErrTooManyAttendees acota la lista (Google acepta cientos; 50 es margen sano).
	ErrTooManyAttendees = errors.New("too many attendees: max 50")
	// ErrInvalidMeetingLink exige http/https válido en el enlace/sala (opcional).
	ErrInvalidMeetingLink = errors.New("invalid link: must be an http(s) URL (max 1000 characters)")
)

// maxAttendees acota los invitados por reunión.
const maxAttendees = 50

var attendeeEmailRegex = regexp.MustCompile(`^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$`)

// parseAttendees normaliza la lista de invitados: trim, lowercase, dedupe,
// descarta vacíos. Valida formato y tope; el orden original se conserva.
func parseAttendees(raw []string) ([]string, error) {
	seen := map[string]struct{}{}
	out := []string{}
	for _, r := range raw {
		email := strings.ToLower(strings.TrimSpace(r))
		if email == "" {
			continue
		}
		if len(email) > 255 || !attendeeEmailRegex.MatchString(email) {
			return nil, ErrInvalidAttendeeEmail
		}
		if _, ok := seen[email]; ok {
			continue
		}
		seen[email] = struct{}{}
		out = append(out, email)
	}
	if len(out) > maxAttendees {
		return nil, ErrTooManyAttendees
	}
	return out, nil
}

// MeetingCreatedNotifier dispara integraciones best-effort al agendar una reunión
// (Google Calendar, Discord, Stream). Un fallo aquí nunca revierte la reunión
// ya persistida — ver agentMain.md §2.4 y agentApiContract.md §5.
type MeetingCreatedNotifier interface {
	OnMeetingCreated(ctx context.Context, meeting sqlc.SocialMeeting)
}

type NoopMeetingCreatedNotifier struct{}

func (NoopMeetingCreatedNotifier) OnMeetingCreated(ctx context.Context, meeting sqlc.SocialMeeting) {}

// MeetingRepo es la porción de persistencia que usa MeetingService.
// *repository.MeetingRepository es la implementación real (Postgres);
// MemoryMeetingStore, la de tests. La costura permite probar el servicio
// y los flujos con notifiers sin base de datos.
type MeetingRepo interface {
	GetGroupByID(ctx context.Context, id pgtype.UUID) (sqlc.SocialGroup, error)
	IsMember(ctx context.Context, groupID, userID pgtype.UUID) (bool, error)
	GetMemberRole(ctx context.Context, groupID, userID pgtype.UUID) (string, error)
	GetMemberPermissions(ctx context.Context, groupID, userID pgtype.UUID) (model.MemberPermissions, error)
	CreateMeetingWithNotifications(ctx context.Context, arg sqlc.CreateMeetingParams, attendeeEmails []string) (sqlc.SocialMeeting, error)
	ListMeetingsByGroup(ctx context.Context, groupID pgtype.UUID) ([]sqlc.SocialMeeting, error)
}

type MeetingService struct {
	repo     MeetingRepo
	notifier MeetingCreatedNotifier
}

func NewMeetingService(repo MeetingRepo, notifier MeetingCreatedNotifier) *MeetingService {
	if notifier == nil {
		notifier = NoopMeetingCreatedNotifier{}
	}
	return &MeetingService{repo: repo, notifier: notifier}
}

func parseMeetingUserUUID(userID string) (pgtype.UUID, error) {
	var uid pgtype.UUID
	if _, err := uuid.Parse(strings.TrimSpace(userID)); err != nil {
		return uid, ErrInvalidUserID
	}
	if err := uid.Scan(strings.TrimSpace(userID)); err != nil {
		return uid, ErrInvalidUserID
	}
	return uid, nil
}

func parseScheduledAt(raw string) (pgtype.Timestamptz, error) {
	var ts pgtype.Timestamptz
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ts, ErrScheduledAtRequired
	}
	layouts := []string{
		time.RFC3339Nano,
		time.RFC3339,
		"2006-01-02T15:04:05",
		"2006-01-02 15:04:05",
		"2006-01-02",
	}
	var t time.Time
	var err error
	for _, layout := range layouts {
		if t, err = time.Parse(layout, raw); err == nil {
			if err := ts.Scan(t); err != nil {
				return ts, ErrInvalidScheduledAt
			}
			return ts, nil
		}
	}
	return ts, ErrInvalidScheduledAt
}

func parseMeetingDescription(description *string) pgtype.Text {
	var d pgtype.Text
	if description == nil {
		return d
	}
	trimmed := strings.TrimSpace(*description)
	if trimmed == "" {
		return d
	}
	if err := d.Scan(trimmed); err != nil {
		return pgtype.Text{}
	}
	return d
}

// parseMeetingLink valida y normaliza el enlace/sala de la reunión (opcional).
// Solo se aceptan URLs http/https; vacío se guarda como NULL.
func parseMeetingLink(link *string) (pgtype.Text, error) {
	var l pgtype.Text
	if link == nil {
		return l, nil
	}
	trimmed := strings.TrimSpace(*link)
	if trimmed == "" {
		return l, nil
	}
	if len(trimmed) > 1000 {
		return l, ErrInvalidMeetingLink
	}
	u, err := url.Parse(trimmed)
	if err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
		return l, ErrInvalidMeetingLink
	}
	if err := l.Scan(trimmed); err != nil {
		return l, ErrInvalidMeetingLink
	}
	return l, nil
}

func (s *MeetingService) requireMeetingGroup(ctx context.Context, gid pgtype.UUID) error {
	if _, err := s.repo.GetGroupByID(ctx, gid); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrGroupNotFound
		}
		return err
	}
	return nil
}

func (s *MeetingService) requireMembership(ctx context.Context, gid, uid pgtype.UUID) error {
	isMember, err := s.repo.IsMember(ctx, gid, uid)
	if err != nil {
		return err
	}
	if !isMember {
		return ErrForbidden
	}
	return nil
}

// CreateMeeting agenda una reunión: creación local síncrona + notificaciones
// in-app a los miembros (excepto el creador). Las integraciones externas se
// disparan en background y son best-effort.
func (s *MeetingService) CreateMeeting(ctx context.Context, groupID, userID, title string, description *string, link *string, scheduledAt string, notifyDiscord *bool, attendees []string) (sqlc.SocialMeeting, error) {
	title, err := validateTitle(title)
	if err != nil {
		return sqlc.SocialMeeting{}, err
	}
	scheduled, err := parseScheduledAt(scheduledAt)
	if err != nil {
		return sqlc.SocialMeeting{}, err
	}
	emails, err := parseAttendees(attendees)
	if err != nil {
		return sqlc.SocialMeeting{}, err
	}
	meetingLink, err := parseMeetingLink(link)
	if err != nil {
		return sqlc.SocialMeeting{}, err
	}
	gid, err := parseGroupUUID(groupID)
	if err != nil {
		return sqlc.SocialMeeting{}, err
	}
	uid, err := parseMeetingUserUUID(userID)
	if err != nil {
		return sqlc.SocialMeeting{}, err
	}

	notify := true
	if notifyDiscord != nil {
		notify = *notifyDiscord
	}

	if err := s.requireMeetingGroup(ctx, gid); err != nil {
		return sqlc.SocialMeeting{}, err
	}
	// Política: agendan los admins y los miembros a quienes un admin delegó
	// el permiso can_create_meetings.
	role, err := s.repo.GetMemberRole(ctx, gid, uid)
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return sqlc.SocialMeeting{}, ErrForbidden
		}
		return sqlc.SocialMeeting{}, err
	}
	if role != model.RoleAdmin {
		perms, err := s.repo.GetMemberPermissions(ctx, gid, uid)
		if err != nil {
			if errors.Is(err, pgx.ErrNoRows) {
				return sqlc.SocialMeeting{}, ErrForbidden
			}
			return sqlc.SocialMeeting{}, err
		}
		if !perms.CanCreateMeetings {
			return sqlc.SocialMeeting{}, ErrForbidden
		}
	}

	meeting, err := s.repo.CreateMeetingWithNotifications(ctx, sqlc.CreateMeetingParams{
		GroupID:         gid,
		Title:           title,
		Description:     parseMeetingDescription(description),
		Link:            meetingLink,
		ScheduledAt:     scheduled,
		CreatedByUserID: uid,
		NotifyDiscord:   notify,
	}, emails)
	if err != nil {
		return sqlc.SocialMeeting{}, err
	}

	GoBestEffort("meetings", func(ctx context.Context) {
		s.notifier.OnMeetingCreated(ctx, meeting)
	})

	return meeting, nil
}

// ListUpcomingMeetings devuelve las reuniones del grupo con scheduled_at >= now,
// en orden cronológico. Solo para miembros.
func (s *MeetingService) ListUpcomingMeetings(ctx context.Context, groupID, userID string, now time.Time) ([]sqlc.SocialMeeting, error) {
	return s.listMeetingsWhere(ctx, groupID, userID, func(at time.Time) bool {
		return !at.Before(now)
	})
}

// ListMeetingsInRange lista las reuniones del grupo con scheduled_at en
// [from, to), en orden cronológico, incluidas las pasadas (vista mensual
// del horario, 5_4_1). Mismas reglas de acceso que ListUpcomingMeetings.
// El rango lo valida el handler.
func (s *MeetingService) ListMeetingsInRange(ctx context.Context, groupID, userID string, from, to time.Time) ([]sqlc.SocialMeeting, error) {
	return s.listMeetingsWhere(ctx, groupID, userID, func(at time.Time) bool {
		return !at.Before(from) && at.Before(to)
	})
}

// listMeetingsWhere exige grupo existente y membresía, y filtra las
// reuniones con fecha según keep (las sin fecha nunca se listan).
func (s *MeetingService) listMeetingsWhere(ctx context.Context, groupID, userID string, keep func(time.Time) bool) ([]sqlc.SocialMeeting, error) {
	gid, err := parseGroupUUID(groupID)
	if err != nil {
		return nil, err
	}
	uid, err := parseMeetingUserUUID(userID)
	if err != nil {
		return nil, err
	}
	if err := s.requireMeetingGroup(ctx, gid); err != nil {
		return nil, err
	}
	if err := s.requireMembership(ctx, gid, uid); err != nil {
		return nil, err
	}
	all, err := s.repo.ListMeetingsByGroup(ctx, gid)
	if err != nil {
		return nil, err
	}
	out := make([]sqlc.SocialMeeting, 0, len(all))
	for _, m := range all {
		if m.ScheduledAt.Valid && keep(m.ScheduledAt.Time) {
			out = append(out, m)
		}
	}
	// Orden cronológico garantizado aunque el store no ordene (el SQL ya
	// trae ORDER BY scheduled_at; el store en memoria no).
	sort.SliceStable(out, func(i, j int) bool {
		return out[i].ScheduledAt.Time.Before(out[j].ScheduledAt.Time)
	})
	return out, nil
}

package http

import (
	"errors"
	"log"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/repository/sqlc"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/service"
)

type MeetingHandler struct {
	svc *service.MeetingService
}

func NewMeetingHandler(svc *service.MeetingService) *MeetingHandler {
	return &MeetingHandler{svc: svc}
}

// POST /groups/{id}/meetings — contrato: agentApiContract.md sección 5
// Body: {title, description?, link?, scheduled_at} → 201 {meeting_id}
type CreateMeetingRequest struct {
	Title         string   `json:"title" binding:"required,max=300"`
	Description   *string  `json:"description"`
	Link          *string  `json:"link" binding:"omitempty,max=1000"`
	ScheduledAt   string   `json:"scheduled_at" binding:"required"`
	NotifyDiscord *bool    `json:"notify_discord"`
	Attendees     []string `json:"attendees"`
}

func (h *MeetingHandler) CreateMeeting(c *gin.Context) {
	groupID := strings.TrimSpace(c.Param("id"))
	if groupID == "" {
		fail(c, "CreateMeeting", http.StatusBadRequest, "invalid_group_id", "group ID is required")
		return
	}
	if _, err := uuid.Parse(groupID); err != nil {
		fail(c, "CreateMeeting", http.StatusBadRequest, "invalid_group_id", "invalid group ID format")
		return
	}

	var req CreateMeetingRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		fail(c, "CreateMeeting", http.StatusBadRequest, "invalid_body", err.Error())
		return
	}

	userID, ok := middleware.GetUserID(c)
	if !ok {
		fail(c, "CreateMeeting", http.StatusUnauthorized, "unauthorized", "unauthorized")
		return
	}

	meeting, err := h.svc.CreateMeeting(
		c.Request.Context(),
		groupID,
		userID,
		req.Title,
		req.Description,
		req.Link,
		req.ScheduledAt,
		req.NotifyDiscord,
		req.Attendees,
	)
	if err != nil {
		switch {
		case errors.Is(err, service.ErrGroupNotFound):
			fail(c, "CreateMeeting", http.StatusNotFound, "group_not_found", "group not found")
		case errors.Is(err, service.ErrForbidden):
			fail(c, "CreateMeeting", http.StatusForbidden, "forbidden", "you must be a member of the group")
		case errors.Is(err, service.ErrInvalidGroupID):
			fail(c, "CreateMeeting", http.StatusBadRequest, "invalid_group_id", err.Error())
		case errors.Is(err, service.ErrInvalidUserID):
			fail(c, "CreateMeeting", http.StatusBadRequest, "invalid_user_id", err.Error())
		case errors.Is(err, service.ErrInvalidTitle),
			errors.Is(err, service.ErrTitleTooLong),
			errors.Is(err, service.ErrScheduledAtRequired),
			errors.Is(err, service.ErrInvalidScheduledAt),
			errors.Is(err, service.ErrInvalidAttendeeEmail),
			errors.Is(err, service.ErrTooManyAttendees),
			errors.Is(err, service.ErrInvalidMeetingLink):
			fail(c, "CreateMeeting", http.StatusBadRequest, "invalid_body", err.Error())
		default:
			log.Printf("CreateMeeting internal error: %v", err)
			fail(c, "CreateMeeting", http.StatusInternalServerError, "internal", "could not create meeting")
		}
		return
	}

	// Contrato: 201 {meeting_id}
	logOp(c, "CreateMeeting", http.StatusCreated, "meeting_id="+uuidToString(meeting.ID))
	c.JSON(http.StatusCreated, gin.H{
		"meeting_id": uuidToString(meeting.ID),
	})
}

// maxMeetingRange acota ?from&to: un mes con semanas completas a cada lado
// cabe holgado (vista mensual del horario, 5_4_1).
const maxMeetingRange = 62 * 24 * time.Hour

// meetingQuery es la ventana pedida en GET /groups/{id}/meetings.
type meetingQuery struct {
	from, to time.Time
	hasTo    bool
}

// parseMeetingQuery lee ?from y ?to (RFC3339, con o sin fracción de
// segundo, p. ej. el toIso8601String() en UTC del front):
//   - ninguno: desde ahora, sin límite (próximas reuniones, 3_5_14).
//   - solo from: desde from, sin límite (vista mensual de Development).
//   - from y to: [from, to), máximo 62 días.
//   - solo to: error, el rango no tiene inicio.
//
// Devuelve el código de error (invalid_from, invalid_to o invalid_range) y
// su detalle cuando la consulta no es válida.
func parseMeetingQuery(c *gin.Context, now time.Time) (q meetingQuery, code, msg string) {
	rawFrom := strings.TrimSpace(c.Query("from"))
	rawTo := strings.TrimSpace(c.Query("to"))
	q.from = now
	if rawFrom != "" {
		from, err := time.Parse(time.RFC3339Nano, rawFrom)
		if err != nil {
			return q, "invalid_from", "from must be an RFC3339 timestamp"
		}
		q.from = from
	}
	if rawTo == "" {
		return q, "", ""
	}
	if rawFrom == "" {
		return q, "invalid_range", "to requires from"
	}
	to, err := time.Parse(time.RFC3339Nano, rawTo)
	if err != nil {
		return q, "invalid_to", "to must be an RFC3339 timestamp"
	}
	if !q.from.Before(to) {
		return q, "invalid_range", "from must be before to"
	}
	if to.Sub(q.from) > maxMeetingRange {
		return q, "invalid_range", "range must not exceed 62 days"
	}
	q.to, q.hasTo = to, true
	return q, "", ""
}

// ListMeetings maneja GET /groups/{id}/meetings. Solo miembros, en orden
// cronológico, 200 {data: [...]}. Ventana según parseMeetingQuery:
// sin query = próximas (scheduled_at >= now, 3_5_14); ?from = desde from
// sin límite; ?from&to = [from, to) hasta 62 días (5_4_1). 400
// invalid_from / invalid_to / invalid_range si la consulta no es válida.
func (h *MeetingHandler) ListMeetings(c *gin.Context) {
	groupID := strings.TrimSpace(c.Param("id"))
	if _, err := uuid.Parse(groupID); err != nil {
		fail(c, "ListMeetings", http.StatusBadRequest, "invalid_group_id", "invalid group ID format")
		return
	}
	userID, ok := middleware.GetUserID(c)
	if !ok {
		fail(c, "ListMeetings", http.StatusUnauthorized, "unauthorized", "unauthorized")
		return
	}
	q, code, msg := parseMeetingQuery(c, time.Now())
	if code != "" {
		fail(c, "ListMeetings", http.StatusBadRequest, code, msg)
		return
	}
	var meetings []sqlc.SocialMeeting
	var err error
	if q.hasTo {
		meetings, err = h.svc.ListMeetingsInRange(c.Request.Context(), groupID, userID, q.from, q.to)
	} else {
		meetings, err = h.svc.ListUpcomingMeetings(c.Request.Context(), groupID, userID, q.from)
	}
	if err != nil {
		switch {
		case errors.Is(err, service.ErrGroupNotFound):
			fail(c, "ListMeetings", http.StatusNotFound, "group_not_found", "group not found")
		case errors.Is(err, service.ErrForbidden):
			fail(c, "ListMeetings", http.StatusForbidden, "forbidden", "you must be a member of the group")
		case errors.Is(err, service.ErrInvalidGroupID):
			fail(c, "ListMeetings", http.StatusBadRequest, "invalid_group_id", err.Error())
		case errors.Is(err, service.ErrInvalidUserID):
			fail(c, "ListMeetings", http.StatusBadRequest, "invalid_user_id", err.Error())
		default:
			log.Printf("ListMeetings internal error: %v", err)
			fail(c, "ListMeetings", http.StatusInternalServerError, "internal", "could not list meetings")
		}
		return
	}
	data := make([]gin.H, 0, len(meetings))
	for _, m := range meetings {
		var desc *string
		if m.Description.Valid {
			s := m.Description.String
			desc = &s
		}
		var link *string
		if m.Link.Valid {
			s := m.Link.String
			link = &s
		}
		var scheduled string
		if m.ScheduledAt.Valid {
			scheduled = m.ScheduledAt.Time.UTC().Format(time.RFC3339)
		}
		data = append(data, gin.H{
			"id":           uuidToString(m.ID),
			"group_id":     uuidToString(m.GroupID),
			"title":        m.Title,
			"description":  desc,
			"link":         link,
			"scheduled_at": scheduled,
			"created_by":   uuidToString(m.CreatedByUserID),
		})
	}
	logOp(c, "ListMeetings", http.StatusOK, "")
	c.JSON(http.StatusOK, gin.H{"data": data})
}

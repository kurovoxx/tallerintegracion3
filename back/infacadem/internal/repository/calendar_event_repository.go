package repository

import (
	"context"
	"errors"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
)

type CalendarEventRepository struct {
	pool *pgxpool.Pool
}

func NewCalendarEventRepository(pool *pgxpool.Pool) *CalendarEventRepository {
	return &CalendarEventRepository{pool: pool}
}

const calendarEventColumns = `id, title, event_type, event_date::text, description, created_at, updated_at`

func scanCalendarEvent(row pgx.Row) (*model.CalendarEvent, error) {
	var event model.CalendarEvent
	if err := row.Scan(
		&event.ID,
		&event.Title,
		&event.Type,
		&event.EventDate,
		&event.Description,
		&event.CreatedAt,
		&event.UpdatedAt,
	); err != nil {
		return nil, err
	}
	return &event, nil
}

func (r *CalendarEventRepository) Create(
	ctx context.Context,
	userID, title, eventType, eventDate string,
	description *string,
) (*model.CalendarEvent, error) {
	event, err := scanCalendarEvent(r.pool.QueryRow(ctx, `
		INSERT INTO academic.calendar_events (
			user_id, title, event_type, event_date, description
		)
		VALUES ($1::uuid, $2, $3, $4::date, $5)
		RETURNING `+calendarEventColumns,
		userID, title, eventType, eventDate, description,
	))
	if err != nil {
		return nil, fmt.Errorf("create calendar event: %w", err)
	}
	return event, nil
}

func (r *CalendarEventRepository) ListByUser(
	ctx context.Context,
	userID string,
	from *string,
) ([]model.CalendarEvent, error) {
	rows, err := r.pool.Query(ctx, `
		SELECT `+calendarEventColumns+`
		FROM academic.calendar_events
		WHERE user_id = $1::uuid
		  AND ($2::date IS NULL OR event_date >= $2::date)
		ORDER BY event_date ASC, created_at ASC
	`, userID, from)
	if err != nil {
		return nil, fmt.Errorf("list calendar events: %w", err)
	}
	defer rows.Close()

	events := make([]model.CalendarEvent, 0)
	for rows.Next() {
		event, err := scanCalendarEvent(rows)
		if err != nil {
			return nil, fmt.Errorf("scan calendar event: %w", err)
		}
		events = append(events, *event)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("list calendar events: %w", err)
	}
	return events, nil
}

type CalendarEventPatch struct {
	Title            *string
	Type             *string
	EventDate        *string
	Description      *string
	ClearDescription bool
}

func (r *CalendarEventRepository) Update(
	ctx context.Context,
	id, userID string,
	patch CalendarEventPatch,
) (*model.CalendarEvent, error) {
	set := make([]string, 0, 4)
	args := []any{id, userID}
	add := func(expression string, value any) {
		args = append(args, value)
		set = append(set, fmt.Sprintf(expression, len(args)))
	}
	if patch.Title != nil {
		add("title = $%d", *patch.Title)
	}
	if patch.Type != nil {
		add("event_type = $%d", *patch.Type)
	}
	if patch.EventDate != nil {
		add("event_date = $%d::date", *patch.EventDate)
	}
	if patch.ClearDescription {
		set = append(set, "description = NULL")
	} else if patch.Description != nil {
		add("description = $%d", *patch.Description)
	}
	if len(set) == 0 {
		return nil, fmt.Errorf("no calendar event fields to update")
	}
	set = append(set, "updated_at = now()")
	query := fmt.Sprintf(`
		UPDATE academic.calendar_events e
		SET %s
		WHERE e.id = $1::uuid AND e.user_id = $2::uuid
		RETURNING e.id, e.title, e.event_type, e.event_date::text,
		          e.description, e.created_at, e.updated_at
	`, joinSet(set))
	event, err := scanCalendarEvent(r.pool.QueryRow(ctx, query, args...))
	if err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("update calendar event: %w", err)
	}
	return event, nil
}

func (r *CalendarEventRepository) Delete(
	ctx context.Context,
	id, userID string,
) (bool, error) {
	tag, err := r.pool.Exec(ctx, `
		DELETE FROM academic.calendar_events
		WHERE id = $1::uuid AND user_id = $2::uuid
	`, id, userID)
	if err != nil {
		return false, fmt.Errorf("delete calendar event: %w", err)
	}
	return tag.RowsAffected() > 0, nil
}

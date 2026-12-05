package service

import (
	"context"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/utils"
)

const maxCalendarEventDescriptionLength = 2000

type CalendarEventStore interface {
	Create(ctx context.Context, userID, title, eventType, eventDate string, description *string) (*model.CalendarEvent, error)
	ListByUser(ctx context.Context, userID string, from *string) ([]model.CalendarEvent, error)
	Update(ctx context.Context, id, userID string, patch repository.CalendarEventPatch) (*model.CalendarEvent, error)
	Delete(ctx context.Context, id, userID string) (bool, error)
}

type CalendarEventInput struct {
	Title       *string
	Type        *string
	EventDate   *string
	Description *string
}

type CalendarEventService struct {
	repo CalendarEventStore
}

func NewCalendarEventService(repo CalendarEventStore) *CalendarEventService {
	return &CalendarEventService{repo: repo}
}

func validateCalendarEventDate(raw string) (string, error) {
	date := strings.TrimSpace(raw)
	if _, err := time.Parse(time.DateOnly, date); err != nil {
		return "", NewServiceError(utils.ErrInvalidDate)
	}
	return date, nil
}

func validateCalendarEventType(raw string) (string, error) {
	eventType := strings.TrimSpace(raw)
	switch eventType {
	case "delivery", "exam", "reminder", "other":
		return eventType, nil
	default:
		return "", &ServiceError{
			Code:    utils.ErrBadRequest,
			Message: "type debe ser delivery, exam, reminder u other",
		}
	}
}

func validateCalendarEventTitle(raw string) (string, error) {
	title := strings.TrimSpace(raw)
	if title == "" || utf8.RuneCountInString(title) > 200 {
		return "", NewServiceError(utils.ErrInvalidName)
	}
	return title, nil
}

func cleanCalendarEventDescription(raw *string) (*string, error) {
	if raw == nil {
		return nil, nil
	}
	description := strings.TrimSpace(*raw)
	if utf8.RuneCountInString(description) > maxCalendarEventDescriptionLength {
		return nil, &ServiceError{
			Code:    utils.ErrBadRequest,
			Message: "description debe tener como máximo 2000 caracteres",
		}
	}
	if description == "" {
		return nil, nil
	}
	return &description, nil
}

func (s *CalendarEventService) Create(
	ctx context.Context,
	userID string,
	in CalendarEventInput,
) (*model.CalendarEvent, error) {
	if err := requireUser(userID); err != nil {
		return nil, err
	}
	if in.Title == nil {
		return nil, NewServiceError(utils.ErrInvalidName)
	}
	title, err := validateCalendarEventTitle(*in.Title)
	if err != nil {
		return nil, err
	}
	if in.Type == nil {
		return nil, &ServiceError{
			Code:    utils.ErrBadRequest,
			Message: "type es obligatorio",
		}
	}
	eventType, err := validateCalendarEventType(*in.Type)
	if err != nil {
		return nil, err
	}
	if in.EventDate == nil {
		return nil, NewServiceError(utils.ErrInvalidDate)
	}
	eventDate, err := validateCalendarEventDate(*in.EventDate)
	if err != nil {
		return nil, err
	}
	description, err := cleanCalendarEventDescription(in.Description)
	if err != nil {
		return nil, err
	}
	return s.repo.Create(ctx, strings.TrimSpace(userID), title, eventType, eventDate, description)
}

func (s *CalendarEventService) List(
	ctx context.Context,
	userID, from string,
) ([]model.CalendarEvent, error) {
	if err := requireUser(userID); err != nil {
		return nil, err
	}
	var start *string
	if strings.TrimSpace(from) != "" {
		date, err := validateCalendarEventDate(from)
		if err != nil {
			return nil, err
		}
		start = &date
	}
	events, err := s.repo.ListByUser(ctx, strings.TrimSpace(userID), start)
	if err != nil {
		return nil, err
	}
	if events == nil {
		events = []model.CalendarEvent{}
	}
	return events, nil
}

func (s *CalendarEventService) Update(
	ctx context.Context,
	userID, id string,
	in CalendarEventInput,
) (*model.CalendarEvent, error) {
	if err := requireUser(userID); err != nil {
		return nil, err
	}
	id, err := ValidateUUID(id)
	if err != nil {
		return nil, err
	}

	var patch repository.CalendarEventPatch
	if in.Title != nil {
		title, err := validateCalendarEventTitle(*in.Title)
		if err != nil {
			return nil, err
		}
		patch.Title = &title
	}
	if in.Type != nil {
		eventType, err := validateCalendarEventType(*in.Type)
		if err != nil {
			return nil, err
		}
		patch.Type = &eventType
	}
	if in.EventDate != nil {
		eventDate, err := validateCalendarEventDate(*in.EventDate)
		if err != nil {
			return nil, err
		}
		patch.EventDate = &eventDate
	}
	if in.Description != nil {
		description, err := cleanCalendarEventDescription(in.Description)
		if err != nil {
			return nil, err
		}
		if description == nil {
			patch.ClearDescription = true
		} else {
			patch.Description = description
		}
	}
	if patch.Title == nil && patch.Type == nil && patch.EventDate == nil &&
		patch.Description == nil && !patch.ClearDescription {
		return nil, &ServiceError{
			Code:    utils.ErrBadRequest,
			Message: "Debe enviar al menos un campo para actualizar",
		}
	}

	event, err := s.repo.Update(ctx, id, strings.TrimSpace(userID), patch)
	if err != nil {
		return nil, err
	}
	if event == nil {
		return nil, NewServiceError(utils.ErrNotFound)
	}
	return event, nil
}

func (s *CalendarEventService) Delete(ctx context.Context, userID, id string) error {
	if err := requireUser(userID); err != nil {
		return err
	}
	id, err := ValidateUUID(id)
	if err != nil {
		return err
	}
	deleted, err := s.repo.Delete(ctx, id, strings.TrimSpace(userID))
	if err != nil {
		return err
	}
	if !deleted {
		return NewServiceError(utils.ErrNotFound)
	}
	return nil
}

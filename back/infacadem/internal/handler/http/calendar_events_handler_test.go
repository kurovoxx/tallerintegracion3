package http

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/service"
)

type fakeCalendarEvents struct {
	mu    sync.Mutex
	items map[string]*ownedCalendarEvent
}

func newFakeCalendarEvents() *fakeCalendarEvents {
	return &fakeCalendarEvents{items: make(map[string]*ownedCalendarEvent)}
}

func (f *fakeCalendarEvents) Create(
	_ context.Context,
	userID, title, eventType, eventDate string,
	description *string,
) (*model.CalendarEvent, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	event := &model.CalendarEvent{
		ID:          uuid.NewString(),
		Title:       title,
		Type:        eventType,
		EventDate:   eventDate,
		Description: description,
		CreatedAt:   time.Now(),
		UpdatedAt:   time.Now(),
	}
	f.items[event.ID] = &ownedCalendarEvent{CalendarEvent: event, userID: userID}
	return cloneCalendarEvent(event), nil
}

type ownedCalendarEvent struct {
	*model.CalendarEvent
	userID string
}

func (f *fakeCalendarEvents) ListByUser(
	_ context.Context,
	userID string,
	from *string,
) ([]model.CalendarEvent, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	items := make([]model.CalendarEvent, 0)
	for _, owned := range f.items {
		if owned.userID != userID {
			continue
		}
		event := owned.CalendarEvent
		if from != nil && event.EventDate < *from {
			continue
		}
		items = append(items, *cloneCalendarEvent(event))
	}
	return items, nil
}

func (f *fakeCalendarEvents) Update(
	_ context.Context,
	id, userID string,
	patch repository.CalendarEventPatch,
) (*model.CalendarEvent, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	owned, ok := f.items[id]
	if !ok || owned.userID != userID {
		return nil, nil
	}
	event := owned.CalendarEvent
	if patch.Title != nil {
		event.Title = *patch.Title
	}
	if patch.Type != nil {
		event.Type = *patch.Type
	}
	if patch.EventDate != nil {
		event.EventDate = *patch.EventDate
	}
	if patch.ClearDescription {
		event.Description = nil
	} else if patch.Description != nil {
		event.Description = patch.Description
	}
	return cloneCalendarEvent(event), nil
}

func (f *fakeCalendarEvents) Delete(_ context.Context, id, userID string) (bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	owned, ok := f.items[id]
	if !ok || owned.userID != userID {
		return false, nil
	}
	delete(f.items, id)
	return true, nil
}

func cloneCalendarEvent(event *model.CalendarEvent) *model.CalendarEvent {
	copy := *event
	if event.Description != nil {
		description := *event.Description
		copy.Description = &description
	}
	return &copy
}

type calendarEventsFixture struct {
	engine *gin.Engine
	store  *fakeCalendarEvents
}

func newCalendarEventsFixture() *calendarEventsFixture {
	store := newFakeCalendarEvents()
	r := gin.New()
	group := r.Group("")
	group.Use(middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{
		Secret:   []byte(testSecret),
		Issuer:   middleware.TokenIssuer,
		Audience: middleware.TokenAudience,
	}).RequireAuth())
	handler := NewCalendarEventsHandler(service.NewCalendarEventService(store))
	group.GET("/calendar-events", handler.List)
	group.POST("/calendar-events", handler.Create)
	group.PATCH("/calendar-events/:id", handler.Update)
	group.DELETE("/calendar-events/:id", handler.Delete)
	return &calendarEventsFixture{engine: r, store: store}
}

func (f *calendarEventsFixture) do(
	method, path, body, token string,
) *httptest.ResponseRecorder {
	var requestBody *bytes.Reader
	if body == "" {
		requestBody = bytes.NewReader(nil)
	} else {
		requestBody = bytes.NewReader([]byte(body))
	}
	request := httptest.NewRequest(method, path, requestBody)
	if body != "" {
		request.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	response := httptest.NewRecorder()
	f.engine.ServeHTTP(response, request)
	return response
}

func TestCalendarEventsHandler_CRUDAndOwnership(t *testing.T) {
	fixture := newCalendarEventsFixture()
	token := mintToken(t, testUserA, testSecret, time.Hour)

	response := fixture.do(
		http.MethodPost,
		"/calendar-events",
		`{"title":"Entrega","type":"unknown","event_date":"2026-10-12"}`,
		token,
	)
	if response.Code != http.StatusBadRequest {
		t.Fatalf("invalid type should be rejected: %d %s", response.Code, response.Body.String())
	}
	response = fixture.do(
		http.MethodPost,
		"/calendar-events",
		`{"title":"Entrega","type":"delivery","event_date":"2026-02-31"}`,
		token,
	)
	if response.Code != http.StatusBadRequest {
		t.Fatalf("invalid date should be rejected: %d %s", response.Code, response.Body.String())
	}
	unicodePayload, err := json.Marshal(map[string]string{
		"title":       "Entrega",
		"type":        "delivery",
		"event_date":  "2026-10-12",
		"description": strings.Repeat("á", 1500),
	})
	if err != nil {
		t.Fatal(err)
	}
	response = fixture.do(http.MethodPost, "/calendar-events", string(unicodePayload), token)
	if response.Code != http.StatusCreated {
		t.Fatalf("unicode description within limit: %d %s", response.Code, response.Body.String())
	}
	var unicodeEvent model.CalendarEvent
	if err := json.Unmarshal(response.Body.Bytes(), &unicodeEvent); err != nil {
		t.Fatal(err)
	}
	if response = fixture.do(http.MethodDelete, "/calendar-events/"+unicodeEvent.ID, "", token); response.Code != http.StatusNoContent {
		t.Fatalf("delete unicode test event: %d %s", response.Code, response.Body.String())
	}

	response = fixture.do(
		http.MethodPost,
		"/calendar-events",
		`{"title":"Entrega","type":"delivery","event_date":"2026-10-12","description":"Informe"}`,
		token,
	)
	if response.Code != http.StatusCreated {
		t.Fatalf("create: %d %s", response.Code, response.Body.String())
	}
	var created model.CalendarEvent
	if err := json.Unmarshal(response.Body.Bytes(), &created); err != nil {
		t.Fatal(err)
	}
	if created.EventDate != "2026-10-12" || created.Type != "delivery" {
		t.Fatalf("unexpected event: %+v", created)
	}

	response = fixture.do(
		http.MethodGet,
		"/calendar-events?from=2026-10-12",
		"",
		token,
	)
	if response.Code != http.StatusOK || !bytes.Contains(response.Body.Bytes(), []byte(created.ID)) {
		t.Fatalf("list: %d %s", response.Code, response.Body.String())
	}

	response = fixture.do(
		http.MethodPatch,
		"/calendar-events/"+created.ID,
		`{"title":"Entrega final","description":""}`,
		token,
	)
	if response.Code != http.StatusOK ||
		!bytes.Contains(response.Body.Bytes(), []byte(`"title":"Entrega final"`)) ||
		!bytes.Contains(response.Body.Bytes(), []byte(`"description":null`)) {
		t.Fatalf("patch: %d %s", response.Code, response.Body.String())
	}
	response = fixture.do(http.MethodPatch, "/calendar-events/"+created.ID, `{}`, token)
	if response.Code != http.StatusBadRequest {
		t.Fatalf("empty patch should be rejected: %d %s", response.Code, response.Body.String())
	}

	otherUserToken := mintToken(t, testUserB, testSecret, time.Hour)
	response = fixture.do(
		http.MethodPatch,
		"/calendar-events/"+created.ID,
		`{"title":"No autorizado"}`,
		otherUserToken,
	)
	if response.Code != http.StatusNotFound {
		t.Fatalf("foreign patch should be hidden: %d %s", response.Code, response.Body.String())
	}

	response = fixture.do(http.MethodDelete, "/calendar-events/"+created.ID, "", token)
	if response.Code != http.StatusNoContent {
		t.Fatalf("delete: %d %s", response.Code, response.Body.String())
	}
	if response = fixture.do(http.MethodGet, "/calendar-events", "", ""); response.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated list: %d", response.Code)
	}
}

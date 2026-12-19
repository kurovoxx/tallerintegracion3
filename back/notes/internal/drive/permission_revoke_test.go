package drive

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"

	"google.golang.org/api/drive/v3"
)

func jsonDriveResponse(status int, body string) *http.Response {
	return &http.Response{
		StatusCode: status,
		Header:     http.Header{"Content-Type": {"application/json"}},
		Body:       io.NopCloser(strings.NewReader(body)),
	}
}

// La primera página de Permissions.List no debe enviar pageToken vacío:
// Google Drive responde 403 pageTokenExpired si recibe pageToken="" y el
// reconciliador reintentaba la revocación cada tick sin converger.
func TestRealRevokePermissionByIDEmptyIDOmitsEmptyPageTokenAndPaginates(t *testing.T) {
	r := NewRealDriveClient(&stubTokenProvider{token: "owner-token"})
	var deleted []string
	listCalls := 0
	r.newService = func(context.Context, string) (*drive.Service, error) {
		return driveServiceWithTransport(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
			switch req.Method {
			case http.MethodGet:
				if !strings.HasSuffix(req.URL.Path, "/files/file-id/permissions") {
					t.Fatalf("unexpected list path: %s", req.URL.Path)
				}
				listCalls++
				switch listCalls {
				case 1:
					if _, present := req.URL.Query()["pageToken"]; present {
						t.Fatalf("first permission list must omit pageToken, got query %q", req.URL.RawQuery)
					}
					return jsonDriveResponse(200, `{"nextPageToken":"page-2","permissions":[{"id":"owner","type":"user","role":"owner"},{"id":"member","type":"user","role":"reader"}]}`), nil
				case 2:
					if got := req.URL.Query().Get("pageToken"); got != "page-2" {
						t.Fatalf("second permission list pageToken = %q, want page-2", got)
					}
					return jsonDriveResponse(200, `{"permissions":[{"id":"link-id","type":"anyone","role":"reader"}]}`), nil
				default:
					t.Fatalf("unexpected extra list call %d", listCalls)
					return nil, nil
				}
			case http.MethodDelete:
				deleted = append(deleted, req.URL.Path)
				return &http.Response{StatusCode: 204, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(""))}, nil
			default:
				t.Fatalf("unexpected request: %s %s", req.Method, req.URL)
				return nil, nil
			}
		})), nil
	}
	if err := r.RevokePermissionByID(context.Background(), "owner", "file-id", ""); err != nil {
		t.Fatalf("revoke empty ID: %v", err)
	}
	if len(deleted) != 1 || !strings.HasSuffix(deleted[0], "/files/file-id/permissions/link-id") {
		t.Fatalf("deleted permissions = %v, want only link-id", deleted)
	}
}

func TestRealRevokePermissionPaginatesSkipsOwnerAndCaseInsensitiveEmail(t *testing.T) {
	r := NewRealDriveClient(&stubTokenProvider{token: "owner-token"})
	var deleted []string
	listCalls := 0
	r.newService = func(context.Context, string) (*drive.Service, error) {
		return driveServiceWithTransport(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
			switch req.Method {
			case http.MethodGet:
				listCalls++
				switch listCalls {
				case 1:
					if _, present := req.URL.Query()["pageToken"]; present {
						t.Fatalf("first permission list must omit pageToken, got query %q", req.URL.RawQuery)
					}
					return jsonDriveResponse(200, `{"nextPageToken":"page-2","permissions":[{"id":"owner","type":"user","role":"owner","emailAddress":"member@example.com"},{"id":"other","type":"user","role":"reader","emailAddress":"other@example.com"}]}`), nil
				case 2:
					if got := req.URL.Query().Get("pageToken"); got != "page-2" {
						t.Fatalf("second permission list pageToken = %q, want page-2", got)
					}
					return jsonDriveResponse(200, `{"permissions":[{"id":"member-perm","type":"user","role":"reader","emailAddress":"member@example.com"}]}`), nil
				default:
					t.Fatalf("unexpected extra list call %d", listCalls)
					return nil, nil
				}
			case http.MethodDelete:
				deleted = append(deleted, req.URL.Path)
				return &http.Response{StatusCode: 204, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(""))}, nil
			default:
				t.Fatalf("unexpected request: %s %s", req.Method, req.URL)
				return nil, nil
			}
		})), nil
	}
	if err := r.RevokePermission(context.Background(), "owner", "file-id", " Member@Example.com "); err != nil {
		t.Fatalf("revoke by email: %v", err)
	}
	if len(deleted) != 1 || !strings.HasSuffix(deleted[0], "/files/file-id/permissions/member-perm") {
		t.Fatalf("deleted permissions = %v, want only member-perm (never owner)", deleted)
	}
}

func TestRealRevokePermissionNotFoundAndBlankEmailAreIdempotent(t *testing.T) {
	t.Run("list 404 idempotente", func(t *testing.T) {
		r := NewRealDriveClient(&stubTokenProvider{token: "owner-token"})
		r.newService = func(context.Context, string) (*drive.Service, error) {
			return driveServiceWithTransport(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
				return googleErrResp(404, "file not found"), nil
			})), nil
		}
		if err := r.RevokePermission(context.Background(), "owner", "missing-file", "member@example.com"); err != nil {
			t.Fatalf("list 404 must be idempotent: %v", err)
		}
		if err := r.RevokePermissionByID(context.Background(), "owner", "missing-file", ""); err != nil {
			t.Fatalf("list 404 empty ID must be idempotent: %v", err)
		}
	})
	t.Run("correo vacio no toca Drive", func(t *testing.T) {
		r := NewRealDriveClient(nil)
		r.newService = func(context.Context, string) (*drive.Service, error) {
			t.Fatal("blank email must not create a Drive service or call Drive")
			return nil, nil
		}
		if err := r.RevokePermission(context.Background(), "owner", "file-id", "   "); err != nil {
			t.Fatalf("blank email must be a no-op: %v", err)
		}
	})
}

func TestRealRevokePermissionByIDInvalid400IsTypedForFallback(t *testing.T) {
	r := NewRealDriveClient(&stubTokenProvider{token: "owner-token"})
	r.newService = func(context.Context, string) (*drive.Service, error) {
		return driveServiceWithTransport(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
			return googleErrResp(400, "invalid permission id"), nil
		})), nil
	}
	err := r.RevokePermissionByID(context.Background(), "owner", "file-id", "bad-permission-id")
	if err == nil {
		t.Fatal("invalid permission ID must fail so the service can fall back to email")
	}
	var de *DriveError
	if !errors.As(err, &de) || de.Code != 400 {
		t.Fatalf("expected *DriveError code 400, got %T %v", err, err)
	}
}

// Fija la política de ACL: Link = anyone/reader sin descubrimiento; Restricted
// = user/reader nominal.
func TestRealGrantPermissionPolicy(t *testing.T) {
	r := NewRealDriveClient(&stubTokenProvider{token: "owner-token"})
	var bodies []map[string]any
	r.newService = func(context.Context, string) (*drive.Service, error) {
		return driveServiceWithTransport(t, roundTripFunc(func(req *http.Request) (*http.Response, error) {
			if req.Method != http.MethodPost || !strings.HasSuffix(req.URL.Path, "/files/file-id/permissions") {
				t.Fatalf("unexpected request: %s %s", req.Method, req.URL)
			}
			var body map[string]any
			if err := json.NewDecoder(req.Body).Decode(&body); err != nil {
				t.Fatal(err)
			}
			bodies = append(bodies, body)
			if body["type"] == "anyone" {
				return jsonDriveResponse(200, `{"id":"link-perm"}`), nil
			}
			return jsonDriveResponse(200, `{"id":"user-perm"}`), nil
		})), nil
	}
	ctx := context.Background()
	userID, err := r.GrantPermission(ctx, "owner", "file-id", "member@gmail.com", "reader")
	if err != nil || userID != "user-perm" {
		t.Fatalf("grant user = %q, %v", userID, err)
	}
	linkID, err := r.GrantLinkPermission(ctx, "owner", "file-id")
	if err != nil || linkID != "link-perm" {
		t.Fatalf("grant link = %q, %v", linkID, err)
	}
	if len(bodies) != 2 {
		t.Fatalf("expected 2 grant bodies, got %v", bodies)
	}
	userBody, linkBody := bodies[0], bodies[1]
	if userBody["type"] != "user" || userBody["role"] != "reader" || userBody["emailAddress"] != "member@gmail.com" {
		t.Fatalf("restricted grant policy wrong: %v", userBody)
	}
	if linkBody["type"] != "anyone" || linkBody["role"] != "reader" || linkBody["allowFileDiscovery"] != false {
		t.Fatalf("link grant policy wrong: %v", linkBody)
	}
}

func TestMockRevokePermissionByIDLogsNominalAsEmailRevoke(t *testing.T) {
	ctx := context.Background()
	m := NewMockClient()
	pid, err := m.GrantPermission(ctx, "owner", "file-id", "member@gmail.com", "reader")
	if err != nil {
		t.Fatal(err)
	}
	if err := m.RevokePermissionByID(ctx, "owner", "file-id", pid); err != nil {
		t.Fatal(err)
	}
	if len(m.RevokeCalls) != 1 || m.RevokeCalls[0].Email != "member@gmail.com" || m.RevokeCalls[0].PermissionID != pid {
		t.Fatalf("nominal ID revoke must log RevokeCalls with email+ID: %+v", m.RevokeCalls)
	}
	if len(m.RevokeIDCalls) != 0 {
		t.Fatalf("nominal ID revoke must not log RevokeIDCalls: %+v", m.RevokeIDCalls)
	}
	if m.HasPermission("file-id", "member@gmail.com") {
		t.Fatal("nominal permission should be removed")
	}

	linkID, err := m.GrantLinkPermission(ctx, "owner", "file-id")
	if err != nil {
		t.Fatal(err)
	}
	if !m.HasAnyonePermission("file-id") {
		t.Fatal("anyone permission should exist before revoke")
	}
	if err := m.RevokePermissionByID(ctx, "owner", "file-id", linkID); err != nil {
		t.Fatal(err)
	}
	if len(m.RevokeIDCalls) != 1 || m.RevokeIDCalls[0].PermissionID != linkID {
		t.Fatalf("link ID revoke must log RevokeIDCalls: %+v", m.RevokeIDCalls)
	}
	if m.HasAnyonePermission("file-id") {
		t.Fatal("anyone permission should be removed")
	}

	// ID desconocido: idempotente y registrado como revocación por ID.
	if err := m.RevokePermissionByID(ctx, "owner", "file-id", "already-missing-id"); err != nil {
		t.Fatalf("unknown ID must be idempotent in mock: %v", err)
	}
	if len(m.RevokeIDCalls) != 2 || m.RevokeIDCalls[1].PermissionID != "already-missing-id" {
		t.Fatalf("unknown ID should be logged as ID revocation: %+v", m.RevokeIDCalls)
	}
}

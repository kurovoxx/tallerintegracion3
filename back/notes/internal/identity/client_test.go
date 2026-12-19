package identity

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	identityv1 "github.com/kurovoxx/tallerintegracion3/back/notes/internal/gen/identityv1"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

// fakeIdentityClient embebe la interfaz completa y solo implementa el RPC que
// usa Notes; así el test no depende de un servidor gRPC real.
type fakeIdentityClient struct {
	identityv1.IdentityServiceClient
	resp   *identityv1.ResolvePublicProfileResponse
	err    error
	gotReq *identityv1.ResolvePublicProfileRequest
	gotMD  metadata.MD
}

func (f *fakeIdentityClient) ResolvePublicProfile(ctx context.Context, in *identityv1.ResolvePublicProfileRequest, _ ...grpc.CallOption) (*identityv1.ResolvePublicProfileResponse, error) {
	f.gotReq = in
	f.gotMD, _ = metadata.FromOutgoingContext(ctx)
	return f.resp, f.err
}

func TestPublicProfileClient_ResuelveYNormaliza(t *testing.T) {
	fake := &fakeIdentityClient{resp: &identityv1.ResolvePublicProfileResponse{UserId: "550e8400-e29b-41d4-a716-446655440001"}}
	client := NewPublicProfileClient(fake, "clave-interna", time.Second)

	got, err := client.ResolvePublicProfile(context.Background(), "  A8KP92MQWX7R  ")
	if err != nil {
		t.Fatalf("esperado sin error, got %v", err)
	}
	if got != "550e8400-e29b-41d4-a716-446655440001" {
		t.Fatalf("user_id = %q", got)
	}
	if fake.gotReq.GetPublicId() != "a8kp92mqwx7r" {
		t.Fatalf("public_id enviado = %q, want minúsculas", fake.gotReq.GetPublicId())
	}
	if values := fake.gotMD.Get(metadataInternalKey); len(values) != 1 || values[0] != "clave-interna" {
		t.Fatalf("metadata %s = %v", metadataInternalKey, values)
	}
}

func TestPublicProfileClient_MapeaErroresGRPC(t *testing.T) {
	cases := []struct {
		name string
		code codes.Code
		want error
	}{
		{"not found", codes.NotFound, ErrNotFound},
		{"invalid argument", codes.InvalidArgument, ErrInvalid},
		{"unavailable", codes.Unavailable, ErrUnavailable},
		{"deadline", codes.DeadlineExceeded, ErrUnavailable},
		{"unauthenticated", codes.Unauthenticated, ErrUnavailable},
		{"permission denied", codes.PermissionDenied, ErrUnavailable},
		{"internal", codes.Internal, ErrUnavailable},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			client := NewPublicProfileClient(&fakeIdentityClient{err: status.Error(tc.code, "fallo")}, "k", time.Second)
			_, err := client.ResolvePublicProfile(context.Background(), "a8kp92mqwx7r")
			if !errors.Is(err, tc.want) {
				t.Fatalf("err = %v, want %v", err, tc.want)
			}
		})
	}
}

// fakeLookupClient implementa LookupUsers para LookupPublicIDs.
type fakeLookupClient struct {
	identityv1.IdentityServiceClient
	users  []*identityv1.User
	err    error
	gotReq *identityv1.LookupUsersRequest
	gotMD  metadata.MD
}

func (f *fakeLookupClient) LookupUsers(ctx context.Context, in *identityv1.LookupUsersRequest, _ ...grpc.CallOption) (*identityv1.LookupUsersResponse, error) {
	f.gotReq = in
	f.gotMD, _ = metadata.FromOutgoingContext(ctx)
	if f.err != nil {
		return nil, f.err
	}
	return &identityv1.LookupUsersResponse{Users: f.users}, nil
}

func TestPublicProfileClient_LookupPublicIDs(t *testing.T) {
	code := "a8kp92mqwx7r"
	fake := &fakeLookupClient{users: []*identityv1.User{
		{UserId: "u-1", Email: "no-debe-salir@test.invalid", PublicId: &code},
		{UserId: "u-2", Email: "sin-codigo@test.invalid"},
	}}
	client := NewPublicProfileClient(fake, "clave-interna", time.Second)
	got, err := client.LookupPublicIDs(context.Background(), []string{"u-1", "u-2"})
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 1 || got["u-1"] != code {
		t.Fatalf("solo debe mapear códigos presentes: %v", got)
	}
	if values := fake.gotMD.Get(metadataInternalKey); len(values) != 1 || values[0] != "clave-interna" {
		t.Fatalf("metadata %s = %v", metadataInternalKey, values)
	}

	empty := &fakeLookupClient{}
	if got, err := NewPublicProfileClient(empty, "k", time.Second).LookupPublicIDs(context.Background(), nil); err != nil || len(got) != 0 || empty.gotReq != nil {
		t.Fatalf("sin ids no debe llamar a Identity: %v %v", got, err)
	}

	down := NewPublicProfileClient(&fakeLookupClient{err: status.Error(codes.Unavailable, "x")}, "k", time.Second)
	if _, err := down.LookupPublicIDs(context.Background(), []string{"u-1"}); !errors.Is(err, ErrUnavailable) {
		t.Fatalf("err = %v, want ErrUnavailable", err)
	}
}

func TestPublicProfileClient_LookupPublicProfiles(t *testing.T) {
	code := "A8KP92MQWX7R"
	validPhoto := "data:image/png;base64,AAAA"
	oversizedPhoto := "data:image/png;base64," + strings.Repeat("A", 120001)
	fake := &fakeLookupClient{users: []*identityv1.User{
		{
			UserId:        "u-1",
			Email:         "ana@test.invalid",
			PublicId:      &code,
			DisplayName:   strPtr("  Ana Pérez  "),
			PhotoThumbUrl: strPtr(validPhoto),
		},
		{
			UserId:        "u-2",
			Email:         "beto@test.invalid",
			DisplayName:   strPtr("Beto"),
			PhotoThumbUrl: strPtr("https://remote.example/photo.png"),
		},
		{
			UserId:        "u-3",
			Email:         "carla@test.invalid",
			PublicId:      strPtr("not a public id"),
			DisplayName:   strPtr(""),
			PhotoThumbUrl: strPtr(oversizedPhoto),
		},
		{
			UserId:        "u-4",
			Email:         "dani@test.invalid",
			PhotoThumbUrl: strPtr("data:text/html;base64,AAAA"),
		},
	}}
	client := NewPublicProfileClient(fake, "clave-interna", time.Second)
	got, err := client.LookupPublicProfiles(context.Background(), []string{"u-1", "u-2", "u-3", "u-4"})
	if err != nil {
		t.Fatalf("LookupPublicProfiles: %v", err)
	}
	if fake.gotReq.GetUserIds() == nil || len(fake.gotReq.GetUserIds()) != 4 {
		t.Fatalf("user ids enviados = %v", fake.gotReq.GetUserIds())
	}
	if values := fake.gotMD.Get(metadataInternalKey); len(values) != 1 || values[0] != "clave-interna" {
		t.Fatalf("metadata %s = %v", metadataInternalKey, values)
	}
	want := map[string]model.AuthorPublicProfile{
		"u-1": {PublicID: "a8kp92mqwx7r", DisplayName: "Ana Pérez", PhotoURL: validPhoto},
		"u-2": {PublicID: "", DisplayName: "Beto", PhotoURL: ""},
	}
	if len(got) != len(want) {
		t.Fatalf("perfiles = %+v; want %+v", got, want)
	}
	for id, w := range want {
		if got[id] != w {
			t.Fatalf("perfil %s = %+v; want %+v", id, got[id], w)
		}
	}
	for id := range got {
		if id == "u-3" || id == "u-4" {
			t.Fatalf("perfil sin datos públicos válidos no debe mapearse: %s -> %+v", id, got[id])
		}
	}
	for _, p := range got {
		if strings.Contains(p.DisplayName, "@") || strings.Contains(p.PhotoURL, "remote.example") || strings.Contains(p.PhotoURL, "text/html") {
			t.Fatalf("perfil filtró datos no permitidos: %+v", p)
		}
	}

	empty := &fakeLookupClient{}
	if got, err := NewPublicProfileClient(empty, "k", time.Second).LookupPublicProfiles(context.Background(), nil); err != nil || len(got) != 0 || empty.gotReq != nil {
		t.Fatalf("sin ids no debe llamar a Identity: %v %v", got, err)
	}
	down := NewPublicProfileClient(&fakeLookupClient{err: status.Error(codes.Unavailable, "x")}, "k", time.Second)
	if _, err := down.LookupPublicProfiles(context.Background(), []string{"u-1"}); !errors.Is(err, ErrUnavailable) {
		t.Fatalf("err = %v, want ErrUnavailable", err)
	}
}

func strPtr(s string) *string { return &s }

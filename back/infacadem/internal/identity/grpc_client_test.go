package identity

import (
	"context"
	"net"
	"testing"
	"time"

	identityv1 "github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/gen/identityv1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"
)

// fakeIdentity responde LookupUsers desde un mapa y exige la clave interna,
// como el interceptor real de Auth.
type fakeIdentity struct {
	identityv1.UnimplementedIdentityServiceServer
	users map[string]*identityv1.User
	calls int
	fail  bool
}

func (f *fakeIdentity) LookupUsers(ctx context.Context, req *identityv1.LookupUsersRequest) (*identityv1.LookupUsersResponse, error) {
	f.calls++
	md, _ := metadata.FromIncomingContext(ctx)
	if got := md.Get(MetadataInternalKey); len(got) != 1 || got[0] != "k" {
		return nil, status.Error(codes.Unauthenticated, "internal key")
	}
	if f.fail {
		return nil, status.Error(codes.Unavailable, "down")
	}
	if len(req.GetUserIds()) > maxLookupIDs {
		return nil, status.Error(codes.InvalidArgument, "lote demasiado grande")
	}
	out := &identityv1.LookupUsersResponse{}
	for _, id := range req.GetUserIds() {
		if u, ok := f.users[id]; ok {
			out.Users = append(out.Users, u)
		}
	}
	return out, nil
}

func newTestClient(t *testing.T, srv *fakeIdentity, key string) *GRPCClient {
	t.Helper()
	lis := bufconn.Listen(1 << 20)
	s := grpc.NewServer()
	identityv1.RegisterIdentityServiceServer(s, srv)
	go func() { _ = s.Serve(lis) }()
	t.Cleanup(s.Stop)
	conn, err := grpc.NewClient("passthrough:///bufnet",
		grpc.WithContextDialer(func(context.Context, string) (net.Conn, error) { return lis.Dial() }),
		grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		t.Fatal(err)
	}
	c := NewWithConn(conn, key, time.Second)
	t.Cleanup(func() { _ = c.Close() })
	return c
}

func TestLookupRecipients_VerificadoYNoVerificado(t *testing.T) {
	srv := &fakeIdentity{users: map[string]*identityv1.User{
		"a": {UserId: "a", Email: " ana@example.com ", EmailVerified: true},
		"b": {UserId: "b", Email: "beto@example.com"},
	}}
	c := newTestClient(t, srv, "k")
	got, err := c.LookupRecipients(context.Background(), []string{"a", "b", "eliminado"})
	if err != nil {
		t.Fatal(err)
	}
	if r := got["a"]; r.Email != "ana@example.com" || !r.EmailVerified {
		t.Fatalf("a: %+v", r)
	}
	if r := got["b"]; r.EmailVerified {
		t.Fatalf("b sin verificar: %+v", r)
	}
	if _, ok := got["eliminado"]; ok {
		t.Fatal("un usuario inexistente no debe aparecer")
	}
}

func TestLookupRecipients_LotesDe200(t *testing.T) {
	srv := &fakeIdentity{users: map[string]*identityv1.User{}}
	c := newTestClient(t, srv, "k")
	ids := make([]string, 450)
	for i := range ids {
		ids[i] = "u" + time.Duration(i).String()
	}
	if _, err := c.LookupRecipients(context.Background(), ids); err != nil {
		t.Fatal(err)
	}
	if srv.calls != 3 {
		t.Fatalf("450 ids deben ir en 3 lotes, hubo %d llamadas", srv.calls)
	}
}

func TestLookupRecipients_FallaCerrado(t *testing.T) {
	for name, tc := range map[string]struct {
		srv *fakeIdentity
		key string
	}{
		"auth caído":    {&fakeIdentity{fail: true}, "k"},
		"clave interna": {&fakeIdentity{}, "otra"},
	} {
		t.Run(name, func(t *testing.T) {
			c := newTestClient(t, tc.srv, tc.key)
			got, err := c.LookupRecipients(context.Background(), []string{"a"})
			if err == nil || got != nil {
				t.Fatalf("debe fallar sin devolver datos: %v %v", got, err)
			}
		})
	}
	var nilClient *GRPCClient
	if _, err := nilClient.LookupRecipients(context.Background(), []string{"a"}); err == nil {
		t.Fatal("cliente nil debe fallar")
	}
	if _, err := Dial("  ", "k", 0); err == nil {
		t.Fatal("dirección vacía debe fallar")
	}
}

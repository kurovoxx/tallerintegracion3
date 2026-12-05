// Package identity consulta a Auth (IdentityService) por gRPC. Academic solo
// lo usa para resolver el correo y si está verificado antes de enviar un
// recordatorio de evaluaciones (5_4_4): Auth sigue siendo la única fuente de
// verdad del correo. Basado en back/social/internal/identity/grpc_client.go.
package identity

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	identityv1 "github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/gen/identityv1"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/metadata"
)

// MetadataInternalKey equivale al header HTTP X-Internal-Key (misma
// convención que back/auth).
const MetadataInternalKey = "x-internal-key"

// maxLookupIDs es el tope por llamada que aplica Auth (users_service.go).
const maxLookupIDs = 200

// Recipient son los datos mínimos para enviar un correo a un usuario.
type Recipient struct {
	UserID        string
	Email         string
	EmailVerified bool
}

// GRPCClient resuelve destinatarios con IdentityService.LookupUsers.
// Conexión perezosa (no falla si Auth aún no levantó), sin TLS: tráfico
// solo dentro de la red de compose/cluster. Fail-closed: cualquier fallo
// es error, nunca una lista vacía que se confunda con "usuario sin correo".
type GRPCClient struct {
	client  identityv1.IdentityServiceClient
	conn    *grpc.ClientConn
	key     string
	timeout time.Duration
}

// Dial conecta con Identity (ej. "auth:9080"). Timeout <=0 usa 5s.
func Dial(addr, internalKey string, timeout time.Duration) (*GRPCClient, error) {
	addr = strings.TrimSpace(addr)
	if addr == "" {
		return nil, errors.New("identity grpc: dirección vacía")
	}
	conn, err := grpc.NewClient(addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		return nil, fmt.Errorf("identity grpc: %w", err)
	}
	return NewWithConn(conn, internalKey, timeout), nil
}

// NewWithConn envuelve una conexión existente (en tests, bufconn).
func NewWithConn(conn *grpc.ClientConn, internalKey string, timeout time.Duration) *GRPCClient {
	if timeout <= 0 {
		timeout = 5 * time.Second
	}
	return &GRPCClient{
		client:  identityv1.NewIdentityServiceClient(conn),
		conn:    conn,
		key:     strings.TrimSpace(internalKey),
		timeout: timeout,
	}
}

// Close libera la conexión.
func (c *GRPCClient) Close() error {
	if c == nil || c.conn == nil {
		return nil
	}
	return c.conn.Close()
}

// LookupRecipients devuelve los usuarios existentes indexados por user_id.
// Los inexistentes (p. ej. cuenta eliminada) no aparecen en el mapa. Lotes
// de hasta 200 ids, el tope de Auth.
func (c *GRPCClient) LookupRecipients(ctx context.Context, userIDs []string) (map[string]Recipient, error) {
	if c == nil || c.client == nil {
		return nil, errors.New("identity grpc: cliente no configurado")
	}
	out := make(map[string]Recipient, len(userIDs))
	for start := 0; start < len(userIDs); start += maxLookupIDs {
		end := min(start+maxLookupIDs, len(userIDs))
		callCtx, cancel := context.WithTimeout(ctx, c.timeout)
		callCtx = metadata.AppendToOutgoingContext(callCtx, MetadataInternalKey, c.key)
		resp, err := c.client.LookupUsers(callCtx, &identityv1.LookupUsersRequest{UserIds: userIDs[start:end]})
		cancel()
		if err != nil {
			return nil, fmt.Errorf("identity grpc lookup: %w", err)
		}
		for _, u := range resp.GetUsers() {
			out[u.GetUserId()] = Recipient{
				UserID:        u.GetUserId(),
				Email:         strings.TrimSpace(u.GetEmail()),
				EmailVerified: u.GetEmailVerified(),
			}
		}
	}
	return out, nil
}

package service

import (
	"context"
	"log"
	"strings"
	"time"

	"golang.org/x/crypto/bcrypt"

	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/utils"
)

// ServiceError representa error de dominio con código del contrato (agentApiContract.md).
type ServiceError struct {
	Code    string
	Message string
}

func (e *ServiceError) Error() string { return e.Code + ": " + e.Message }

func NewServiceError(code string) *ServiceError {
	return &ServiceError{Code: code, Message: utils.MessageForCode(code)}
}

func normalizeOptional(s *string) *string {
	if s == nil {
		return nil
	}
	v := strings.TrimSpace(*s)
	if v == "" {
		return nil
	}
	return &v
}

type UserRepository interface {
	CreateUser(ctx context.Context, email, passwordHash, displayName string, photoURL, phone, institution, description, visibility, career *string) (*model.User, error)
	GetByEmail(ctx context.Context, email string) (*model.User, error)
	ExistsByEmail(ctx context.Context, email string) (bool, error)
}

type RefreshTokenRepository interface {
	Create(ctx context.Context, userID string, tokenHash string, fingerprint []byte, expiresAt time.Time) (string, error)
	CountByUser(ctx context.Context, userID string) (int, error)
	FindByRawToken(ctx context.Context, raw string) (*repository.RefreshToken, error)
	Revoke(ctx context.Context, id string) error
	Rotate(ctx context.Context, oldID, userID, newHash string, newFingerprint []byte, newExpires time.Time) (string, error)
}

type AuthService struct {
	users         UserRepository
	refreshTokens RefreshTokenRepository
	jwt           *JWTService
	cfgAccessExp  int // segundos
	cfgRefreshExp int // segundos
	accountGate   AccountAccessGate
	verifier      NewUserVerifier
	emailGate     EmailVerificationGate
	platform      PlatformAccessChecker
	adminSeeder   PlatformAdminSeeder
	adminEmails   map[string]bool
}

// PlatformAdminSeeder promueve a admin los correos de PLATFORM_ADMIN_EMAILS.
type PlatformAdminSeeder interface {
	PromoteAdminsByEmail(ctx context.Context, emails []string) (int64, error)
}

// SetPlatformAdminSeed hace que un correo de PLATFORM_ADMIN_EMAILS quede
// como admin en su primer Login aunque la cuenta se haya registrado después
// de arrancar auth (el seed de arranque solo cubre cuentas ya existentes).
func (s *AuthService) SetPlatformAdminSeed(seeder PlatformAdminSeeder, emails []string) {
	s.adminSeeder = seeder
	s.adminEmails = make(map[string]bool, len(emails))
	for _, e := range emails {
		if e = strings.ToLower(strings.TrimSpace(e)); e != "" {
			s.adminEmails[e] = true
		}
	}
}

// ensureSeededAdmin es best-effort: si falla, el login sigue como usuario.
func (s *AuthService) ensureSeededAdmin(ctx context.Context, email string) {
	email = strings.ToLower(strings.TrimSpace(email))
	if s.adminSeeder == nil || !s.adminEmails[email] {
		return
	}
	if _, err := s.adminSeeder.PromoteAdminsByEmail(ctx, []string{email}); err != nil {
		log.Printf("auth: no se pudo promover admin configurado en login: %v", err)
	}
}

// PlatformAccessChecker lee rol de plataforma y suspensión desde la BD
// (identity.users, migración 010). nil = migración no aplicada: nadie es
// admin y nadie está suspendido (comportamiento anterior).
type PlatformAccessChecker interface {
	PlatformAccess(ctx context.Context, userID string) (isAdmin, suspended bool, err error)
}

// SetPlatformAccess activa el rol de plataforma en los tokens y el bloqueo
// de cuentas suspendidas en Login/Refresh.
func (s *AuthService) SetPlatformAccess(p PlatformAccessChecker) {
	s.platform = p
}

// tokenSubject resuelve los datos del access token y rechaza cuentas
// suspendidas. Se evalúa tras validar credenciales/refresh, así que no
// revela si un correo existe.
func (s *AuthService) tokenSubject(ctx context.Context, userID string) (UsuarioAutenticado, error) {
	subject := UsuarioAutenticado{ID: userID}
	if s.platform == nil {
		return subject, nil
	}
	isAdmin, suspended, err := s.platform.PlatformAccess(ctx, userID)
	if err != nil {
		return subject, &ServiceError{Code: "internal_error", Message: "no se pudo comprobar el estado de la cuenta"}
	}
	if suspended {
		return subject, NewServiceError(utils.ErrAccountSuspended)
	}
	subject.PlatformAdmin = isAdmin
	return subject, nil
}

// EmailVerificationGate dice si la cuenta confirmó su correo. Solo se
// configura con EMAIL_VERIFICATION_REQUIRED=true; con nil (defecto) Login y
// Refresh no consultan la verificación.
type EmailVerificationGate interface {
	IsEmailVerified(ctx context.Context, userID string) (bool, error)
}

// NewUserVerifier envía la confirmación de correo de una cuenta recién creada.
// No bloquea ni devuelve error: el registro ya ocurrió y no debe fallar ni
// repetirse por un problema de correo (EmailVerificationService.SendForNewUser).
type NewUserVerifier interface {
	SendForNewUser(context.Context, *model.User)
}

type AccountAccessGate interface {
	AcquireRequest(context.Context, string) (release func(), active bool, err error)
}

func NewAuthService(users UserRepository, refreshTokens RefreshTokenRepository, jwtService *JWTService, accessExp, refreshExp int) *AuthService {
	return &AuthService{
		users:         users,
		refreshTokens: refreshTokens,
		jwt:           jwtService,
		cfgAccessExp:  accessExp,
		cfgRefreshExp: refreshExp,
	}
}

func (s *AuthService) SetAccountAccessGate(gate AccountAccessGate) {
	s.accountGate = gate
}

func (s *AuthService) SetEmailVerifier(v NewUserVerifier) {
	s.verifier = v
}

// SetEmailVerificationGate activa el gate de Login y Refresh.
func (s *AuthService) SetEmailVerificationGate(g EmailVerificationGate) {
	s.emailGate = g
}

// requireVerifiedEmail devuelve email_not_verified si el gate está activo y
// la cuenta no confirmó su correo. Se evalúa después de validar las
// credenciales o el refresh, así que no revela si un correo está registrado.
func (s *AuthService) requireVerifiedEmail(ctx context.Context, userID string) error {
	if s.emailGate == nil {
		return nil
	}
	verified, err := s.emailGate.IsEmailVerified(ctx, userID)
	if err != nil {
		return &ServiceError{Code: "internal_error", Message: "no se pudo comprobar la confirmación del correo"}
	}
	if !verified {
		return NewServiceError(utils.ErrEmailNotVerified)
	}
	return nil
}

// Constructor legacy para compatibilidad con tests que solo usan register sin JWT
func NewAuthServiceLegacy(users UserRepository) *AuthService {
	return &AuthService{users: users}
}

// Register implementa POST /auth/register según contrato vigente {email,password} (agentApiContract.md:13).
//   - Valida email y password.
//   - display_name es NOT NULL en identity.profiles (agentSql.md:40) pero el contrato ya no lo recibe.
//     Para mantener la creación transaccional sin inventar un flujo nuevo, se deriva del email si no viene:
//     local-part del email, trim, fallback "Usuario", truncado a 100. Si el cliente lo envía (compatibilidad), se valida 1..100.
//   - Hashea con bcrypt antes de persistir.
//   - Inserta en identity.users + identity.profiles (visibility private por defecto, opcionales null).
func (s *AuthService) Register(ctx context.Context, email, password string, displayName *string, photoURL, phone, institution, description, visibility, career *string) (*model.User, error) {
	email = strings.TrimSpace(email)
	// Validar email
	if !utils.ValidateEmail(email) {
		return nil, NewServiceError(utils.ErrInvalidEmail)
	}
	// Validar password
	if !utils.ValidatePassword(password) {
		return nil, NewServiceError(utils.ErrWeakPassword)
	}
	// Resolver display_name: si no viene o vacío, derivar del email (coherente con NOT NULL y sin agregar campo obligatorio)
	var displayNameVal string
	if displayName != nil {
		v := strings.TrimSpace(*displayName)
		if v != "" {
			if len(v) > 100 {
				return nil, NewServiceError(utils.ErrInvalidDisplayName)
			}
			displayNameVal = v
		}
	}
	if displayNameVal == "" {
		// Derivar del email: local-part antes de @
		local := email
		if idx := strings.Index(email, "@"); idx > 0 {
			local = email[:idx]
		}
		local = strings.TrimSpace(local)
		if local == "" {
			local = "Usuario"
		}
		if len(local) > 100 {
			local = local[:100]
		}
		displayNameVal = local
	}
	// Validar visibility si viene (puede ser null/omitido → private)
	if visibility != nil {
		v := strings.TrimSpace(*visibility)
		if v != "public" && v != "private" {
			return nil, NewServiceError(utils.ErrInvalidVisibility)
		}
		*visibility = v
	}
	// Validar longitud de career (varchar(200)) sin truncar.
	if career != nil {
		v := strings.TrimSpace(*career)
		if len(v) > 200 {
			return nil, NewServiceError(utils.ErrInvalidCareer)
		}
	}
	// Normalizar opcionales: trim, si vacío → nil (se persiste NULL)
	photoURL = normalizeOptional(photoURL)
	phone = normalizeOptional(phone)
	institution = normalizeOptional(institution)
	career = normalizeOptional(career)
	description = normalizeOptional(description)

	// Hash bcrypt (cost default 10)
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return nil, &ServiceError{Code: "internal_error", Message: "hash failed"}
	}

	// Persistir (Repository es única capa que toca SQL, tx atómica user+profile)
	user, err := s.users.CreateUser(ctx, email, string(hash), displayNameVal, photoURL, phone, institution, description, visibility, career)
	if err != nil {
		if strings.Contains(err.Error(), "email_taken") {
			return nil, NewServiceError(utils.ErrEmailTaken)
		}
		return nil, err
	}
	if s.verifier != nil {
		// Tras el COMMIT: despacha la confirmación en segundo plano y vuelve
		// de inmediato; el 201 no espera al SMTP ni depende de su resultado.
		s.verifier.SendForNewUser(ctx, user)
	}
	return user, nil
}

type LoginResult struct {
	AccessToken  string `json:"access_token"`
	RefreshToken string `json:"refresh_token"`
	ExpiresIn    int    `json:"expires_in"`
}

// Login verifica credenciales con bcrypt, genera access JWT (vida corta) y refresh token hasheado.
// Respeta contrato: 401 invalid_credentials mismo mensaje para email inexistente o password incorrecta.
func (s *AuthService) Login(ctx context.Context, email, password string) (*LoginResult, error) {
	email = strings.TrimSpace(email)
	// Buscar usuario (normalizado)
	user, err := s.users.GetByEmail(ctx, email)
	if err != nil {
		return nil, err
	}
	if user == nil {
		return nil, NewServiceError(utils.ErrInvalidCredentials)
	}
	if s.accountGate != nil {
		release, active, err := s.accountGate.AcquireRequest(ctx, user.ID)
		if err != nil {
			return nil, &ServiceError{Code: "internal_error", Message: "no se pudo comprobar el estado de la cuenta"}
		}
		if !active {
			return nil, NewServiceError(utils.ErrInvalidCredentials)
		}
		defer release()
	}
	// Comparar bcrypt (constant time)
	if err := bcrypt.CompareHashAndPassword([]byte(user.PasswordHash), []byte(password)); err != nil {
		return nil, NewServiceError(utils.ErrInvalidCredentials)
	}
	// Gate de confirmación: después de las credenciales y del estado de la
	// cuenta, antes de emitir cualquier token.
	if err := s.requireVerifiedEmail(ctx, user.ID); err != nil {
		return nil, err
	}
	if s.jwt == nil {
		return nil, &ServiceError{Code: "internal_error", Message: "jwt service no configurado"}
	}
	// Access token: user_id + iss/aud/iat/exp; platform_admin solo si aplica.
	s.ensureSeededAdmin(ctx, user.Email)
	subject, err := s.tokenSubject(ctx, user.ID)
	if err != nil {
		return nil, err
	}
	jwtRes, err := s.jwt.GenerarAccessToken(subject)
	if err != nil {
		return nil, err
	}
	// Generar refresh token aleatorio + hash bcrypt + persistir con expires_at
	raw, hash, err := repository.GenerateRawToken()
	if err != nil {
		return nil, err
	}
	expiresAt := jwtRes.ExpiraEn.Add(time.Duration(s.cfgRefreshExp-s.cfgAccessExp) * time.Second)
	// Si jwt duración es 900s y refresh 7d, refresh expira 7d desde ahora = now + refreshExp
	// jwtRes.ExpiraEn = now + 900, entonces refresh = now + 604800
	// Ajuste: si jwt no está ligado, usar now directamente
	if s.cfgRefreshExp > 0 {
		expiresAt = time.Now().Add(time.Duration(s.cfgRefreshExp) * time.Second)
	}
	if _, err := s.refreshTokens.Create(ctx, user.ID, hash, repository.FingerprintRawToken(raw), expiresAt); err != nil {
		return nil, err
	}
	return &LoginResult{
		AccessToken:  jwtRes.AccessToken,
		RefreshToken: raw,
		ExpiresIn:    s.cfgAccessExp,
	}, nil
}

type RefreshResult struct {
	AccessToken  string `json:"access_token"`
	RefreshToken string `json:"refresh_token"`
	ExpiresIn    int    `json:"expires_in"`
}

// Refresh valida el refresh_token (hash bcrypt, no revocado, no expirado), lo rota y emite nuevo access_token.
// Contrato: POST /auth/refresh {refresh_token} -> 200 {access_token, expires_in} + nuevo refresh_token por rotación, 401 si revocado/expirado/inexistente.
func (s *AuthService) Refresh(ctx context.Context, rawToken string) (*RefreshResult, error) {
	rawToken = strings.TrimSpace(rawToken)
	if rawToken == "" {
		return nil, NewServiceError(utils.ErrInvalidToken)
	}
	if s.jwt == nil {
		return nil, &ServiceError{Code: "internal_error", Message: "jwt service no configurado"}
	}
	// Locate by indexed fingerprint, falling back to active legacy bcrypt rows.
	rt, err := s.refreshTokens.FindByRawToken(ctx, rawToken)
	if err != nil {
		return nil, err
	}
	if rt == nil {
		return nil, NewServiceError(utils.ErrInvalidToken)
	}
	if s.accountGate != nil {
		release, active, err := s.accountGate.AcquireRequest(ctx, rt.UserID)
		if err != nil {
			return nil, &ServiceError{Code: "internal_error", Message: "no se pudo comprobar el estado de la cuenta"}
		}
		if !active {
			return nil, NewServiceError(utils.ErrInvalidToken)
		}
		defer release()
	}
	if rt.Revoked {
		return nil, NewServiceError(utils.ErrInvalidToken)
	}
	if time.Now().After(rt.ExpiresAt) {
		return nil, NewServiceError(utils.ErrTokenExpired)
	}
	// Una sesión anterior a la activación del gate no se puede prolongar.
	if err := s.requireVerifiedEmail(ctx, rt.UserID); err != nil {
		return nil, err
	}
	// Emitir nuevo access_token para el user_id del refresh_token. Una
	// cuenta suspendida no renueva; un cambio de rol se refleja aquí.
	subject, err := s.tokenSubject(ctx, rt.UserID)
	if err != nil {
		return nil, err
	}
	jwtRes, err := s.jwt.GenerarAccessToken(subject)
	if err != nil {
		return nil, err
	}
	// Generar nuevo refresh_token y rotar (revocar viejo + crear nuevo en tx)
	newRaw, newHash, err := repository.GenerateRawToken()
	if err != nil {
		return nil, err
	}
	newExpires := time.Now().Add(time.Duration(s.cfgRefreshExp) * time.Second)
	if _, err := s.refreshTokens.Rotate(ctx, rt.ID, rt.UserID, newHash, repository.FingerprintRawToken(newRaw), newExpires); err != nil {
		// Mapear errores de Rotate a códigos de dominio
		msg := err.Error()
		if strings.Contains(msg, "revoked") {
			return nil, NewServiceError(utils.ErrInvalidToken)
		}
		if strings.Contains(msg, "expired") {
			return nil, NewServiceError(utils.ErrTokenExpired)
		}
		if strings.Contains(msg, "not_found") {
			return nil, NewServiceError(utils.ErrInvalidToken)
		}
		return nil, err
	}
	return &RefreshResult{
		AccessToken:  jwtRes.AccessToken,
		RefreshToken: newRaw,
		ExpiresIn:    s.cfgAccessExp,
	}, nil
}

// Logout marca revoked=true para el refresh_token dado. Idempotente: activo, ya revocado, expirado o inexistente → 204.
// No genera tokens. Usa FindByRawToken + Revoke; nunca revela existencia.
func (s *AuthService) Logout(ctx context.Context, rawToken string) error {
	rawToken = strings.TrimSpace(rawToken)
	if rawToken == "" {
		return NewServiceError("bad_request")
	}
	// Buscar por bcrypt; si no se encuentra, es idempotente (204)
	rt, err := s.refreshTokens.FindByRawToken(ctx, rawToken)
	if err != nil {
		return err
	}
	if rt == nil {
		return nil
	}
	// Si ya está revocado, sigue siendo 204
	if rt.Revoked {
		return nil
	}
	// Marcar revocado (incluso si expirado, se revoca igual)
	if err := s.refreshTokens.Revoke(ctx, rt.ID); err != nil {
		return err
	}
	return nil
}

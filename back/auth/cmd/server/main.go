package main

import (
	"context"
	"log"
	"net"
	"net/http"
	"sync"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/config"
	identityv1 "github.com/kurovoxx/tallerintegracion3/back/auth/internal/gen/identityv1"
	grpchandler "github.com/kurovoxx/tallerintegracion3/back/auth/internal/handler/grpc"
	httpHandler "github.com/kurovoxx/tallerintegracion3/back/auth/internal/handler/http"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/interceptor"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/auth/internal/utils"
	"google.golang.org/grpc"
)

func main() {
	cfg := config.Load()
	log.Printf("config: DATABASE_URL set=%v JWT_SECRET set=%v", cfg.DatabaseURL != "", cfg.JWTSecret != "")

	// Espera a que Postgres acepte conexiones (retry con backoff lineal).
	// Al desplegar en k8s el contenedor puede arrancar antes que Postgres;
	// sin esto el servicio muere con log.Fatalf al primer intento.
	var pool *pgxpool.Pool
	var err error
	const maxDBIntents = 30
	for i := 0; i < maxDBIntents; i++ {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		pool, err = repository.NewPool(ctx, cfg.DatabaseURL)
		if err == nil {
			err = pool.Ping(ctx)
		}
		cancel()
		if err == nil {
			break
		}
		if pool != nil {
			pool.Close()
		}
		log.Printf("auth: esperando a Postgres (intento %d/%d): %v", i+1, maxDBIntents, err)
		time.Sleep(time.Duration(i+1) * time.Second)
	}
	if err != nil {
		log.Fatalf("auth: no se pudo conectar a Postgres tras %d intentos: %v", maxDBIntents, err)
	}
	defer pool.Close()
	log.Println("PostgreSQL conectado OK (pgxpool Ping)")

	// Verificación rápida de schemas críticos Sprint 1
	var cnt int
	if err := pool.QueryRow(context.Background(), "select count(*) from identity.users").Scan(&cnt); err != nil {
		log.Fatalf("query identity.users: %v", err)
	}
	log.Printf("DB check: identity.users count=%d", cnt)
	if err := repository.VerifyAccountDeletionSchema(context.Background(), pool); err != nil {
		log.Fatalf("%v", err)
	}
	verificationSchemaReady, err := repository.EmailVerificationSchemaReady(context.Background(), pool)
	if err != nil || !verificationSchemaReady {
		verificationSchemaReady = false
		log.Printf("auth: ADVERTENCIA confirmación de correo sin esquema (aplica back/auth/db/migrations/007_email_verification.sql); el registro sigue funcionando sin enviar la confirmación")
	}
	if cfg.EmailVerificationRequiredErr != nil {
		log.Fatalf("config email verification: %v", cfg.EmailVerificationRequiredErr)
	}

	// Wire Handler → Service → Repository (masterprompt 2) + JWT standalone integrado (3.1)
	userRepo := repository.NewUserRepository(pool)
	refreshRepo := repository.NewRefreshTokenRepository(pool)
	jwtSvc, err := service.NuevoJWTService(service.ConfiguracionJWT{
		ClaveSecreta: []byte(cfg.JWTSecret),
		Issuer:       "apuntes-auth",
		Audience:     "apuntes-client",
		Duracion:     time.Duration(cfg.AccessExpiresIn) * time.Second,
	})
	if err != nil {
		log.Fatalf("config JWT: %v", err)
	}
	authSvc := service.NewAuthService(userRepo, refreshRepo, jwtSvc, cfg.AccessExpiresIn, cfg.RefreshExpiresIn)
	authH := httpHandler.NewAuthHandler(authSvc)
	// Un solo mailer SMTP para recuperación de contraseña y confirmación de
	// correo. Sin SMTP_PASSWORD ambos quedan deshabilitados (503
	// mail_unavailable) y el registro sigue funcionando sin enviar correo; una
	// configuración presente pero mal formada detiene el arranque.
	mailer := &service.SMTPMailer{
		Host: cfg.SMTPHost, Port: cfg.SMTPPort, Username: cfg.SMTPUsername, Password: cfg.SMTPPassword,
		From: cfg.SMTPFrom, FromName: cfg.SMTPFromName, TLSMode: cfg.SMTPTLSMode,
	}
	if cfg.SMTPPassword == "" {
		log.Print("password recovery and email verification disabled: configure SMTP_PASSWORD")
	} else if err := mailer.Validate(); err != nil {
		log.Fatalf("config SMTP: %v", err)
	}
	resetRepo := repository.NewPasswordResetRepository(pool)
	if verificationSchemaReady {
		// Un restablecimiento exitoso también confirma el correo (requiere 007).
		resetRepo.EnableEmailVerification()
	}
	resetH := httpHandler.NewPasswordResetHandler(service.NewPasswordResetService(userRepo, resetRepo, mailer))
	verificationRepo := repository.NewEmailVerificationRepository(pool)
	verificationSvc, err := service.NewEmailVerificationService(userRepo, verificationRepo, mailer, service.EmailVerificationConfig{
		LinkBaseURL: cfg.EmailVerificationURL,
		TTL:         cfg.EmailVerificationTTL,
	})
	if err != nil {
		log.Fatalf("config email verification: %v", err)
	}
	log.Printf("email verification: enabled=%v link_configured=%v ttl=%s", verificationSvc.Ready(), cfg.EmailVerificationURL != "", verificationSvc.TTL())
	authSvc.SetEmailVerifier(verificationSvc)
	verificationH := httpHandler.NewEmailVerificationHandler(verificationSvc)
	// Gate de login/refresh (EMAIL_VERIFICATION_REQUIRED, apagado por defecto).
	// Encendido exige 007 + backfill 008 (sin él se bloquearía a las cuentas
	// antiguas) y SMTP operativo (sin correo nadie podría confirmar).
	if cfg.EmailVerificationRequired {
		gateReady, err := repository.EmailVerificationGateSchemaReady(context.Background(), pool)
		if err != nil || !gateReady {
			log.Fatalf("config email verification: EMAIL_VERIFICATION_REQUIRED=true requiere las migraciones 007_email_verification.sql y 008_email_verification_backfill.sql aplicadas")
		}
		if !verificationSvc.Ready() {
			log.Fatalf("config email verification: EMAIL_VERIFICATION_REQUIRED=true requiere SMTP configurado (SMTP_PASSWORD)")
		}
		authSvc.SetEmailVerificationGate(verificationRepo)
	}
	// Las sesiones previas a la activación no se renuevan (Refresh también
	// aplica el gate); su access token sigue valiendo hasta expirar.
	log.Printf("email verification gate: required=%v reset_marks_verified=%v residual_access_max=%s",
		cfg.EmailVerificationRequired, verificationSchemaReady, time.Duration(cfg.AccessExpiresIn)*time.Second)
	deletionRepo := repository.NewAccountDeletionRepository(pool)
	defer deletionRepo.Close()
	authSvc.SetAccountAccessGate(deletionRepo)
	cleanupRPC, err := service.NewGRPCAccountCleanup(cfg.SocialGRPCAddr, cfg.NotesGRPCAddr, cfg.InternalAPIKey)
	if err != nil {
		log.Fatalf("config account deletion gRPC: %v", err)
	}
	defer cleanupRPC.Close()
	deletionCoordinator := service.NewAccountDeletionCoordinator(cleanupRPC, deletionRepo)
	go deletionCoordinator.RunWorker(context.Background(), 15*time.Second)
	deletionH := httpHandler.NewAccountDeletionHandler(deletionCoordinator)
	authMw := middleware.NewAuthMiddleware(jwtSvc, deletionRepo)

	// Panel de administración de plataforma (5_2_1). Requiere la migración
	// 010_platform_admin.sql; sin ella se desactiva con un aviso.
	adminRepo := repository.NewAdminRepository(pool)
	adminReady, err := repository.AdminSchemaReady(context.Background(), pool)
	if err != nil || !adminReady {
		adminReady = false
		log.Printf("auth: ADVERTENCIA panel admin sin esquema (aplica back/auth/db/migrations/010_platform_admin.sql); /admin responde 503")
	} else {
		authSvc.SetPlatformAccess(adminRepo)
		authSvc.SetPlatformAdminSeed(adminRepo, cfg.PlatformAdminEmails)
		if n, err := adminRepo.PromoteAdminsByEmail(context.Background(), cfg.PlatformAdminEmails); err != nil {
			log.Printf("auth: no se pudo promover PLATFORM_ADMIN_EMAILS: %v", err)
		} else {
			log.Printf("auth: admins de plataforma configurados=%d promovidos_ahora=%d", len(cfg.PlatformAdminEmails), n)
		}
	}
	adminH := httpHandler.NewAdminHandler(service.NewAdminService(adminRepo))

	// Profile: Handler → Service → Repository (Sprint 1)
	// Con email de identity.users (fuente de verdad, best-effort).
	profileRepo := repository.NewProfileRepository(pool)
	profileSvc := service.NewProfileServiceWithUsers(profileRepo, userRepo)
	profileH := httpHandler.NewProfileHandler(profileSvc)

	// Drive OAuth: Handler → Service → Repository (google-drive/connect)
	oauthRepo := repository.NewOAuthRepository(pool)
	driveProvider := &service.ConfigDriveOAuthProvider{
		ClientID:     cfg.GoogleClientID,
		ClientSecret: cfg.GoogleClientSecret,
		RedirectURI:  cfg.GoogleRedirectURI,
	}
	driveSvc := service.NewDriveOAuthService(oauthRepo, driveProvider)
	driveH := httpHandler.NewDriveHandlerWithGoogleConfig(driveSvc, cfg.GoogleClientID, cfg.GoogleRedirectURI)

	// Calendar OAuth: Handler → Service → Repository (google-calendar/connect + interno para Social)
	calendarProvider := &service.ConfigCalendarOAuthProvider{
		ClientID:     cfg.GoogleClientID,
		ClientSecret: cfg.GoogleClientSecret,
		RedirectURI:  cfg.GoogleRedirectURI,
	}
	calendarSvc := service.NewCalendarOAuthService(oauthRepo, calendarProvider)
	calendarH := httpHandler.NewCalendarHandler(calendarSvc)
	internalOAuthH := httpHandler.NewInternalOAuthHandler(calendarSvc)
	usersSvc := service.NewUsersService(userRepo)
	internalUsersH := httpHandler.NewInternalUsersHandler(usersSvc)
	internalAuthH := httpHandler.NewInternalAuthHandler(jwtSvc)

	// Follow (seguir/dejar de seguir usuarios) — Sprint 4_5_11
	followRepo := repository.NewFollowRepository(pool)
	followSvc := service.NewFollowService(followRepo)
	followH := httpHandler.NewFollowHandler(followSvc)

	// Estado del gRPC para /health/db: si Serve muere, HTTP no debe verse
	// saludable sin señal (ver serveGRPC).
	grpcStatus := &grpcHealth{}
	// gRPC Identity en goroutine; HTTP bloquea abajo (igual que social).
	startGRPC(usersSvc, jwtSvc, driveSvc, calendarSvc, oauthRepo, userRepo, cfg, grpcStatus)

	r := gin.Default()

	// Público (sin auth) según agentApiContract.md
	r.POST("/auth/register", authH.Register)
	r.POST("/auth/login", authH.Login)
	r.POST("/auth/refresh", authH.Refresh)
	r.POST("/auth/logout", authH.Logout)
	r.POST("/auth/forgot-password", resetH.Forgot)
	r.POST("/auth/reset-password", resetH.Reset)
	r.POST("/auth/send-verification-email", verificationH.Send)
	r.POST("/auth/verify-email", verificationH.Verify)
	r.DELETE("/auth/account", authMw.RequireIdentity(), deletionH.Delete)
	r.GET("/auth/account-deletion", authMw.RequireIdentity(), deletionH.Status)
	r.POST("/auth/google-drive/connect", authMw.RequireAuth(), driveH.Connect)
	r.GET("/auth/google-drive/status", authMw.RequireAuth(), driveH.Status)
	r.DELETE("/auth/google-drive/connection", authMw.RequireAuth(), driveH.Disconnect)
	r.POST("/auth/google-calendar/connect", authMw.RequireAuth(), calendarH.Connect)
	r.GET("/auth/google-calendar/status", authMw.RequireAuth(), calendarH.Status)

	// Interno servicio-a-servicio (Social → Auth): secreto compartido, sin JWT de usuario
	internal := r.Group("/internal")
	internal.Use(middleware.RequireInternalKey(cfg.InternalAPIKey))
	{
		internal.GET("/oauth/calendar-token", internalOAuthH.GetCalendarToken)
		internal.POST("/oauth/calendar-revoked", internalOAuthH.ReportCalendarRevoked)
		internal.GET("/users/lookup", internalUsersH.Lookup)
		internal.GET("/users/:id", internalUsersH.GetByID)
		internal.POST("/auth/verify", internalAuthH.Verify)
	}

	// Perfil público por public_id (sin UUID ni datos personales). El
	// solicitante siempre sale del JWT. PrivateNoStore se ejecuta antes de
	// RequireAuth para que también los 401/423/503 emitidos por el middleware
	// lleven Cache-Control: private, no-store. No se aplica al resto de rutas.
	r.GET("/profile/public/:public_id", middleware.PrivateNoStore(), authMw.RequireAuth(), profileH.GetPublicProfileByPublicID)

	// Protegido: middleware valida firma+expiración, inyecta solo user_id (sin role global)
	// 401 token inválido/expirado
	protected := r.Group("")
	protected.Use(authMw.RequireAuth())
	{
		protected.GET("/auth/me", func(c *gin.Context) {
			uid, _ := middleware.GetUserID(c)
			// platform_admin sale de la BD (no del JWT) para que el front
			// muestre el acceso al panel solo a admins vigentes.
			isAdmin := false
			if adminReady {
				isAdmin, _, _ = adminRepo.PlatformAccess(c.Request.Context(), uid)
			}
			c.JSON(http.StatusOK, gin.H{"user_id": uid, "platform_admin": isAdmin})
		})
		protected.GET("/profile/me", profileH.GetProfile)
		protected.PATCH("/profile/me", profileH.PatchProfile)
		followH.RegisterRoutes(protected)
	}

	// /admin/*: JWT + rol de plataforma verificado en BD en cada request.
	adminGroup := r.Group("")
	if adminReady {
		adminGroup.Use(authMw.RequireAuth(), middleware.RequirePlatformAdmin(adminRepo))
		adminH.RegisterRoutes(adminGroup)
	} else {
		adminGroup.Any("/admin/*path", func(c *gin.Context) {
			utils.RespondError(c, http.StatusServiceUnavailable, "admin_unavailable", "Panel de administración no disponible: falta la migración 010")
		})
	}

	r.GET("/health", func(c *gin.Context) {
		c.JSON(http.StatusOK, gin.H{
			"status":  "UP",
			"service": "auth-service",
		})
	})

	// Config pública de Google OAuth para el front: el client ID es público
	// por diseño (viaja en URLs visibles); el secret jamás sale del backend.
	// Así ningún cliente necesita --dart-define ni IDs quemados.
	r.GET("/auth/google-config", driveH.GetGoogleConfig)

	r.GET("/health/db", func(c *gin.Context) {
		ctx, cancel := context.WithTimeout(c.Request.Context(), 3*time.Second)
		defer cancel()
		if err := pool.Ping(ctx); err != nil {
			c.JSON(http.StatusServiceUnavailable, gin.H{
				"status": "DOWN",
				"error": gin.H{
					"code":    "db_unreachable",
					"message": err.Error(),
				},
			})
			return
		}
		var now time.Time
		var db, user string
		_ = pool.QueryRow(ctx, "select now(), current_database(), current_user").Scan(&now, &db, &user)
		grpcServing, grpcErr := grpcStatus.snapshot()
		c.JSON(http.StatusOK, gin.H{
			"status":   "UP",
			"database": db,
			"user":     user,
			"now":      now.UTC().Format(time.RFC3339),
			"checks": gin.H{
				"identity_users": cnt,
				"grpc":           gin.H{"serving": grpcServing, "error": grpcErr},
			},
		})
	})

	addr := ":" + cfg.Port
	log.Printf("Servidor de Auth corriendo en http://localhost%s", addr)
	if err := r.Run(addr); err != nil {
		log.Fatalf("Error al iniciar el servidor: %v", err)
	}
}

// grpcHealth conserva si el gRPC sigue sirviendo para exponerlo en
// /health/db (campo aditivo "grpc", sin cambiar los status HTTP). Así un
// fallo del Serve no deja a HTTP informando salud sin señal.
type grpcHealth struct {
	mu      sync.Mutex
	serving bool
	errMsg  string
}

func (h *grpcHealth) setServing() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.serving = true
	h.errMsg = ""
}

func (h *grpcHealth) setFailed(err error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.serving = false
	h.errMsg = err.Error()
}

func (h *grpcHealth) setStopped() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.serving = false
}

func (h *grpcHealth) snapshot() (bool, string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.serving, h.errMsg
}

// startGRPC sirve IdentityService (usuarios, verify y OAuth) para Social y
// Notes. Logging va afuera para auditar también los rechazos de clave.
func startGRPC(usersSvc *service.UsersService, jwtSvc *service.JWTService, driveSvc *service.DriveOAuthService, calendarSvc *service.CalendarOAuthService, oauthRepo *repository.OAuthRepository, userRepo *repository.UserRepository, cfg *config.Config, health *grpcHealth) {
	if cfg.InternalAPIKey == "" {
		log.Printf("gRPC identity: INTERNAL_API_KEY vacía, todas las llamadas fallarán (fail-closed)")
	}
	lis, err := net.Listen("tcp", ":"+cfg.GRPCPort)
	if err != nil {
		log.Fatalf("Error gRPC (puerto %s ocupado?): %v", cfg.GRPCPort, err)
	}
	s := grpc.NewServer(grpc.ChainUnaryInterceptor(
		interceptor.NewLogging(log.Default()),
		interceptor.NewInternalAuth(cfg.InternalAPIKey),
	))
	identityv1.RegisterIdentityServiceServer(s, grpchandler.NewIdentityServerWithPublicProfiles(usersSvc, jwtSvc, driveSvc, calendarSvc, oauthRepo, userRepo))
	go func() {
		log.Printf("Servidor gRPC de Identity en :%s", cfg.GRPCPort)
		serveGRPC(s, lis, cfg.GRPCPort, health)
	}()
}

// serveGRPC bloquea sirviendo y deja constancia del resultado en health para
// /health/db. Un Serve que termina (p. ej. Stop) queda registrado con su
// error en vez de morir en silencio; HTTP no se detiene por esto.
func serveGRPC(s *grpc.Server, lis net.Listener, port string, health *grpcHealth) {
	health.setServing()
	if err := s.Serve(lis); err != nil {
		health.setFailed(err)
		log.Printf("gRPC detenido en :%s: %v", port, err)
		return
	}
	// No debería pasar (Serve solo vuelve con error), pero nunca mentir.
	health.setStopped()
	log.Printf("gRPC detenido en :%s", port)
}

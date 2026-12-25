package main

import (
	"context"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/calendar"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/config"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/discord"
	identityv1 "github.com/kurovoxx/tallerintegracion3/back/social/internal/gen/identityv1"
	socialv1 "github.com/kurovoxx/tallerintegracion3/back/social/internal/gen/socialv1"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/githubapp"
	grpcHandler "github.com/kurovoxx/tallerintegracion3/back/social/internal/handler/grpc"
	httpHandler "github.com/kurovoxx/tallerintegracion3/back/social/internal/handler/http"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/identity"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/interceptor"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/mail"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/stream"
	"google.golang.org/grpc"
)

func corsMiddleware() gin.HandlerFunc {
	origin := strings.TrimSpace(os.Getenv("FRONT_ORIGIN"))
	if origin == "" {
		origin = "*"
	}
	return func(c *gin.Context) {
		c.Writer.Header().Set("Access-Control-Allow-Origin", origin)
		c.Writer.Header().Set("Access-Control-Allow-Headers", "Content-Type, Authorization, X-User-Id")
		c.Writer.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
		if c.Request.Method == http.MethodOptions {
			c.AbortWithStatus(http.StatusNoContent)
			return
		}
		c.Next()
	}
}

func main() {
	cfg := config.Load()
	log.Printf("config social: DATABASE_URL set=%v PORT=%s", cfg.DatabaseURL != "", cfg.Port)

	// Espera a que Postgres acepte conexiones (retry con backoff lineal).
	// Al desplegar en k8s el contenedor puede arrancar antes que Postgres;
	// sin esto el servicio muere con log.Fatalf al primer intento.
	var pool *pgxpool.Pool
	var err error
	const maxDBIntents = 30
	for i := 0; i < maxDBIntents; i++ {
		ctxInt, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		pool, err = repository.NewPool(ctxInt, cfg.DatabaseURL)
		if err == nil {
			err = pool.Ping(ctxInt)
		}
		cancel()
		if err == nil {
			break
		}
		if pool != nil {
			pool.Close()
		}
		log.Printf("social: esperando a Postgres (intento %d/%d): %v", i+1, maxDBIntents, err)
		time.Sleep(time.Duration(i+1) * time.Second)
	}
	if err != nil {
		log.Fatalf("social: no se pudo conectar a Postgres tras %d intentos: %v", maxDBIntents, err)
	}
	defer pool.Close()
	log.Println("Postgres conectado OK (social)")

	var cnt int
	if err := pool.QueryRow(context.Background(), "select count(*) from social.groups").Scan(&cnt); err != nil {
		log.Printf("check social.groups: %v (schema puede no existir aún — corre agentSql.md)", err)
	} else {
		log.Printf("DB check: social.groups count=%d", cnt)
	}
	// Sin estas tablas el gate rechaza toda petición autenticada (503) y el
	// borrado de cuenta queda pending para siempre: mejor no arrancar.
	if err := repository.VerifyAccountDeletionSchema(context.Background(), pool); err != nil {
		log.Fatalf("%v", err)
	}

	runServer(pool, cfg)
}

func runServer(pool *pgxpool.Pool, cfg *config.Config) {
	groupRepo := repository.NewGroupRepository(pool)
	deletionRepo := repository.NewAccountDeletionRepository(pool)
	defer deletionRepo.Close()
	deletionSvc, err := service.NewAccountDeletionService(deletionRepo, cfg.NotesGRPCAddr, cfg.InternalKey)
	if err != nil {
		log.Fatalf("notes account deletion gRPC: %v", err)
	}
	defer deletionSvc.Close()
	chatClient := streamClientFor(cfg)
	deletionSvc.SetChatMembership(chatClient)
	streamRepo := repository.NewStreamRepository(pool)
	groupSvc := service.NewGroupService(groupRepo, streamNotifierFor(cfg, streamRepo))
	groupSvc.SetAccountTargetGate(deletionRepo)
	// Salir/expulsar/banear/borrar cuenta quita al usuario del canal Stream.
	groupSvc.SetChatMembership(chatClient)
	// Cliente Identity por gRPC con conexión compartida (directorio y
	// Calendar). La conexión es perezosa: Auth caído no impide arrancar;
	// cada operación falla controlada y se recupera solo al volver Auth.
	// Vive lo que el proceso (Close idempotente al salir).
	identityConn, err := identity.DialConn(cfg.IdentityGRPCAddr)
	if err != nil {
		log.Fatalf("identity grpc: dirección inválida %q: %v", cfg.IdentityGRPCAddr, err)
	}
	defer identityConn.Close()
	// Directorio Identity por gRPC para nombres en GET /groups/{id}/members
	// (best-effort: sin Auth responde solo IDs, sin romper).
	groupSvc.SetUserDirectory(identity.NewGRPCUserDirectory(identity.NewGRPCClientWithConn(identityConn, cfg.InternalKey, 5*time.Second)))

	todoRepo := repository.NewTodoRepository(pool)
	todoSvc := service.NewTodoService(todoRepo)
	todoH := httpHandler.NewTodoHandler(todoSvc)

	sprintRepo := repository.NewSprintRepository(pool)
	sprintSvc := service.NewSprintService(sprintRepo)
	sprintH := httpHandler.NewSprintHandler(sprintSvc)

	hoursRepo := repository.NewHoursRepository(pool)
	hoursSvc := service.NewHoursService(hoursRepo)
	hoursH := httpHandler.NewHoursHandler(hoursSvc)

	meetingRepo := repository.NewMeetingRepository(pool)
	discordRepo := repository.NewDiscordRepository(pool)
	discordSvc := service.NewDiscordService(discordRepo)
	discordH := httpHandler.NewDiscordHandler(discordSvc)
	meetingSvc := service.NewMeetingService(meetingRepo,
		service.NewMultiMeetingNotifier(
			calendarNotifierFor(cfg, meetingRepo, identityConn),
			service.NewDiscordMeetingNotifier(discordRepo, discord.NewWebhookClient()),
			service.NewStreamMessageNotifier(streamRepo, streamClientFor(cfg)),
			service.NewMeetingMailNotifier(meetingRepo, newMeetingMailer(cfg)),
		))
	meetingH := httpHandler.NewMeetingHandler(meetingSvc)
	notifH := httpHandler.NewNotificationHandler(service.NewNotificationService(meetingRepo))

	// Invitaciones a grupos.
	groupInviteRepo := repository.NewGroupInvitationRepository(pool)
	groupInviteSvc := service.NewGroupInvitationService(groupInviteRepo)
	groupInviteH := httpHandler.NewGroupInvitationHandler(groupInviteSvc)

	streamTokenSvc := service.NewStreamTokenServiceWithKey(streamRepo, cfg.StreamSecret, cfg.StreamAPIKey)
	// Sincronización server-side de membresía del canal al emitir tokens:
	// MockClient en modo mock (sin red), RESTClient en modo real.
	streamTokenSvc.SetClient(streamClientFor(cfg))
	streamH := httpHandler.NewStreamHandler(streamTokenSvc)

	startGRPC(groupSvc, deletionSvc, cfg)

	viewSvc := service.NewViewService(groupSvc, todoSvc, sprintSvc, meetingSvc)
	viewH := httpHandler.NewViewHandler(groupSvc, viewSvc)

	githubH := httpHandler.NewGitHubHandler(
		service.NewGitHubService(repository.NewGitHubRepository(pool), githubClientFor(cfg)),
		cfg.GitHubReturnURL,
	)

	startGin(groupSvc, todoH, sprintH, hoursH, meetingH, notifH, discordH, viewH, streamH, groupInviteH, githubH, deletionRepo, pool, cfg)
}

// githubClientFor arma el cliente de la GitHub App. Si falta configuración
// devuelve nil y la integración responde 503 github_not_configured.
func githubClientFor(cfg *config.Config) service.GitHubAPI {
	keyPEM := cfg.GitHubPrivateKey
	if keyPEM == "" && cfg.GitHubPrivateKeyPath != "" {
		raw, err := os.ReadFile(cfg.GitHubPrivateKeyPath)
		if err != nil {
			log.Printf("github app: no se pudo leer GITHUB_APP_PRIVATE_KEY_PATH: %v", err)
		}
		keyPEM = string(raw)
	}
	appID, _ := strconv.ParseInt(strings.TrimSpace(cfg.GitHubAppID), 10, 64)
	ghCfg := githubapp.Config{
		AppID:         appID,
		Slug:          strings.TrimSpace(cfg.GitHubAppSlug),
		ClientID:      strings.TrimSpace(cfg.GitHubClientID),
		ClientSecret:  strings.TrimSpace(cfg.GitHubClientSecret),
		WebhookSecret: cfg.GitHubWebhookSecret,
		APIBaseURL:    strings.TrimSpace(cfg.GitHubAPIBaseURL),
	}
	if keyPEM != "" {
		key, err := githubapp.ParsePrivateKey(keyPEM)
		if err != nil {
			log.Printf("github app: clave privada inválida: %v", err)
		}
		ghCfg.PrivateKey = key
	}
	if !ghCfg.Ready() {
		log.Printf("github app: sin configurar (faltan GITHUB_APP_ID/SLUG/CLIENT_ID/CLIENT_SECRET/PRIVATE_KEY/GITHUB_WEBHOOK_SECRET); integración desactivada")
		return nil
	}
	log.Printf("github app: configurada (app_id=%d slug=%s)", appID, ghCfg.Slug)
	return githubapp.NewClient(ghCfg, nil)
}

// startGRPC sirve SocialService (membresía/admin/limpieza) para Notes e
// Identity. Logging va afuera para auditar también los rechazos de clave.
func startGRPC(groupSvc *service.GroupService, deletionSvc *service.AccountDeletionService, cfg *config.Config) {
	if cfg.InternalKey == "" {
		log.Printf("gRPC social: INTERNAL_API_KEY vacía, todas las llamadas fallarán (fail-closed)")
	}
	lis, err := net.Listen("tcp", ":"+cfg.GRPCPort)
	if err != nil {
		log.Fatalf("Error gRPC (puerto %s ocupado?): %v", cfg.GRPCPort, err)
	}
	s := grpc.NewServer(grpc.ChainUnaryInterceptor(
		interceptor.NewLogging(log.Default()),
		interceptor.NewInternalAuth(cfg.InternalKey),
	))
	socialv1.RegisterSocialServiceServer(s, grpcHandler.NewSocialServer(groupSvc, deletionSvc))
	go func() {
		log.Printf("Servidor gRPC de Social en :%s", cfg.GRPCPort)
		if err := s.Serve(lis); err != nil {
			log.Printf("gRPC detenido: %v", err)
		}
	}()
}

func calendarNotifierFor(cfg *config.Config, meetingRepo *repository.MeetingRepository, identityConn *grpc.ClientConn) service.MeetingCreatedNotifier {
	// CALENDAR_MODE=mock (default): sync simulado, sin llamar a Google ni a Auth.
	// Persiste un google_calendar_event_id falso para verificar el cableado E2E.
	if strings.ToLower(strings.TrimSpace(cfg.CalendarMode)) != "real" {
		log.Printf("calendar sync: modo mock (CALENDAR_MODE=%s)", cfg.CalendarMode)
		return service.NewCalendarMeetingNotifier(
			&service.StubCalendarGateway{},
			calendar.NewMockClient(),
			meetingRepo,
		)
	}
	// CALENDAR_MODE=real: token vía Auth gRPC + API REST de Google.
	// Sin validación bloqueante: si Auth está caído al arrancar, Social igual
	// inicia y cada operación falla controlada (Unavailable) hasta que Auth
	// vuelve, gracias a la conexión perezosa. La distinción revocación vs
	// clave mala se hace por mensaje de dominio en el gateway, no al arrancar.
	log.Printf("calendar sync: modo real contra Identity gRPC %s (degradable si Auth está caído)", cfg.IdentityGRPCAddr)
	return service.NewCalendarMeetingNotifier(
		&service.GRPCalendarGateway{Client: identityv1.NewIdentityServiceClient(identityConn), Key: cfg.InternalKey},
		calendar.NewRESTClient(),
		meetingRepo,
	)
}

// newMeetingMailer arma el mailer de avisos (tarea 3_5_15, remitente noreply).
// Sin SMTP configurado el notifier hace skip silencioso por reunión.
func newMeetingMailer(cfg *config.Config) *mail.MeetingMailer {
	m := &mail.MeetingMailer{
		Host:     cfg.SMTPHost,
		Port:     cfg.SMTPPort,
		Username: cfg.SMTPUsername,
		Password: cfg.SMTPPassword,
	}
	if !m.Ready() {
		log.Printf("meeting mail: SMTP sin configurar, avisos por mail desactivados")
	}
	return m
}

func streamClientFor(cfg *config.Config) stream.Client {
	// STREAM_MODE=mock (default): sin llamar a Stream.
	if strings.ToLower(strings.TrimSpace(cfg.StreamMode)) != "real" {
		return stream.NewMockClient()
	}
	return stream.NewRESTClient(cfg.StreamAPIKey, cfg.StreamSecret)
}

func streamNotifierFor(cfg *config.Config, streamRepo *repository.StreamRepository) service.GroupCreatedNotifier {
	// STREAM_MODE=mock (default): canal simulado, sin llamar a Stream.
	// Persiste un channel_id falso para verificar el cableado E2E.
	if strings.ToLower(strings.TrimSpace(cfg.StreamMode)) != "real" {
		log.Printf("stream sync: modo mock (STREAM_MODE=%s)", cfg.StreamMode)
		return service.NewStreamChannelNotifier(streamRepo, streamClientFor(cfg))
	}
	// STREAM_MODE=real: creación vía API de Stream Chat con API key/secret.
	log.Printf("stream sync: modo real")
	return service.NewStreamChannelNotifier(
		streamRepo,
		streamClientFor(cfg),
	)
}

func startGin(groupSvc *service.GroupService, todoH *httpHandler.TodoHandler, sprintH *httpHandler.SprintHandler, hoursH *httpHandler.HoursHandler, meetingH *httpHandler.MeetingHandler, notifH *httpHandler.NotificationHandler, discordH *httpHandler.DiscordHandler, viewH *httpHandler.ViewHandler, streamH *httpHandler.StreamHandler, groupInviteH *httpHandler.GroupInvitationHandler, githubH *httpHandler.GitHubHandler, deletionGate middleware.AccountAccessGate, pool *pgxpool.Pool, cfg *config.Config) {
	validator := &middleware.SimpleHS256Validator{
		Secret:   []byte(cfg.JWTSecret),
		Issuer:   "apuntes-auth",
		Audience: "apuntes-client",
	}
	authMw := middleware.NewAuthMiddleware(validator, deletionGate)
	groupHandler := httpHandler.NewGroupHandler(groupSvc)

	r := gin.Default()
	r.Use(corsMiddleware())

	r.GET("/health", func(c *gin.Context) {
		c.JSON(http.StatusOK, gin.H{"status": "UP", "service": "social-service"})
	})

	r.GET("/health/db", func(c *gin.Context) {
		ctx, cancel := context.WithTimeout(c.Request.Context(), 3*time.Second)
		defer cancel()
		if err := pool.Ping(ctx); err != nil {
			c.JSON(http.StatusServiceUnavailable, gin.H{
				"status": "DOWN",
				"error":  gin.H{"code": "db_unreachable", "message": err.Error()},
			})
			return
		}
		var now time.Time
		var db, user string
		_ = pool.QueryRow(ctx, "select now(), current_database(), current_user").Scan(&now, &db, &user)
		var cnt int
		_ = pool.QueryRow(ctx, "select count(*) from social.groups").Scan(&cnt)
		c.JSON(http.StatusOK, gin.H{
			"status":   "UP",
			"database": db,
			"user":     user,
			"now":      now.UTC().Format(time.RFC3339),
			"checks":   gin.H{"social_groups": cnt},
		})
	})

	protected := r.Group("")
	protected.Use(authMw.RequireAuth())
	pushRepo := repository.PushRepository{Pool: pool}
	var push *service.PushService
	if cfg.FCMProjectID != "" {
		var err error
		push, err = service.NewPushService(pushRepo, cfg.FCMProjectID, cfg.FCMCredentials)
		if err != nil {
			log.Print("FCM desactivado: revisar credenciales de Google")
		} else {
			go push.Run(context.Background())
		}
	}
	httpHandler.RegisterPushRoutes(protected, pushRepo, push != nil)
	{
		groupHandler.RegisterRoutes(protected)
		viewH.RegisterRoutes(protected) // payloads de vistas (2_3_14 y 2_3_15)

		protected.POST("/groups/:id/todo", todoH.CreateTodo)
		protected.GET("/groups/:id/todo", todoH.ListTodos)
		protected.PATCH("/groups/:id/todo/:taskId", todoH.UpdateTodo)
		protected.DELETE("/groups/:id/todo/:taskId", todoH.DeleteTodo)
		protected.GET("/groups/:id/sprint-sheets", sprintH.ListSheets)
		protected.GET("/groups/:id/sprint-sheets/remaining", sprintH.SprintRemaining)
		protected.POST("/groups/:id/sprint-sheets", sprintH.CreateSheet)
		protected.PATCH("/groups/:id/sprint-sheets/:sheetId", sprintH.UpdateSheet)
		protected.DELETE("/groups/:id/sprint-sheets/:sheetId", sprintH.DeleteSheet)
		protected.POST("/groups/:id/sprint-sheet", sprintH.CreateSprintTask)
		protected.GET("/groups/:id/sprint-sheet", sprintH.ListSprintTasks)
		protected.PATCH("/groups/:id/sprint-sheet/:taskId", sprintH.UpdateSprintTask)
		protected.DELETE("/groups/:id/sprint-sheet/:taskId", sprintH.DeleteSprintTask)
		protected.POST("/sprint-sheet/:taskId/hours", hoursH.LogHours)
		protected.GET("/sprint-sheet/:taskId/hours", hoursH.ListHours)
		protected.POST("/groups/:id/meetings", meetingH.CreateMeeting)
		protected.GET("/groups/:id/meetings", meetingH.ListMeetings)
		protected.GET("/notifications/me", notifH.ListMine)
		protected.POST("/notifications/:id/read", notifH.MarkRead)
		protected.DELETE("/notifications/:id", notifH.Delete)
		groupInviteH.RegisterRoutes(protected)
		protected.GET("/groups/:id/stream-token", streamH.Token)
		discordH.RegisterRoutes(protected)
		githubH.RegisterRoutes(protected)
	}

	// GitHub llama sin JWT: el callback se valida con state + OAuth y el
	// webhook con X-Hub-Signature-256.
	githubH.RegisterPublicRoutes(r)

	// Interno servicio-a-servicio (Notes → Social): secreto compartido, sin JWT.
	// Tarea 3_5_4: checks is_admin/member + member-emails para share.
	internalH := httpHandler.NewInternalHandler(groupSvc)
	internal := r.Group("/internal")
	internal.Use(middleware.RequireInternalKey(cfg.InternalKey))
	{
		internal.GET("/groups/:id/members", internalH.Members)
		internal.GET("/groups/:id/member-emails", internalH.MemberEmails)
	}

	addr := ":" + cfg.Port
	log.Printf("Social service corriendo en http://localhost%s", addr)
	if err := r.Run(addr); err != nil {
		log.Fatalf("Error iniciando social service: %v", err)
	}
}

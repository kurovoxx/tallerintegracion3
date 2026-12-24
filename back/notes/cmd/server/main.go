package main

import (
	"context"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/aitutor"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/config"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	identityv1 "github.com/kurovoxx/tallerintegracion3/back/notes/internal/gen/identityv1"
	notesv1 "github.com/kurovoxx/tallerintegracion3/back/notes/internal/gen/notesv1/v1"
	grpcHandler "github.com/kurovoxx/tallerintegracion3/back/notes/internal/handler/grpc"
	httpHandler "github.com/kurovoxx/tallerintegracion3/back/notes/internal/handler/http"
	notesIdentity "github.com/kurovoxx/tallerintegracion3/back/notes/internal/identity"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/interceptor"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/service"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
)

func main() {
	cfg := config.Load()
	log.Printf("config notes: DATABASE_URL set=%v PORT=%s STORAGE=%s", cfg.DatabaseURL != "", cfg.Port, cfg.StorageMode)

	if cfg.DatabaseURL == "" {
		log.Println("notes: DATABASE_URL vacío — levantando con stores en memoria (modo mock)")
		if strings.EqualFold(strings.TrimSpace(cfg.StorageMode), "drive") {
			log.Println("notes: ADVERTENCIA STORAGE_MODE=drive sin DATABASE_URL — sin identity.oauth_connections no hay tokens, se usa mock")
		}
		runServerMemory(drive.NewMockClient(), cfg)
		return
	}

	// Espera a que Postgres acepte conexiones (retry con backoff lineal).
	// Al desplegar en k8s el contenedor puede arrancar antes que Postgres;
	// sin esto el servicio muere con log.Fatalf al primer intento.
	var p *pgxpool.Pool
	var err error
	const maxDBIntents = 30
	for i := 0; i < maxDBIntents; i++ {
		ctxInt, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		p, err = repository.NewPool(ctxInt, cfg.DatabaseURL)
		if err == nil {
			err = p.Ping(ctxInt)
		}
		cancel()
		if err == nil {
			break
		}
		if p != nil {
			p.Close()
		}
		log.Printf("notes: esperando a Postgres (intento %d/%d): %v", i+1, maxDBIntents, err)
		time.Sleep(time.Duration(i+1) * time.Second)
	}
	if err != nil {
		log.Fatalf("notes: no se pudo conectar a Postgres tras %d intentos: %v", maxDBIntents, err)
	}
	defer p.Close()
	log.Println("Postgres conectado OK (notes)")
	var cnt int
	if err := p.QueryRow(context.Background(), "select count(*) from notes.notes").Scan(&cnt); err != nil {
		log.Printf("check notes.notes: %v (schema puede no existir aún)", err)
	} else {
		log.Printf("DB check: notes.notes count=%d", cnt)
	}
	// Sin estas tablas el gate rechaza toda petición autenticada (503) y el
	// borrado de cuenta queda pending para siempre: mejor no arrancar.
	if err := repository.VerifyAccountDeletionSchema(context.Background(), p); err != nil {
		log.Fatalf("%v", err)
	}
	runServer(p, selectDriveClient(p, cfg), cfg)
}

// selectDriveClient elige el cliente Drive según STORAGE_MODE.
// Con "drive" usa la API oficial con tokens de Identity vía gRPC (tarea
// 3_4_6): Identity renueva el access_token, Notes solo lo consume. La
// conexión es perezosa y compartida toda la vida del proceso; si Identity
// está caído, cada operación falla controlada hasta que vuelve.
// En cualquier otro caso (o sin BD) usa el mock en memoria.
func selectDriveClient(p *pgxpool.Pool, cfg *config.Config) drive.Client {
	if !strings.EqualFold(strings.TrimSpace(cfg.StorageMode), "drive") {
		log.Printf("notes: Drive mock activado (STORAGE_MODE=%s)", cfg.StorageMode)
		mock := drive.NewMockClient()
		if failures, err := strconv.Atoi(strings.TrimSpace(os.Getenv("NOTES_TEST_DRIVE_REVOKE_FAILURES"))); err == nil && failures > 0 {
			mock.InjectRevokeFailures(failures, nil)
		}
		return mock
	}
	return newGRPCDriveClient(cfg)
}

// newGRPCDriveClient conecta con Identity y devuelve el cliente Drive real.
// Solo una dirección malformada (error de configuración) detiene el arranque;
// Identity caído degrada por operación, sin bloquear ni usar tokens ficticios.
func newGRPCDriveClient(cfg *config.Config) drive.Client {
	conn, err := grpc.NewClient(strings.TrimSpace(cfg.IdentityGRPCAddr), grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		log.Fatalf("notes: IDENTITY_GRPC_ADDR inválida %q: %v", cfg.IdentityGRPCAddr, err)
	}
	if strings.TrimSpace(cfg.InternalAPIKey) == "" {
		log.Println("notes: sin INTERNAL_API_KEY, Identity rechazará las llamadas gRPC")
	}
	trackGRPCConn(conn) // cierre en shutdown (ver startServers)
	log.Println("notes: Drive real activado (STORAGE_MODE=drive, drive/v3, tokens vía Identity gRPC)")
	return drive.NewRealDriveClient(&drive.GRPCOAuthTokenProvider{
		Client: identityv1.NewIdentityServiceClient(conn),
		Key:    cfg.InternalAPIKey,
	})
}

// injectIdentityProfiles inyecta el cliente Identity de perfiles: resuelve
// public_id → UUID (listado por perfil) y UUID de autor → código público
// (listados de guardados y públicos). Sin IDENTITY_GRPC_ADDR no inyecta nada.
func injectIdentityProfiles(svc *service.NoteService, cfg *config.Config) {
	client := newPublicProfileResolver(cfg)
	if client == nil {
		return
	}
	svc.SetPublicProfileResolver(client)
	svc.SetAuthorPublicIDResolver(client)
	svc.SetAuthorPublicProfileResolver(client)
}

// newPublicProfileResolver construye el cliente Identity que resuelve
// public_id → UUID. Es independiente de STORAGE_MODE: se inyecta siempre, y si
// Identity no está disponible cada llamada falla con 503 sin tumbar Notes.
func newPublicProfileResolver(cfg *config.Config) *notesIdentity.PublicProfileClient {
	addr := strings.TrimSpace(cfg.IdentityGRPCAddr)
	if addr == "" {
		return nil
	}
	conn, err := grpc.NewClient(addr, grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		log.Fatalf("notes: IDENTITY_GRPC_ADDR inválida %q: %v", addr, err)
	}
	if strings.TrimSpace(cfg.InternalAPIKey) == "" {
		log.Println("notes: sin INTERNAL_API_KEY, Identity rechazará ResolvePublicProfile")
	}
	trackGRPCConn(conn)
	return notesIdentity.NewPublicProfileClient(identityv1.NewIdentityServiceClient(conn), cfg.InternalAPIKey, cfg.SocialTimeout)
}

// grpcConns son las conexiones gRPC compartidas (vida del proceso).
var grpcConns []*grpc.ClientConn

func trackGRPCConn(conn *grpc.ClientConn) {
	grpcConns = append(grpcConns, conn)
}

func closeGRPCConns() {
	for _, c := range grpcConns {
		_ = c.Close() // idempotente
	}
	grpcConns = nil
}

func runServer(pool *pgxpool.Pool, driveClient drive.Client, cfg *config.Config) {
	noteStore := service.NewPGNoteStore(pool)
	attStore := service.NewPGAttachmentStore(pool)
	savedStore := service.NewPGSavedStore(pool)
	likeStore := service.NewPGLikeStore(pool)
	sharedStore := service.NewPGSharedStore(pool)
	publicSnapshotStore := service.NewPGPublicSnapshotStore(pool)
	deletionRepo := repository.NewAccountDeletionRepository(pool)
	defer deletionRepo.Close()
	social, members := newSocialAdapters(cfg)
	svc := service.NewNoteService(noteStore, attStore, savedStore, likeStore, sharedStore, driveClient, social)
	svc.SetPublicSnapshotStore(publicSnapshotStore)
	svc.SetPublicViewerBaseURL(cfg.PublicViewerURL)
	svc.SetPublicAppURL(cfg.PublicAppURL)
	injectIdentityProfiles(svc, cfg)
	locationStore := service.NewPGDriveLocationStore(pool)
	if err := locationStore.EnsureSchema(context.Background()); err != nil {
		log.Printf("notes: drive location schema unavailable: %v", err)
	} else {
		svc.SetDriveLocationStore(locationStore)
	}
	if err := repository.VerifyTutorConversationSchema(context.Background(), pool); err != nil {
		log.Printf("notes: historial del tutor IA desactivado (aplicar migración 009): %v", err)
	} else {
		tutorConversationStore = service.NewPGTutorConversationStore(pool)
		log.Print("notes: historial del tutor IA activado (notes.ai_conversations)")
	}
	if err := repository.VerifyTutorConsentSchema(context.Background(), pool); err != nil {
		log.Printf("notes: lectura de adjuntos del tutor desactivada (aplicar migración 010): %v", err)
	} else {
		tutorConsentStore = service.NewPGTutorConsentStore(pool)
		// La 010 también añade ai_messages.attachments: estados de adjuntos
		// en el historial.
		if r, ok := tutorConversationStore.(interface{ EnableAttachmentMetadata() }); ok {
			r.EnableAttachmentMetadata()
		}
	}
	driveAccountStore := service.NewPGDriveEmailStore(pool)
	svc.SetDriveAccountResolver(driveAccountStore)
	svc.SetAccountDeletionRepository(deletionRepo)
	// Directorio de correos para share restricted: adaptador HTTP real a Social
	// (o memoria solo con DEV_SEED_SOCIAL explícito).
	svc.SetMemberDirectory(members)
	// Restricted: conceder a la cuenta Google Drive real de cada miembro
	// (identity.oauth_connections.external_account_email), no al correo de
	// registro. El adaptador Social provee los user_id; el correo sale de BD.
	if memberIDs, ok := members.(service.MemberUserIDs); ok && pool != nil {
		svc.SetDriveEmailDirectory(service.NewDriveEmailDirectory(memberIDs, service.NewPGDriveEmailStore(pool)))
	}
	studySvc := service.NewStudyService(repository.NewStudyRepository(pool), driveClient)
	if err := studySvc.VerifySchema(context.Background()); err != nil {
		log.Printf("notes: Zona de estudio deshabilitada (aplicar migración 011): %v", err)
		studySvc = nil
	} else {
		log.Print("notes: Zona de estudio activada (migración 011)")
		studySvc.SetPublicViewerBaseURL(cfg.PublicViewerURL)
		studySnapshotRepo := repository.NewPublicStudySnapshotRepository(pool)
		if err := studySnapshotRepo.VerifySchema(context.Background()); err != nil {
			log.Printf("notes: enlaces públicos de flashcards deshabilitados (aplicar migración 013): %v", err)
		} else {
			studySvc.SetPublicSnapshotStore(studySnapshotRepo)
			log.Print("notes: enlaces públicos de flashcards activados (migración 013)")
		}
	}
	startServers(svc, studySvc, cfg, deletionRepo)
}

func runServerMemory(driveClient drive.Client, cfg *config.Config) {
	noteStore := service.NewMemoryNoteStore()
	attStore := service.NewMemoryAttachmentStore()
	savedStore := service.NewMemorySavedStore()
	likeStore := service.NewMemoryLikeStore()
	likeStore.SetNoteStore(noteStore)
	sharedStore := service.NewMemorySharedStore()
	social, members := newSocialAdapters(cfg)

	svc := service.NewNoteService(noteStore, attStore, savedStore, likeStore, sharedStore, driveClient, social)
	svc.SetPublicSnapshotStore(service.NewMemoryPublicSnapshotStore())
	svc.SetPublicViewerBaseURL(cfg.PublicViewerURL)
	svc.SetPublicAppURL(cfg.PublicAppURL)
	injectIdentityProfiles(svc, cfg)
	svc.SetMemberDirectory(members)
	tutorConversationStore = service.NewMemoryTutorConversationStore()
	tutorConsentStore = service.NewMemoryTutorConsentStore()
	startServers(svc, nil, cfg, nil)
}

// socialGRPCWithPermissions completa el adaptador gRPC con la consulta de
// permisos delegados (CanShareNotes) vía HTTP interno.
type socialGRPCWithPermissions struct {
	*service.SocialGRPCAdapter
	perms *service.SocialHTTPAdapter
}

func (s *socialGRPCWithPermissions) CanShareNotes(ctx context.Context, userID, groupID string) (bool, error) {
	return s.perms.CanShareNotes(ctx, userID, groupID)
}

// newSocialAdapters inyecta los adaptadores de Social: clientes HTTP reales
// contra SOCIAL_SERVICE_URL con timeout y degradación controlada. No hay
// adaptadores mock fijos en producción; los resolvers en memoria solo viven en
// los tests (service/store_memory.go).
func newSocialAdapters(cfg *config.Config) (service.SocialResolver, service.GroupMemberDirectory) {
	if cfg.SocialGRPCAddr != "" {
		adapter, err := service.NewSocialGRPCAdapter(cfg.SocialGRPCAddr, cfg.SocialTimeout, cfg.InternalAPIKey)
		if err != nil {
			log.Fatalf("notes: SOCIAL_GRPC_ADDR inválida: %v", err)
		}
		log.Printf("notes: adaptadores Social gRPC activados (addr=%s timeout=%s)", cfg.SocialGRPCAddr, cfg.SocialTimeout)
		// El permiso delegado can_share_notes no existe en el proto gRPC: se
		// consulta por el endpoint HTTP interno de Social.
		withPerms := &socialGRPCWithPermissions{
			SocialGRPCAdapter: adapter,
			perms:             service.NewSocialHTTPAdapter(cfg.SocialServiceURL, cfg.SocialTimeout, cfg.InternalAPIKey),
		}
		return withPerms, withPerms
	}
	adapter := service.NewSocialHTTPAdapter(cfg.SocialServiceURL, cfg.SocialTimeout, cfg.InternalAPIKey)
	log.Printf("notes: adaptadores Social HTTP activados (base=%s timeout=%s)", cfg.SocialServiceURL, cfg.SocialTimeout)
	return adapter, adapter
}

// newHTTPRouter arma el router Gin con middleware y rutas según
// agentApiContract.md. Extraído de startServers para compartir el validador
// JWT con el servidor gRPC.
func newHTTPRouter(svc *service.NoteService, study *service.StudyService, cfg *config.Config, authMw *middleware.AuthMiddleware) *gin.Engine {
	h := httpHandler.NewNoteHandler(svc)
	tutor := httpHandler.NewNoteTutorHandler(newNoteTutorService(svc, cfg))

	r := gin.Default()

	// health
	r.GET("/health", func(c *gin.Context) {
		c.JSON(http.StatusOK, gin.H{"status": "UP", "service": "notes-service"})
	})
	r.GET("/health/drive", func(c *gin.Context) {
		c.JSON(http.StatusOK, gin.H{"storage_mode": cfg.StorageMode})
	})

	// Enlaces públicos: fuera de auth y solo GET/OPTIONS. El CORS lo agrega
	// el gateway del front para evitar cabeceras duplicadas.
	r.GET("/public/notes/:token", h.GetPublicSnapshot)
	r.OPTIONS("/public/notes/:token", func(c *gin.Context) {
		c.Status(http.StatusNoContent)
	})
	var studyHandler *httpHandler.StudyHandler
	if study != nil {
		studyHandler = httpHandler.NewStudyHandler(study)
		r.GET("/public/flashcards/:token", studyHandler.GetPublicSnapshot)
		r.OPTIONS("/public/flashcards/:token", func(c *gin.Context) {
			c.Status(http.StatusNoContent)
		})
	}

	// rutas protegidas - estáticas primero para evitar conflicto con :id
	protected := r.Group("")
	protected.Use(authMw.RequireAuth())
	{
		protected.POST("/notes", h.Create)
		protected.GET("/notes/me", h.ListMy)
		protected.GET("/notes/saved", h.ListSaved)
		protected.GET("/notes/public", h.ListPublic)
		protected.POST("/notes/unshare-all", h.UnshareAll)
		protected.POST("/notes/reconcile", h.Reconcile)
		protected.POST("/notes/upload", h.UploadFile)
		protected.GET("/notes/:id/access", h.GetAccess)
		protected.POST("/notes/:id/attachments", h.UploadAttachment)
		protected.GET("/notes/:id/attachments/:attachmentId/content", h.AttachmentContent)
		protected.DELETE("/notes/:id/attachments/:attachmentId", h.DeleteAttachment)
		protected.POST("/notes/:id/save", h.Save)
		protected.DELETE("/notes/:id/save", h.Unsave)
		protected.GET("/notes/:id/stats", h.Stats)
		// Tutor de IA sobre el apunte (5_4_3): permisos de Notes + IA interna.
		protected.POST("/notes/:id/ai/ask", tutor.Ask)
		// Cuota del tutor del usuario (no consume cupo).
		protected.GET("/notes/:id/ai/quota", tutor.Quota)
		// Tutor multimodal: qué adjuntos usaría una pregunta (sin IA) y
		// consentimiento por usuario para enviar PDF e imágenes a Gemini.
		protected.POST("/notes/:id/ai/attachments/preview", tutor.PreviewAttachments)
		protected.GET("/notes/:id/ai/attachments/status", tutor.AttachmentStatus)
		protected.GET("/notes/ai/attachment-consent", tutor.GetConsent)
		protected.PUT("/notes/ai/attachment-consent", tutor.GrantConsent)
		protected.DELETE("/notes/ai/attachment-consent", tutor.RevokeConsent)
		// Historial persistente del tutor (migración notes 009).
		protected.GET("/notes/:id/ai/conversations", tutor.ListConversations)
		protected.POST("/notes/:id/ai/conversations", tutor.CreateConversation)
		protected.GET("/notes/:id/ai/conversations/:conversationId", tutor.GetConversation)
		protected.DELETE("/notes/:id/ai/conversations/:conversationId", tutor.DeleteConversation)
		protected.POST("/notes/:id/copy", h.Copy)
		protected.POST("/notes/:id/like", h.Like)
		protected.DELETE("/notes/:id/like", h.Unlike)
		protected.POST("/notes/:id/share", h.Share)
		protected.POST("/notes/:id/share-link", h.CreatePublicShareLink)
		protected.PATCH("/notes/:id", h.Patch)
		protected.DELETE("/notes/:id", h.Delete)
		protected.GET("/notes/:id", h.Get)
		protected.DELETE("/notes/shared/:sharedNoteId", h.Unshare)
		protected.GET("/groups/:id/notes", h.ListGroupNotes)

		if study != nil {
			sh := studyHandler
			protected.GET("/study/timers", sh.ListTimers)
			protected.POST("/study/timers", sh.CreateTimer)
			protected.PATCH("/study/timers/:id", sh.UpdateTimer)
			protected.DELETE("/study/timers/:id", sh.DeleteTimer)
			protected.GET("/study/sets", sh.ListSets)
			protected.POST("/study/sets", sh.CreateSet)
			protected.GET("/study/sets/:id", sh.GetSet)
			protected.PUT("/study/sets/:id", sh.UpdateSet)
			protected.DELETE("/study/sets/:id", sh.DeleteSet)
			protected.GET("/study/sets/:id/queue", sh.ListQueue)
			protected.POST("/study/sets/:id/share-link", sh.CreateShareLink)
			protected.POST("/study/cards/:id/review", sh.ReviewCard)
			protected.GET("/study/cards/:id/images/:side/content", sh.CardImage)
			protected.POST("/study/sessions", sh.CreateSession)
			protected.GET("/study/sessions", sh.ListSessions)
		}
	}
	// Apuntes públicos de un perfil por public_id (resuelto vía Identity gRPC;
	// sin exponer el UUID interno). PrivateNoStore va antes de RequireAuth para que
	// también los 401/423/503 lleven Cache-Control: private, no-store.
	publicProfileNotes := r.Group("")
	publicProfileNotes.Use(middleware.PrivateNoStore(), authMw.RequireAuth())
	publicProfileNotes.GET("/public-users/:public_id/notes", h.ListPublicByPublicID)
	return r
}

// newNoteTutorService arma el tutor de IA (5_4_3). Sin AI_SERVICE_URL el
// endpoint responde 503 ai_unavailable (no rompe el resto de Notes).
func newNoteTutorService(svc *service.NoteService, cfg *config.Config) *service.NoteTutorService {
	limits := service.DefaultNoteTutorLimits()
	limits.MaxContextChars = cfg.AITutorMaxContextChars
	if cfg.AITutorMaxAttachments > 0 {
		limits.MaxAttachments = cfg.AITutorMaxAttachments
	}
	if cfg.AITutorMaxAttachmentBytes > 0 {
		limits.MaxAttachmentBytes = cfg.AITutorMaxAttachmentBytes
	}
	if cfg.AITutorMaxTotalAttachmentBytes > 0 {
		limits.MaxTotalAttachmentBytes = cfg.AITutorMaxTotalAttachmentBytes
	}
	if cfg.AITutorMaxPDFPages > 0 {
		limits.MaxPDFPages = cfg.AITutorMaxPDFPages
	}
	if cfg.AITutorAttachmentFetchTimeout > 0 {
		limits.AttachmentFetchTimeout = cfg.AITutorAttachmentFetchTimeout
	}
	if cfg.AITutorAttachmentCacheTTL > 0 {
		limits.AttachmentCacheTTL = cfg.AITutorAttachmentCacheTTL
	}
	if cfg.AITutorAttachmentCacheBytes > 0 {
		limits.AttachmentCacheBytes = cfg.AITutorAttachmentCacheBytes
	}
	var client aitutor.Client
	if c := aitutor.NewHTTPClient(cfg.AIServiceURL, cfg.InternalAPIKey, cfg.AITutorTimeout); c != nil {
		client = c
		log.Printf("notes: tutor IA activado (base=%s timeout=%s contexto=%d caracteres)", cfg.AIServiceURL, cfg.AITutorTimeout, limits.MaxContextChars)
	} else {
		log.Print("notes: tutor IA desactivado (AI_SERVICE_URL vacía)")
	}
	tutor := service.NewNoteTutorService(svc, client, limits)
	if tutorConversationStore != nil {
		tutor.SetConversationStore(tutorConversationStore)
	}
	if tutorConsentStore != nil {
		tutor.SetConsentStore(tutorConsentStore)
		log.Printf("notes: tutor IA lee PDF e imágenes con consentimiento (máx. %d adjuntos, %d MB c/u, %d MB en total, %d páginas por PDF)",
			limits.MaxAttachments, limits.MaxAttachmentBytes>>20, limits.MaxTotalAttachmentBytes>>20, limits.MaxPDFPages)
	} else {
		log.Print("notes: tutor IA sin lectura de adjuntos (aplicar migración 010)")
	}
	return tutor
}

// tutorConversationStore: historial persistente del tutor. Lo fija runServer
// solo si la migración notes 009 está aplicada; sin él, el tutor responde
// 503 ai_history_unavailable sin afectar al resto de Notes.
var tutorConversationStore service.TutorConversationStore

// tutorConsentStore: consentimiento de adjuntos del tutor (migración 010).
// nil = el tutor nunca envía adjuntos a Gemini.
var tutorConsentStore service.TutorConsentStore

// startServers levanta en paralelo el HTTP (Gin, :PORT) y el gRPC
// (NotesService, :NOTES_GRPC_PORT) con un apagado gracioso coordinado por
// SIGINT/SIGTERM. Ambos comparten el mismo *service.NoteService y validador
// HS256, de modo que la semántica HTTP y gRPC es idéntica (dual-serve).
func startServers(svc *service.NoteService, study *service.StudyService, cfg *config.Config, deletionGate middleware.AccountAccessGate) {
	// JWT validator HS256 (compartido HTTP + gRPC).
	validator := &middleware.SimpleHS256Validator{
		Secret:   []byte(cfg.JWTSecret),
		Issuer:   "apuntes-auth",
		Audience: "apuntes-client",
	}
	authMw := middleware.NewAuthMiddleware(validator, deletionGate)
	router := newHTTPRouter(svc, study, cfg, authMw)

	// gRPC: logging afuera para auditar también los rechazos de auth; el
	// router aplica JWT a los RPCs de usuario y x-internal-key a UnshareAll.
	grpcSrv := grpc.NewServer(grpc.ChainUnaryInterceptor(
		interceptor.NewLogging(log.Default()),
		interceptor.NewAuthRouter(
			interceptor.NewJWTAuth(validator, deletionGate),
			interceptor.NewInternalAuth(cfg.InternalAPIKey),
		),
	))
	notesv1.RegisterNotesServiceServer(grpcSrv, grpcHandler.NewNotesServer(svc))

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	interval := cfg.ReconcileInterval
	if interval <= 0 {
		interval = 30 * time.Second
	}
	reconcileDone := make(chan struct{})
	go func() {
		defer close(reconcileDone)
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if err := svc.ReconcilePendingNotes(ctx); err != nil && ctx.Err() == nil {
					log.Printf("notes: reconciliation failed: %v", err)
				}
			}
		}
	}()

	// HTTP (Gin)
	httpAddr := ":" + cfg.Port
	httpSrv := &http.Server{Addr: httpAddr, Handler: router, ReadHeaderTimeout: 10 * time.Second}
	httpDone := make(chan error, 1)
	go func() { httpDone <- httpSrv.ListenAndServe() }()
	log.Printf("notes: HTTP (Gin) escuchando en http://localhost%s", httpAddr)

	// gRPC (NotesService)
	grpcAddr := ":" + cfg.GRPCPort
	grpcLis, err := net.Listen("tcp", grpcAddr)
	if err != nil {
		log.Fatalf("notes: no se pudo escuchar gRPC en %s: %v", grpcAddr, err)
	}
	grpcDone := make(chan error, 1)
	go func() { grpcDone <- grpcSrv.Serve(grpcLis) }()
	log.Printf("notes: gRPC (NotesService) escuchando en :%s", cfg.GRPCPort)

	select {
	case <-ctx.Done():
		log.Print("notes: señal recibida, iniciando apagado...")
	case err := <-httpDone:
		if err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Printf("notes: error HTTP: %v", err)
		}
	case err := <-grpcDone:
		if err != nil {
			log.Printf("notes: error gRPC: %v", err)
		}
	}
	stop()

	// Apagado gracioso: drena gRPC (espera RPCs en vuelo) y luego HTTP.
	shutdownCtx, cancelShutdown := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancelShutdown()
	grpcSrv.GracefulStop()
	if err := httpSrv.Shutdown(shutdownCtx); err != nil {
		log.Printf("notes: graceful shutdown HTTP: %v", err)
		_ = httpSrv.Close()
	}
	closeGRPCConns()
	<-reconcileDone
	log.Print("notes: apagado OK")
}

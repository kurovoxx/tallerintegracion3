package main

import (
	"context"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/config"
	academicv1 "github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/gen/academicv1"
	grpcHandler "github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/handler/grpc"
	httpHandler "github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/handler/http"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/identity"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/mail"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/service"
	"google.golang.org/grpc"
)

func main() {
	cfg := config.Load()
	log.Printf("config: DATABASE_URL set=%v PORT=%s", cfg.DatabaseURL != "", cfg.Port)

	// Pool tolerante: en scaffold (y hasta que existan tablas) la BD puede
	// no estar; se loguea advertencia y se sigue sin pool (no Fatal).
	var pool *pgxpool.Pool
	if cfg.DatabaseURL == "" {
		log.Print("DB no configurada (DATABASE_URL vacío): /health/db responderá 503")
	} else {
		// Espera a que Postgres acepte conexiones (retry con backoff lineal).
		// Al desplegar en k8s el contenedor puede arrancar antes que Postgres;
		// sin esto fallaría al primer intento y quedaría sin pool.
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
			log.Printf("infacadem: esperando a Postgres (intento %d/%d): %v", i+1, maxDBIntents, err)
			time.Sleep(time.Duration(i+1) * time.Second)
		}
		if err != nil {
			log.Printf("advertencia: no se pudo conectar a Postgres tras %d intentos: %v", maxDBIntents, err)
			pool = nil
		} else {
			log.Println("PostgreSQL conectado OK (pgxpool Ping)")
			// Verificación best-effort del schema academic (tolerante:
			// las tablas llegan con migraciones posteriores).
			ctx2, cancel2 := context.WithTimeout(context.Background(), 5*time.Second)
			var cnt int
			if err := pool.QueryRow(ctx2, "select count(*) from academic.curricula").Scan(&cnt); err != nil {
				log.Printf("advertencia: check academic.curricula: %v", err)
			} else {
				log.Printf("DB check: academic.curricula count=%d", cnt)
			}
			cancel2()
		}
	}
	if pool != nil {
		defer pool.Close()
	}

	r := gin.Default()

	r.GET("/health", func(c *gin.Context) {
		c.JSON(http.StatusOK, gin.H{
			"status":  "UP",
			"service": "academic-service",
		})
	})
	r.GET("/health/db", func(c *gin.Context) {
		if pool == nil {
			c.JSON(http.StatusServiceUnavailable, gin.H{
				"status": "DOWN",
				"error": gin.H{
					"code":    "db_unconfigured",
					"message": "Postgres no configurado o no disponible al arrancar",
				},
			})
			return
		}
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
		c.JSON(http.StatusOK, gin.H{
			"status":   "UP",
			"database": db,
			"user":     user,
			"now":      now.UTC().Format(time.RFC3339),
		})
	})

	// CRUD académico (100% personal): todo filtrado por user_id del token.
	// Sin pool no hay storage: las rutas responden 503 (no 404) para no
	// confundir "sin BD" con "recurso ajeno".
	authMw := middleware.NewAuthMiddleware(&middleware.SimpleHS256Validator{
		Secret:   []byte(cfg.JWTSecret),
		Issuer:   middleware.TokenIssuer,
		Audience: middleware.TokenAudience,
	})
	protected := r.Group("")
	protected.Use(authMw.RequireAuth())
	if pool != nil {
		subjectRepo := repository.NewSubjectRepository(pool)
		gradeRepo := repository.NewGradeRepository(pool)
		reqRepo := repository.NewRequirementRepository(pool)
		absenceRepo := repository.NewAbsenceRepository(pool)
		curSvc := service.NewCurriculumService(repository.NewCurriculumRepository(pool))
		subjectSvc := service.NewSubjectService(subjectRepo)
		scheduleSvc := service.NewScheduleService(repository.NewScheduleRepository(pool))
		gradeSvc := service.NewGradeService(gradeRepo)
		reqSvc := service.NewRequirementService(reqRepo)
		absenceSvc := service.NewAbsenceService(absenceRepo)
		contentSvc := service.NewContentService(repository.NewContentRepository(pool))
		calendarEventSvc := service.NewCalendarEventService(repository.NewCalendarEventRepository(pool))
		avgSvc := service.NewAverageService(subjectRepo, gradeRepo, reqRepo)
		attSvc := service.NewAttendanceService(subjectRepo, absenceRepo)
		curH := httpHandler.NewCurriculaHandler(curSvc)
		subH := httpHandler.NewSubjectsHandler(subjectSvc)
		schH := httpHandler.NewSchedulesHandler(scheduleSvc)
		grdH := httpHandler.NewGradesHandler(gradeSvc, avgSvc)
		reqH := httpHandler.NewRequirementsHandler(reqSvc)
		prereqH := httpHandler.NewPrerequisitesHandler(
			service.NewPrerequisiteService(repository.NewPrerequisiteRepository(pool)),
		)
		absH := httpHandler.NewAbsencesHandler(absenceSvc)
		attH := httpHandler.NewAttendanceHandler(attSvc)
		cntH := httpHandler.NewContentsHandler(contentSvc)
		calendarEventsH := httpHandler.NewCalendarEventsHandler(calendarEventSvc)
		ovH := httpHandler.NewOverviewHandler(
			service.NewOverviewService(curSvc, subjectRepo),
			service.NewDetailService(subjectSvc, scheduleSvc, gradeSvc, avgSvc, attSvc),
		)

		protected.POST("/curricula", curH.Create)
		protected.GET("/curricula", curH.List)
		protected.GET("/curricula/:id", curH.Get)
		protected.PATCH("/curricula/:id", curH.Update)
		protected.DELETE("/curricula/:id", curH.Delete)

		protected.POST("/curricula/:id/subjects", subH.Create)
		protected.GET("/curricula/:id/subjects", subH.ListByCurriculum)
		protected.GET("/subjects/:id", subH.Get)
		protected.PATCH("/subjects/:id", subH.Update)
		protected.DELETE("/subjects/:id", subH.Delete)

		protected.POST("/subjects/:id/schedules", schH.Create)
		protected.GET("/subjects/:id/schedules", schH.ListBySubject)
		protected.DELETE("/schedules/:id", schH.Delete)

		protected.POST("/subjects/:id/grades", grdH.Create)
		protected.GET("/subjects/:id/grades", grdH.List)
		protected.GET("/grades/:id", grdH.Get)
		protected.PATCH("/grades/:id", grdH.Update)
		protected.DELETE("/grades/:id", grdH.Delete)
		protected.POST("/grades/:id/children", grdH.CreateChild)
		protected.GET("/subjects/:id/average", grdH.Average)

		protected.POST("/subjects/:id/requirements", reqH.Create)
		protected.GET("/subjects/:id/requirements", reqH.List)
		protected.DELETE("/requirements/:id", reqH.Delete)

		protected.POST("/subjects/:id/prerequisites", prereqH.Create)
		protected.GET("/subjects/:id/prerequisites", prereqH.ListBySubject)
		protected.GET("/curricula/:id/prerequisites", prereqH.ListByCurriculum)
		protected.DELETE("/prerequisites/:id", prereqH.Delete)

		protected.POST("/subjects/:id/absences", absH.Create)
		protected.GET("/subjects/:id/absences", absH.ListBySubject)
		protected.GET("/absences/:id", absH.Get)
		protected.PATCH("/absences/:id", absH.Update)
		protected.DELETE("/absences/:id", absH.Delete)
		protected.GET("/subjects/:id/attendance", attH.Get)

		protected.POST("/subjects/:id/contents", cntH.Create)
		protected.GET("/subjects/:id/contents", cntH.ListBySubject)
		protected.GET("/contents/:id", cntH.Get)
		protected.PATCH("/contents/:id", cntH.Update)
		protected.DELETE("/contents/:id", cntH.Delete)

		protected.GET("/calendar-events", calendarEventsH.List)
		protected.POST("/calendar-events", calendarEventsH.Create)
		protected.PATCH("/calendar-events/:id", calendarEventsH.Update)
		protected.DELETE("/calendar-events/:id", calendarEventsH.Delete)

		protected.GET("/academic/overview", ovH.Overview)
		protected.GET("/subjects/:id/detail", ovH.SubjectDetail)

		// Recomendación de nombres al crear un ramo (5_2_3). La IA es opcional:
		// sin AI_SERVICE_URL solo se usan catálogo + nombres frecuentes.
		var nameAI service.SubjectNameAI
		if cfg.AIServiceURL != "" {
			nameAI = service.NewHTTPSubjectNameAI(cfg.AIServiceURL, nil)
		}
		namesH := httpHandler.NewSubjectNamesHandler(
			service.NewSubjectNameService(repository.NewSubjectNameRepository(pool), nameAI),
		)
		protected.GET("/subject-names/suggest", namesH.Suggest)

		// Preferencias de notificación (5_4_4): recordatorios de evaluaciones
		// por correo, activados por defecto.
		notifH := httpHandler.NewNotificationSettingsHandler(
			service.NewNotificationSettingsService(repository.NewNotificationSettingsRepository(pool)),
		)
		protected.GET("/notification-settings/me", notifH.Get)
		protected.PATCH("/notification-settings/me", notifH.Update)
	} else {
		for _, method := range []string{"GET", "POST", "PATCH", "DELETE"} {
			for _, path := range []string{"/curricula", "/curricula/:id", "/curricula/:id/subjects", "/subjects/:id", "/subjects/:id/schedules", "/schedules/:id", "/subjects/:id/grades", "/grades/:id", "/grades/:id/children", "/subjects/:id/average", "/subjects/:id/requirements", "/requirements/:id", "/subjects/:id/prerequisites", "/curricula/:id/prerequisites", "/prerequisites/:id", "/subjects/:id/absences", "/absences/:id", "/subjects/:id/attendance", "/subjects/:id/contents", "/contents/:id", "/calendar-events", "/calendar-events/:id", "/academic/overview", "/subjects/:id/detail", "/subject-names/suggest", "/notification-settings/me"} {
				protected.Handle(method, path, serviceUnavailable)
			}
		}
	}

	addr := ":" + cfg.Port
	log.Printf("Servidor de Academic corriendo en http://localhost%s", addr)
	httpSrv := &http.Server{Addr: addr, Handler: r}
	go func() {
		if err := httpSrv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("Error HTTP: %v", err)
		}
	}()

	// gRPC para Notes (GetSubject con ownership). Requiere pool: sin BD
	// no se sirve (el HTTP sigue independiente).
	var grpcSrv *grpc.Server
	if pool != nil {
		lis, err := net.Listen("tcp", ":"+cfg.GRPCPort)
		if err != nil {
			log.Fatalf("Error gRPC (puerto %s ocupado?): %v", cfg.GRPCPort, err)
		}
		grpcSrv = grpc.NewServer()
		academicv1.RegisterAcademicServiceServer(grpcSrv,
			grpcHandler.NewAcademicServer(repository.NewSubjectRepository(pool)))
		go func() {
			log.Printf("Servidor gRPC de Academic en :%s", cfg.GRPCPort)
			if err := grpcSrv.Serve(lis); err != nil {
				log.Printf("gRPC detenido: %v", err)
			}
		}()
	} else {
		log.Print("gRPC no servido (sin pool de BD)")
	}

	// Recordatorios de evaluaciones por correo (5_4_4). Corre en cada
	// réplica: el estado vive en Postgres (ver evaluation_reminder_service.go).
	stopReminders := startEvaluationReminders(cfg, pool)

	// Apagado gracioso: SIGINT/SIGTERM drenan gRPC y HTTP sin colgar.
	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
	<-quit
	log.Print("apagando servidores...")
	// Primero el worker: deja de tomar entregas y espera la que esté en
	// curso (como máximo EVALUATION_REMINDER_SHUTDOWN_TIMEOUT).
	stopReminders()
	if grpcSrv != nil {
		grpcSrv.GracefulStop()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := httpSrv.Shutdown(ctx); err != nil {
		log.Printf("apagado HTTP: %v", err)
	}
	log.Print("apagado OK")
}

// serviceUnavailable responde 503 cuando el servicio arrancó sin pool
// (sin DATABASE_URL o BD caída al inicio).
func serviceUnavailable(c *gin.Context) {
	c.JSON(http.StatusServiceUnavailable, gin.H{
		"error": gin.H{
			"code":    "db_unconfigured",
			"message": "Almacenamiento no disponible",
		},
	})
}

// startEvaluationReminders arranca el worker de recordatorios si está
// habilitado y configurado; si no, registra el motivo y no hace nada.
// Devuelve la función de apagado ordenado (no-op si no arrancó).
func startEvaluationReminders(cfg *config.Config, pool *pgxpool.Pool) func() {
	noop := func() {}
	if blocker := cfg.EvaluationReminderBlocker(); blocker != "" {
		log.Printf("recordatorios de evaluaciones %s", blocker)
		return noop
	}
	if pool == nil {
		log.Print("recordatorios de evaluaciones no iniciados: sin BD")
		return noop
	}
	mailer := &mail.SMTPMailer{
		Host: cfg.SMTPHost, Port: cfg.SMTPPort, Username: cfg.SMTPUsername, Password: cfg.SMTPPassword,
		From: cfg.SMTPFrom, FromName: cfg.SMTPFromName, TLSMode: cfg.SMTPTLSMode,
	}
	if err := mailer.Validate(); err != nil {
		// Nombra el campo, nunca su valor.
		log.Printf("recordatorios de evaluaciones no iniciados: %v", err)
		return noop
	}
	ident, err := identity.Dial(cfg.IdentityGRPCAddr, cfg.InternalAPIKey, 5*time.Second)
	if err != nil {
		log.Printf("recordatorios de evaluaciones no iniciados: %v", err)
		return noop
	}
	svc := service.NewEvaluationReminderService(
		repository.NewEvaluationReminderRepository(pool),
		repository.NewNotificationSettingsRepository(pool),
		ident, mailer,
		service.EvaluationReminderConfig{
			Location:    service.SantiagoLocation(),
			SendHour:    cfg.EvaluationReminderSendHour,
			SecondHour:  cfg.EvaluationReminderSecond,
			CutoffHour:  cfg.EvaluationReminderCutoff,
			Lease:       cfg.EvaluationReminderLease,
			BaseBackoff: cfg.EvaluationReminderRetry,
		},
	)
	worker := svc.Start(cfg.EvaluationReminderInterval)
	log.Printf("recordatorios de evaluaciones: ENVÍO REAL ACTIVO vía SMTP %s:%s (EVALUATION_REMINDERS_ENABLED=true)", cfg.SMTPHost, cfg.SMTPPort)
	log.Printf("recordatorios de evaluaciones activos: resumen %02d:00, adicional %02d:00, corte %02d:00 America/Santiago; pasada cada %s",
		cfg.EvaluationReminderSendHour, cfg.EvaluationReminderSecond, cfg.EvaluationReminderCutoff, cfg.EvaluationReminderInterval)
	return func() {
		started := time.Now()
		if worker.Stop(cfg.EvaluationReminderShutdown) {
			log.Printf("recordatorios de evaluaciones: worker detenido en %s", time.Since(started).Round(time.Millisecond))
		} else {
			log.Printf("recordatorios de evaluaciones: el envío en curso no terminó en %s; se retomará al vencer el lease", cfg.EvaluationReminderShutdown)
		}
		_ = ident.Close()
	}
}

package http

import (
	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/middleware"
	"github.com/kurovoxx/tallerintegracion3/back/social/internal/repository"
	"net/http"
	"regexp"
)

var pushToken = regexp.MustCompile(`^[a-zA-Z0-9_:.-]+$`)

func RegisterPushRoutes(routes *gin.RouterGroup, repo repository.PushRepository, enabled bool) {
	handler := func(c *gin.Context) {
		user, ok := middleware.GetUserID(c)
		if !ok {
			c.AbortWithStatus(http.StatusUnauthorized)
			return
		}
		var body struct {
			Token string `json:"token" binding:"required,min=20,max=2048"`
		}
		c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 4096)
		if c.ShouldBindJSON(&body) != nil || !pushToken.MatchString(body.Token) {
			c.AbortWithStatus(http.StatusBadRequest)
			return
		}
		var err error
		if c.Request.Method == http.MethodDelete {
			err = repo.Remove(c.Request.Context(), user, body.Token)
		} else if enabled {
			err = repo.Register(c.Request.Context(), user, body.Token)
		} else {
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		if err != nil {
			c.AbortWithStatus(http.StatusServiceUnavailable)
			return
		}
		c.Status(http.StatusNoContent)
	}
	routes.PUT("/push/device", handler)
	routes.DELETE("/push/device", handler)
}

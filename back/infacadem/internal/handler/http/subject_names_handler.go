package http

import (
	"net/http"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/service"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/utils"
)

// SubjectNamesHandler expone la recomendación de nombres de ramo (5_2_3).
type SubjectNamesHandler struct {
	svc *service.SubjectNameService
}

func NewSubjectNamesHandler(svc *service.SubjectNameService) *SubjectNamesHandler {
	return &SubjectNamesHandler{svc: svc}
}

// Suggest maneja GET /subject-names/suggest?q=texto[&ai=true] → 200
// {query, normalized, recommended, similar, ai_available, ai_used}.
// La IA solo se consulta con ai=true y sin coincidencia local confiable.
func (h *SubjectNamesHandler) Suggest(c *gin.Context) {
	started := time.Now()
	userID, ok := requireUserID(c, "SuggestSubjectName", started)
	if !ok {
		return
	}
	allowAI := c.Query("ai") == "true" || c.Query("ai") == "1"
	out, err := h.svc.Suggest(c.Request.Context(), c.Query("q"), allowAI, c.GetHeader("Authorization"))
	if err != nil {
		utils.RespondError(c, http.StatusInternalServerError, utils.ErrInternal, "No se pudieron cargar las sugerencias")
		logAcademicOp(c, "SuggestSubjectName", http.StatusInternalServerError, userID, started, "err="+err.Error())
		return
	}
	logAcademicOp(c, "SuggestSubjectName", http.StatusOK, userID, started, "")
	c.JSON(http.StatusOK, out)
}

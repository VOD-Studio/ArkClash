package api

import (
	"errors"
	"io"
	"mime"

	"github.com/VOD-Studio/ArkClash/core/internal/ctrl"
	"github.com/VOD-Studio/ArkClash/core/internal/engine"
	"github.com/metacubex/chi/render"
	"github.com/metacubex/http"
)

func (s *Server) postCrashReport(w http.ResponseWriter, r *http.Request) {
	mediaType, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if mediaType != "application/json" || r.Header.Get("Content-Encoding") != "" {
		ctrl.WriteError(w, r, http.StatusUnsupportedMediaType, errors.New("munin_invalid_content_type"))
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, engine.MuninReportLimit))
	if err != nil {
		var size *http.MaxBytesError
		if errors.As(err, &size) {
			ctrl.WriteError(w, r, http.StatusRequestEntityTooLarge, errors.New("munin_report_too_large"))
		} else {
			ctrl.WriteError(w, r, http.StatusBadRequest, errors.New("munin_invalid_report"))
		}
		return
	}
	reply, status, err := s.eng.SendMuninTestReport(r.Context(), body)
	if err != nil {
		ctrl.WriteError(w, r, status, err)
		return
	}
	render.JSON(w, r, reply)
}

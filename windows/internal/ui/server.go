// Package ui serves the local control panel.
//
// It binds to the loopback interface only and requires a per-run token on every
// state-changing request, so a page in another browser tab cannot drive it.
package ui

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	_ "embed"

	"gravityunlocker/internal/core"
	"gravityunlocker/internal/profile"
	"gravityunlocker/internal/sysenv"
)

//go:embed page.html
var pageHTML string

type Server struct {
	Version     string
	Roots       []string
	Profiles    []profile.Profile
	ProfilesDir string
	Store       core.Store
	Env         core.Env
	Token       string
}

type installationView struct {
	Install    core.Install    `json:"installation"`
	Assessment core.Assessment `json:"assessment"`
	Signature  core.Signature  `json:"signature"`
	Diagnosis  core.Diagnosis  `json:"diagnosis"`
}

type stateView struct {
	Version       string             `json:"version"`
	Installations []installationView `json:"installations"`
	Profiles      []string           `json:"profiles"`
	Backups       []core.Manifest    `json:"backups"`
	Notes         []string           `json:"notes"`
	Diagnosis     core.Diagnosis     `json:"diagnosis"`
}

// New builds a server with a fresh token.
func New(version string, roots []string, profiles []profile.Profile, store core.Store) *Server {
	buf := make([]byte, 24)
	_, _ = rand.Read(buf)
	return &Server{Version: version, Roots: roots, Profiles: profiles, Store: store,
		Env: sysenv.Env{}, Token: hex.EncodeToString(buf)}
}

// Handler returns the HTTP handler. Exported for tests.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/", s.handlePage)
	mux.HandleFunc("/api/state", s.handleState)
	mux.HandleFunc("/api/apply", s.requireToken(s.handleApply))
	mux.HandleFunc("/api/restore", s.requireToken(s.handleRestore))
	mux.HandleFunc("/api/report", s.requireToken(s.handleReport))
	mux.HandleFunc("/api/derive", s.requireToken(s.handleDerive))
	return mux
}

func (s *Server) requireToken(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		if r.Header.Get("X-Gravity-Token") != s.Token {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		next(w, r)
	}
}

func (s *Server) handlePage(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	body := strings.ReplaceAll(pageHTML, "{{TOKEN}}", s.Token)
	body = strings.ReplaceAll(body, "{{VERSION}}", s.Version)
	_, _ = io.WriteString(w, body)
}

func (s *Server) installs() []core.Install {
	found, _ := core.Discover(s.Roots)
	return found
}

func (s *Server) handleState(w http.ResponseWriter, r *http.Request) {
	view := stateView{Version: s.Version}
	backups := s.backups()
	for _, install := range s.installs() {
		assessment := core.Assess(install, s.Profiles)
		signature, _ := s.Env.VerifySignature(install.Executable)
		backupCount := 0
		for _, manifest := range backups {
			if manifest.Root == install.Root {
				backupCount++
			}
		}
		view.Installations = append(view.Installations, installationView{
			Install: install, Assessment: assessment, Signature: signature,
			Diagnosis: core.Diagnose(&install, assessment, signature.Status, backupCount)})
	}
	if len(view.Installations) == 0 {
		view.Diagnosis = core.Diagnose(nil, core.Assessment{}, "", 0)
	}
	for _, p := range s.Profiles {
		view.Profiles = append(view.Profiles, p.ID)
	}
	view.Backups = s.backups()
	writeJSON(w, view)
}

func (s *Server) backups() []core.Manifest {
	entries, err := os.ReadDir(s.Store.Root)
	if err != nil {
		// An empty list, never null: the page reads .length on this value and a
		// null there stops the whole panel from rendering.
		return []core.Manifest{}
	}
	out := []core.Manifest{}
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		if manifest, err := s.Store.Verify(entry.Name()); err == nil {
			out = append(out, manifest)
		}
	}
	if len(out) > 20 {
		out = out[:20]
	}
	return out
}

type applyRequest struct {
	Root   string `json:"root"`
	DryRun bool   `json:"dryRun"`
}

func (s *Server) handleApply(w http.ResponseWriter, r *http.Request) {
	var request applyRequest
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<16)).Decode(&request); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	install, err := s.install(request.Root)
	if err != nil {
		writeError(w, http.StatusNotFound, err)
		return
	}
	if install.Kind == core.KindIDE {
		writeError(w, http.StatusUnprocessableEntity, core.ErrUnsupportedProduct)
		return
	}
	report, err := core.Apply(install, s.Profiles, s.Store, s.Env, core.Options{
		Confirmed: !request.DryRun, DryRun: request.DryRun})
	if err != nil {
		writeJSONStatus(w, http.StatusConflict, map[string]any{
			"report": report, "error": core.Describe(err)})
		return
	}
	writeJSON(w, report)
}

type restoreRequest struct {
	Root     string `json:"root"`
	BackupID string `json:"backupID"`
}

func (s *Server) handleRestore(w http.ResponseWriter, r *http.Request) {
	var request restoreRequest
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<16)).Decode(&request); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	install, err := s.install(request.Root)
	if err != nil {
		writeError(w, http.StatusNotFound, err)
		return
	}
	unlock, err := s.Env.Lock(install)
	if err != nil {
		writeError(w, http.StatusConflict, err)
		return
	}
	defer unlock()
	if err := s.Env.QuitApp(install); err != nil {
		writeError(w, http.StatusConflict, err)
		return
	}
	changed, err := s.Store.Restore(request.BackupID, install, s.Env, true)
	if err != nil {
		writeError(w, http.StatusConflict, err)
		return
	}
	// Report the state the panel will show next, so the answer explains itself
	// instead of leaving the user with a disabled button.
	assessment := core.Assess(install, s.Profiles)
	_ = s.Env.LaunchApp(install)
	writeJSON(w, map[string]any{"changed": changed, "state": assessment.State,
		"reasons": assessment.Reasons})
}

// handleReport returns a short text summary the person can paste into a chat.
func (s *Server) handleReport(w http.ResponseWriter, r *http.Request) {
	backups := s.backups()
	text := "Gravity Unlocker " + s.Version + "\n"
	for _, install := range s.installs() {
		assessment := core.Assess(install, s.Profiles)
		signature, _ := s.Env.VerifySignature(install.Executable)
		count := 0
		for _, manifest := range backups {
			if manifest.Root == install.Root {
				count++
			}
		}
		diagnosis := core.Diagnose(&install, assessment, signature.Status, count)
		text += core.DiagnosisReport(s.Version, &install, assessment, signature, count, diagnosis)
	}
	if len(s.installs()) == 0 {
		diagnosis := core.Diagnose(nil, core.Assessment{}, "", 0)
		text += core.DiagnosisReport(s.Version, nil, core.Assessment{}, core.Signature{}, 0, diagnosis)
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write([]byte(text))
}

type deriveRequest struct {
	Root        string `json:"root"`
	Literal     string `json:"literal"`
	Replacement string `json:"replacement"`
}

// handleDerive builds a profile for a build that has none yet. It only reads.
func (s *Server) handleDerive(w http.ResponseWriter, r *http.Request) {
	var request deriveRequest
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<16)).Decode(&request); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	install, err := s.install(request.Root)
	if err != nil {
		writeError(w, http.StatusNotFound, err)
		return
	}
	if install.Kind == core.KindIDE {
		writeError(w, http.StatusUnprocessableEntity, core.ErrUnsupportedProduct)
		return
	}
	// A profile must describe the vendor's bytes. Deriving from an already
	// modified client would produce a profile that no other machine can use and
	// that hides the real state of this one.
	if signature, sigErr := s.Env.VerifySignature(install.Executable); sigErr == nil &&
		signature.Status != "originalGoogle" {
		writeError(w, http.StatusConflict,
			errors.New("профиль строится только по неизменённому клиенту с подписью Google. Верните оригинал и повторите"))
		return
	}
	options := core.DeriveOptions{Literal: "ineligible", Replacement: "inexigible"}
	if request.Literal != "" {
		options.Literal = request.Literal
	}
	if request.Replacement != "" {
		options.Replacement = request.Replacement
	}
	derived, err := core.Derive(install, options)
	if err != nil {
		writeError(w, http.StatusUnprocessableEntity, err)
		return
	}
	dir := s.ProfilesDir
	if dir == "" {
		dir = filepath.Join(os.TempDir(), "GravityUnlocker", "Profiles")
	}
	saved, err := core.SaveProfile(derived.JSON, dir, derived.Profile.ID)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err)
		return
	}
	// Keep the catalogue the panel was started with and add the new profile.
	duplicate := false
	for _, existing := range s.Profiles {
		if existing.ID == derived.Profile.ID {
			duplicate = true
		}
	}
	if !duplicate {
		s.Profiles = append(s.Profiles, derived.Profile)
	}
	writeJSON(w, map[string]any{"profile": derived.Profile, "savedAt": saved,
		"occurrences": derived.Occurrences})
}

func (s *Server) install(root string) (core.Install, error) {
	for _, install := range s.installs() {
		if strings.EqualFold(strings.TrimSpace(install.Root), strings.TrimSpace(root)) {
			return install, nil
		}
	}
	if root != "" {
		exe := filepath.Join(root, "Antigravity.exe")
		if _, err := os.Stat(exe); err == nil {
			return core.DiscoverOne(root, exe), nil
		}
	}
	return core.Install{}, errors.New("installation not found")
}

func writeJSON(w http.ResponseWriter, value any) { writeJSONStatus(w, http.StatusOK, value) }

func writeJSONStatus(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	encoder := json.NewEncoder(w)
	encoder.SetIndent("", "  ")
	_ = encoder.Encode(value)
}

func writeError(w http.ResponseWriter, status int, err error) {
	writeJSONStatus(w, status, map[string]string{"error": core.Describe(err)})
}

// Serve starts the panel and returns the URL. It blocks.
func (s *Server) Serve(address string, open bool) error {
	listener, err := net.Listen("tcp", address)
	if err != nil {
		return err
	}
	url := fmt.Sprintf("http://%s/", listener.Addr().String())
	fmt.Println("Gravity Unlocker panel:", url)
	fmt.Println("Press Ctrl+C to stop.")
	if open {
		go func() {
			time.Sleep(300 * time.Millisecond)
			openBrowser(url)
		}()
	}
	server := &http.Server{Handler: s.Handler(), ReadHeaderTimeout: 5 * time.Second}
	return server.Serve(listener)
}

func openBrowser(url string) {
	var command *exec.Cmd
	switch runtime.GOOS {
	case "windows":
		command = exec.Command("rundll32", "url.dll,FileProtocolHandler", url)
	case "darwin":
		command = exec.Command("open", url)
	default:
		command = exec.Command("xdg-open", url)
	}
	_ = command.Start()
}

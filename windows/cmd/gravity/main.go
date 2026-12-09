// Command gravity is the Windows build of Gravity Unlocker.
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"gravityunlocker/internal/core"
	"gravityunlocker/internal/profile"
	"gravityunlocker/internal/sysenv"
	"gravityunlocker/internal/ui"
)

const version = "1.0.0-windows.9"

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(2)
	}
	command := os.Args[1]
	args := os.Args[2:]
	switch command {
	case "scan":
		os.Exit(runScan(args))
	case "status":
		os.Exit(runStatus(args))
	case "profiles":
		os.Exit(runProfiles(args))
	case "apply":
		os.Exit(runApply(args))
	case "verify":
		os.Exit(runVerify(args))
	case "restore":
		os.Exit(runRestore(args))
	case "backup":
		os.Exit(runBackup(args))
	case "diagnose":
		os.Exit(runDiagnose(args))
	case "profile":
		os.Exit(runProfile(args))
	case "selftest":
		os.Exit(runSelfTest(args))
	case "ui":
		os.Exit(runUI(args))
	case "version", "--version", "-v":
		fmt.Println("Gravity Unlocker", version)
	case "--help", "help", "-h":
		usage()
	default:
		fmt.Fprintf(os.Stderr, "unknown command %q\n\n", command)
		usage()
		os.Exit(2)
	}
}

func usage() {
	fmt.Print(`Gravity Unlocker for Windows

  gravity scan                    find Antigravity installations
  gravity status [--app PATH]     show the state of one installation
  gravity profiles                list loaded compatibility profiles
  gravity profile derive --app PATH [--literal S --replacement S] [--out DIR]
  gravity selftest [--json]       show what this machine is missing
  gravity apply --app PATH [--yes] [--dry-run] [--profiles DIR] [--backups DIR]
  gravity backup --app PATH
  gravity verify BACKUP_ID
  gravity restore BACKUP_ID --app PATH --yes
  gravity ui [--addr 127.0.0.1:0] [--open=false] [--roots DIR]
  gravity diagnose [--json]
  gravity version

Exit codes: 0 ok, 1 failure, 2 usage, 3 not found, 4 unsupported,
            5 integrity mismatch, 6 signature failure, 8 operation failed
`)
}

func profileDirs(explicit string) []string {
	if explicit != "" {
		return []string{explicit}
	}
	var dirs []string
	if env := os.Getenv("GRAVITY_PROFILES"); env != "" {
		dirs = append(dirs, env)
	}
	if cache, err := os.UserCacheDir(); err == nil {
		dirs = append(dirs, filepath.Join(cache, "GravityUnlocker", "Profiles"))
	}
	if exe, err := os.Executable(); err == nil {
		dirs = append(dirs, filepath.Join(filepath.Dir(exe), "Profiles"))
	}
	return dirs
}

func loadProfiles(explicit string) ([]profile.Profile, []profile.Rejected, []string) {
	dirs := profileDirs(explicit)
	var profiles []profile.Profile
	var rejected []profile.Rejected
	for _, dir := range dirs {
		found, bad := profile.LoadDir(dir)
		profiles = append(profiles, found...)
		rejected = append(rejected, bad...)
	}
	return profiles, rejected, dirs
}

func defaultBackups() string {
	if cache, err := os.UserCacheDir(); err == nil {
		return filepath.Join(cache, "GravityUnlocker", "Backups")
	}
	return filepath.Join(os.TempDir(), "GravityUnlocker", "Backups")
}

func discoverRoots() []string {
	var roots []string
	for _, key := range []string{"LOCALAPPDATA", "PROGRAMFILES", "PROGRAMFILES(X86)"} {
		if value := os.Getenv(key); value != "" {
			if key == "LOCALAPPDATA" {
				roots = append(roots, filepath.Join(value, "Programs"))
			} else {
				roots = append(roots, value)
			}
		}
	}
	if len(roots) == 0 {
		roots = append(roots, "/Applications")
	}
	return roots
}

func pickInstall(path string) (core.Install, error) {
	if path != "" {
		exe := path
		if filepath.Ext(path) != ".exe" {
			exe = filepath.Join(path, "Antigravity.exe")
		}
		if _, err := os.Stat(exe); err != nil {
			return core.Install{}, fmt.Errorf("no Antigravity executable at %s", exe)
		}
		found, _ := core.Discover([]string{filepath.Dir(filepath.Dir(exe))})
		for _, install := range found {
			if filepath.Clean(install.Root) == filepath.Clean(filepath.Dir(exe)) {
				return install, nil
			}
		}
		return core.DiscoverOne(filepath.Dir(exe), exe), nil
	}
	found, err := core.Discover(discoverRoots())
	if err != nil {
		return core.Install{}, err
	}
	if len(found) == 0 {
		return core.Install{}, errors.New("Antigravity was not found; pass --app PATH")
	}
	if len(found) > 1 {
		return core.Install{}, fmt.Errorf("%d installations found; pass --app PATH", len(found))
	}
	return found[0], nil
}

func printJSON(value any) int {
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(value); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

func runScan(args []string) int {
	fs := flag.NewFlagSet("scan", flag.ExitOnError)
	app := fs.String("app", "", "installation path")
	_ = fs.Parse(args)
	if *app != "" {
		install, err := pickInstall(*app)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 3
		}
		return printJSON([]core.Install{install})
	}
	found, err := core.Discover(discoverRoots())
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return printJSON(found)
}

func runProfiles(args []string) int {
	fs := flag.NewFlagSet("profiles", flag.ExitOnError)
	dir := fs.String("profiles", "", "profiles directory")
	_ = fs.Parse(args)
	profiles, rejected, dirs := loadProfiles(*dir)
	return printJSON(map[string]any{"profiles": profiles, "rejected": rejected,
		"searchedDirectories": dirs})
}

func runStatus(args []string) int {
	fs := flag.NewFlagSet("status", flag.ExitOnError)
	app := fs.String("app", "", "installation path")
	profilesDir := fs.String("profiles", "", "profiles directory")
	_ = fs.Parse(args)
	install, err := pickInstall(*app)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 3
	}
	profiles, _, _ := loadProfiles(*profilesDir)
	assessment := core.Assess(install, profiles)
	signature, _ := sysenv.Env{}.VerifySignature(install.Executable)
	return printJSON(map[string]any{"installation": install, "assessment": assessment,
		"signature": signature})
}

func runApply(args []string) int {
	fs := flag.NewFlagSet("apply", flag.ExitOnError)
	app := fs.String("app", "", "installation path")
	profilesDir := fs.String("profiles", "", "profiles directory")
	backups := fs.String("backups", "", "backup directory")
	confirmed := fs.Bool("yes", false, "confirm the change")
	dryRun := fs.Bool("dry-run", false, "only show the plan")
	_ = fs.Parse(args)

	install, err := pickInstall(*app)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 3
	}
	profiles, _, _ := loadProfiles(*profilesDir)
	store := core.Store{Root: *backups}
	if store.Root == "" {
		store.Root = defaultBackups()
	}
	report, err := core.Apply(install, profiles, store, sysenv.Env{}, core.Options{
		Confirmed: *confirmed, DryRun: *dryRun,
	})
	if err != nil {
		_ = printJSON(report)
		fmt.Fprintln(os.Stderr, "gravity:", core.Describe(err))
		switch {
		case errors.Is(err, core.ErrNoProfile):
			return 4
		case errors.Is(err, core.ErrConfirmationRequired):
			return 2
		case errors.Is(err, core.ErrIntegrity):
			return 5
		default:
			return 8
		}
	}
	return printJSON(report)
}

func runBackup(args []string) int {
	fs := flag.NewFlagSet("backup", flag.ExitOnError)
	app := fs.String("app", "", "installation path")
	backups := fs.String("backups", "", "backup directory")
	_ = fs.Parse(args)
	install, err := pickInstall(*app)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 3
	}
	store := core.Store{Root: *backups}
	if store.Root == "" {
		store.Root = defaultBackups()
	}
	manifest, err := store.Create(install)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return printJSON(manifest)
}

func runVerify(args []string) int {
	fs := flag.NewFlagSet("verify", flag.ExitOnError)
	backups := fs.String("backups", "", "backup directory")
	_ = fs.Parse(args)
	if fs.NArg() != 1 {
		fmt.Fprintln(os.Stderr, "gravity verify BACKUP_ID")
		return 2
	}
	store := core.Store{Root: *backups}
	if store.Root == "" {
		store.Root = defaultBackups()
	}
	manifest, err := store.Verify(fs.Arg(0))
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return printJSON(manifest)
}

func runRestore(args []string) int {
	fs := flag.NewFlagSet("restore", flag.ExitOnError)
	app := fs.String("app", "", "installation path")
	backups := fs.String("backups", "", "backup directory")
	confirmed := fs.Bool("yes", false, "confirm the restore")
	_ = fs.Parse(args)
	if fs.NArg() != 1 || !*confirmed {
		fmt.Fprintln(os.Stderr, "gravity restore BACKUP_ID --app PATH --yes")
		return 2
	}
	install, err := pickInstall(*app)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 3
	}
	store := core.Store{Root: *backups}
	if store.Root == "" {
		store.Root = defaultBackups()
	}
	env := sysenv.Env{}
	unlock, err := env.Lock(install)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 8
	}
	defer unlock()
	_ = env.QuitApp(install)
	changed, err := store.Restore(fs.Arg(0), install, env, true)
	if err != nil {
		fmt.Fprintln(os.Stderr, core.Describe(err))
		return 8
	}
	_ = env.LaunchApp(install)
	return printJSON(map[string]any{"changed": changed})
}

func runProfile(args []string) int {
	if len(args) == 0 || args[0] != "derive" {
		fmt.Fprintln(os.Stderr, "gravity profile derive --app PATH [--literal S --replacement S] [--out DIR]")
		return 2
	}
	fs := flag.NewFlagSet("profile derive", flag.ExitOnError)
	app := fs.String("app", "", "installation path")
	literal := fs.String("literal", "ineligible", "literal to replace")
	replacement := fs.String("replacement", "inexigible", "replacement of the same length")
	target := fs.String("path", "", "target inside the installation (default: detected)")
	out := fs.String("out", "", "catalogue directory")
	occurrences := fs.Int("occurrences", 0, "expected occurrence count")
	_ = fs.Parse(args[1:])

	install, err := pickInstall(*app)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 3
	}
	options := core.DeriveOptions{Literal: *literal, Replacement: *replacement, TargetPath: *target}
	if *occurrences > 0 {
		options.Occurrences = occurrences
	}
	if signature, sigErr := (sysenv.Env{}).VerifySignature(install.Executable); sigErr == nil &&
		signature.Status != "originalGoogle" {
		fmt.Fprintln(os.Stderr, "профиль строится только по неизменённому клиенту с подписью Google")
		return 8
	}
	derived, err := core.Derive(install, options)
	if err != nil {
		fmt.Fprintln(os.Stderr, core.Describe(err))
		return 4
	}
	dir := *out
	if dir == "" {
		dir = defaultProfileDir()
	}
	saved, err := core.SaveProfile(derived.JSON, dir, derived.Profile.ID)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return printJSON(map[string]any{"profile": derived.Profile, "occurrences": derived.Occurrences,
		"savedAt": saved, "warnings": derived.Warnings})
}

func defaultProfileDir() string {
	if cache, err := os.UserCacheDir(); err == nil {
		return filepath.Join(cache, "GravityUnlocker", "Profiles")
	}
	return filepath.Join(os.TempDir(), "GravityUnlocker", "Profiles")
}

func runSelfTest(args []string) int {
	fs := flag.NewFlagSet("selftest", flag.ExitOnError)
	jsonOut := fs.Bool("json", false, "machine readable output")
	_ = fs.Parse(args)
	profiles, rejected, _ := loadProfiles("")
	report := core.RunSelfTest(version, discoverRoots(), profiles, rejected, defaultBackups())
	if *jsonOut {
		return printJSON(report)
	}
	fmt.Println("Gravity Unlocker", version, "для Windows")
	fmt.Println("Система:", report.OS, report.Arch)
	fmt.Println("Установок найдено:", len(report.Installations))
	for _, install := range report.Installations {
		fmt.Printf("  %s  %s (%s) %s%s\n", install.Root, install.Version, install.Build,
			install.Architecture, kindSuffix(install))
	}
	fmt.Println("Профилей:", report.Profiles, "отклонено:", len(report.Rejected))
	for _, problem := range report.SortedProblems() {
		fmt.Println("  !", problem)
	}
	if len(report.Problems) == 0 {
		fmt.Println("Проблем не найдено.")
	}
	return 0
}

func runUI(args []string) int {
	fs := flag.NewFlagSet("ui", flag.ExitOnError)
	addr := fs.String("addr", "127.0.0.1:0", "listen address")
	open := fs.Bool("open", true, "open the browser")
	roots := fs.String("roots", "", "extra installation roots separated by semicolons")
	_ = fs.Parse(args)

	searchRoots := discoverRoots()
	if *roots != "" {
		searchRoots = append(searchRoots, strings.Split(*roots, ";")...)
	}
	profiles, rejected, dirs := loadProfiles("")
	for _, bad := range rejected {
		fmt.Fprintf(os.Stderr, "profile %s rejected: %s\n", bad.Name, bad.Issues[0].Message)
	}
	if len(profiles) == 0 {
		fmt.Fprintln(os.Stderr, "warning: no compatibility profiles found; searched", dirs)
	}
	store := core.Store{Root: defaultBackups()}
	server := ui.New(version, searchRoots, profiles, store)
	server.ProfilesDir = defaultProfileDir()
	if err := server.Serve(*addr, *open); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

// kindSuffix names the IDE in the console, because a person reading a report
// needs to see that this is not the product the patcher works with.
func kindSuffix(install core.Install) string {
	if install.Kind == core.KindIDE {
		return "  [Antigravity IDE — не поддерживается]"
	}
	return ""
}

func runDiagnose(args []string) int {
	fs := flag.NewFlagSet("diagnose", flag.ExitOnError)
	jsonOut := fs.Bool("json", false, "machine readable output")
	_ = fs.Parse(args)
	found, _ := core.Discover(discoverRoots())
	profiles, rejected, dirs := loadProfiles("")
	type result struct {
		Installations []core.Install     `json:"installations"`
		Profiles      int                `json:"profiles"`
		Rejected      []profile.Rejected `json:"rejected"`
		Directories   []string           `json:"searchedDirectories"`
		Version       string             `json:"version"`
	}
	payload := result{Installations: found, Profiles: len(profiles), Rejected: rejected,
		Directories: dirs, Version: version}
	if *jsonOut {
		return printJSON(payload)
	}
	fmt.Println("Gravity Unlocker", version)
	fmt.Println("Installations:", len(found))
	for _, install := range found {
		fmt.Printf("  %s  %s (%s) %s%s\n", install.Root, install.Version, install.Build,
			install.Architecture, kindSuffix(install))
	}
	fmt.Println("Profiles:", len(profiles), "rejected:", len(rejected))
	for _, dir := range dirs {
		fmt.Println("  searched:", dir)
	}
	return 0
}

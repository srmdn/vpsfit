// Command vpsfit-harness runs the calibrated measurement procedure on an
// already-provisioned throwaway VPS and writes one JSON record per run.
//
// It does not create or destroy instances: the measurement provider has no
// public provisioning API. Pass an existing host and key, then destroy the
// instance yourself.
package main

import (
	"context"
	"embed"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const harnessVersion = "0.3.0"

//go:embed scripts
var scriptsFS embed.FS

type appSpec struct {
	ID         string
	Name       string
	Image      string
	Port       int
	Container  string
	Fixture    string
	DataDir    string
	Soak       time.Duration
	Idle       time.Duration
	VersionCmd string
}

var apps = map[string]appSpec{
	"uptime-kuma": {
		ID:         "uptime-kuma",
		Name:       "Uptime Kuma",
		Image:      "louislam/uptime-kuma:1",
		Port:       3001,
		Container:  "vpsfit-uk",
		Fixture:    "uptime-kuma.sh",
		DataDir:    "/opt/vpsfit/data/uk",
		Soak:       20 * time.Minute,
		Idle:       5 * time.Minute,
		VersionCmd: `docker exec vpsfit-uk node -p "require('/app/package.json').version"`,
	},
	"nginx": {
		ID:        "nginx",
		Name:      "nginx",
		Image:     "nginx:1.27-alpine",
		Port:      8080,
		Container: "vpsfit-nginx",
		Fixture:   "nginx.sh",
		Soak:      1 * time.Minute,
		Idle:      1 * time.Minute,
	},
	// Version comes from the image tag: linkding has no version command.
	"linkding": {
		ID:        "linkding",
		Name:      "Linkding",
		Image:     "sissbruecker/linkding:1.47.0",
		Port:      9090,
		Container: "vpsfit-linkding",
		Fixture:   "linkding.sh",
		DataDir:   "/opt/vpsfit/data/linkding",
		Soak:      5 * time.Minute,
		Idle:      5 * time.Minute,
	},
	// Version comes from the image tag.
	"vaultwarden": {
		ID:        "vaultwarden",
		Name:      "Vaultwarden",
		Image:     "vaultwarden/server:1.37.5",
		Port:      8080,
		Container: "vpsfit-vw",
		Fixture:   "vaultwarden.sh",
		DataDir:   "/opt/vpsfit/data/vaultwarden",
		Soak:      5 * time.Minute,
		Idle:      5 * time.Minute,
	},
	// Version comes from the image tag.
	"forgejo": {
		ID:        "forgejo",
		Name:      "Forgejo",
		Image:     "codeberg.org/forgejo/forgejo:17.0.2",
		Port:      3000,
		Container: "vpsfit-forgejo",
		Fixture:   "forgejo.sh",
		DataDir:   "/opt/vpsfit/data/forgejo",
		Soak:      5 * time.Minute,
		Idle:      5 * time.Minute,
	},
}

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(2)
	}
	switch os.Args[1] {
	case "run":
		if err := runCommand(os.Args[2:]); err != nil {
			fmt.Fprintf(os.Stderr, "error: %v\n", err)
			os.Exit(1)
		}
	case "apps":
		for id, spec := range apps {
			fmt.Printf("%-12s %-28s port %d, soak %s, idle %s\n",
				id, spec.Image, spec.Port, spec.Soak, spec.Idle)
		}
	case "version":
		fmt.Println(harnessVersion)
	default:
		usage()
		os.Exit(2)
	}
}

func usage() {
	fmt.Fprint(os.Stderr, `vpsfit-harness

usage:
  vpsfit-harness run -host <ip> -key <path> -app <id> [flags]
  vpsfit-harness apps
  vpsfit-harness version

run flags:
  -host string        existing VPS address (required)
  -key string         SSH private key path (required)
  -user string        SSH user (default "root")
  -port int           SSH port (default 22)
  -app string         app id, see "apps" (required)
  -run-id string      record id (default: timestamp + app)
  -tier string        published tier label (default "1gb")
  -provider string    provider label (default "unknown")
  -plan string        plan label (default "unknown")
  -out string         local data directory (default "data")
  -soak duration      override soak time
  -idle duration      override idle sampling time
  -requests int       sequential requests (default 100)
  -skip-bootstrap     skip package install and limit self-test
  -dry-run            print the plan and exit
`)
}

type config struct {
	host          string
	user          string
	port          int
	key           string
	app           string
	runID         string
	tier          string
	provider      string
	plan          string
	out           string
	soak          time.Duration
	idle          time.Duration
	requests      int
	skipBootstrap bool
	dryRun        bool
}

func runCommand(args []string) error {
	fs := flag.NewFlagSet("run", flag.ExitOnError)
	var cfg config
	fs.StringVar(&cfg.host, "host", "", "existing VPS address")
	fs.StringVar(&cfg.key, "key", "", "SSH private key path")
	fs.StringVar(&cfg.user, "user", "root", "SSH user")
	fs.IntVar(&cfg.port, "port", 22, "SSH port")
	fs.StringVar(&cfg.app, "app", "", "app id")
	fs.StringVar(&cfg.runID, "run-id", "", "record id")
	fs.StringVar(&cfg.tier, "tier", "1gb", "published tier label")
	fs.StringVar(&cfg.provider, "provider", "unknown", "provider label")
	fs.StringVar(&cfg.plan, "plan", "unknown", "plan label")
	fs.StringVar(&cfg.out, "out", "data", "local data directory")
	fs.DurationVar(&cfg.soak, "soak", 0, "override soak time")
	fs.DurationVar(&cfg.idle, "idle", 0, "override idle sampling time")
	fs.IntVar(&cfg.requests, "requests", 100, "sequential requests")
	fs.BoolVar(&cfg.skipBootstrap, "skip-bootstrap", false, "skip bootstrap")
	fs.BoolVar(&cfg.dryRun, "dry-run", false, "print the plan and exit")
	if err := fs.Parse(args); err != nil {
		return err
	}

	if cfg.host == "" || cfg.key == "" || cfg.app == "" {
		usage()
		return errors.New("-host, -key and -app are required")
	}
	if !regexp.MustCompile(`^[A-Za-z0-9._:-]+$`).MatchString(cfg.host) {
		return fmt.Errorf("invalid host %q", cfg.host)
	}
	if !regexp.MustCompile(`^[A-Za-z0-9._-]+$`).MatchString(cfg.user) {
		return fmt.Errorf("invalid user %q", cfg.user)
	}
	spec, ok := apps[cfg.app]
	if !ok {
		return fmt.Errorf("unknown app %q; run: vpsfit-harness apps", cfg.app)
	}
	if cfg.runID == "" {
		cfg.runID = time.Now().UTC().Format("20060102T150405") + "-" + spec.ID
	}
	if !regexp.MustCompile(`^[A-Za-z0-9._-]+$`).MatchString(cfg.runID) {
		return fmt.Errorf("invalid run id %q", cfg.runID)
	}
	if cfg.soak == 0 {
		cfg.soak = spec.Soak
	}
	if cfg.idle == 0 {
		cfg.idle = spec.Idle
	}
	if cfg.requests <= 0 {
		return errors.New("-requests must be positive")
	}
	if cfg.port <= 0 || cfg.port > 65535 {
		return errors.New("-port out of range")
	}

	key, err := expandHome(cfg.key)
	if err != nil {
		return err
	}
	if _, err := os.Stat(key); err != nil {
		return fmt.Errorf("SSH key: %w", err)
	}
	cfg.key = key

	if cfg.dryRun {
		fmt.Printf("host      %s@%s:%d\n", cfg.user, cfg.host, cfg.port)
		fmt.Printf("app       %s (%s)\n", spec.Name, spec.Image)
		fmt.Printf("run id    %s\n", cfg.runID)
		fmt.Printf("tier      %s\n", cfg.tier)
		fmt.Printf("soak      %s\n", cfg.soak)
		fmt.Printf("idle      %s\n", cfg.idle)
		fmt.Printf("requests  %d\n", cfg.requests)
		fmt.Printf("out       %s/%s.json\n", cfg.out, cfg.runID)
		return nil
	}

	return execute(cfg, spec)
}

func execute(cfg config, spec appSpec) error {
	ctx, cancel := context.WithTimeout(context.Background(),
		cfg.soak+cfg.idle+45*time.Minute)
	defer cancel()

	tmp, err := os.MkdirTemp("", "vpsfit-harness-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)

	if err := extractScripts(filepath.Join(tmp, "scripts")); err != nil {
		return err
	}

	r := remote{host: cfg.host, user: cfg.user, port: cfg.port, key: cfg.key}

	logf("checking ssh to %s", cfg.host)
	if out, err := r.ssh(ctx, "echo ok"); err != nil {
		return fmt.Errorf("ssh: %w: %s", err, out)
	}

	logf("uploading scripts to /opt/vpsfit")
	if _, err := r.ssh(ctx, "mkdir -p /opt/vpsfit"); err != nil {
		return err
	}
	if err := r.upload(ctx, filepath.Join(tmp, "scripts")+"/.", "/opt/vpsfit/"); err != nil {
		return err
	}

	if !cfg.skipBootstrap {
		logf("bootstrap (installs docker, verifies cgroup and swap)")
		cmd := "CALIB_DIR=/opt/vpsfit bash /opt/vpsfit/bootstrap.sh"
		if out, err := r.ssh(ctx, cmd); err != nil {
			return fmt.Errorf("bootstrap failed: %w\n%s", err, out)
		}
	}

	logf("starting fixture %s", spec.Fixture)
	fixture := strings.Join([]string{
		"CALIB_DIR=/opt/vpsfit",
		"NAME=" + sh(spec.Container),
		"IMAGE=" + sh(spec.Image),
		"PORT=" + strconv.Itoa(spec.Port),
		"DATA_DIR=" + sh(spec.DataDir),
		"bash /opt/vpsfit/fixtures/" + spec.Fixture,
	}, " ")
	if out, err := r.ssh(ctx, fixture); err != nil {
		return fmt.Errorf("fixture failed: %w\n%s", err, out)
	}

	digest, err := r.ssh(ctx, fmt.Sprintf(
		"docker image inspect -f '{{index .RepoDigests 0}}' %s", sh(spec.Image)))
	if err != nil {
		return fmt.Errorf("image digest: %w", err)
	}
	digest = strings.TrimSpace(digest)

	version := ""
	if i := strings.LastIndex(spec.Image, ":"); i >= 0 {
		version = spec.Image[i+1:]
	}
	if spec.VersionCmd != "" {
		if v, err := r.ssh(ctx, spec.VersionCmd); err == nil {
			version = strings.TrimSpace(v)
		}
	}

	logf("measuring (soak %s, idle %s, %d requests)", cfg.soak, cfg.idle, cfg.requests)
	measure := strings.Join([]string{
		"RUN_ID=" + sh(cfg.runID),
		"STAGE=run",
		"CONTAINER=" + sh(spec.Container),
		"PORT=" + strconv.Itoa(spec.Port),
		"IMAGE=" + sh(spec.Image),
		"IMAGE_DIGEST=" + sh(digest),
		"APP_VERSION=" + sh(version),
		"APP_ID=" + sh(spec.ID),
		"APP_NAME=" + sh(spec.Name),
		"PROVIDER=" + sh(cfg.provider),
		"PLAN=" + sh(cfg.plan),
		"TIER=" + sh(cfg.tier),
		"DATA_DIR=" + sh(spec.DataDir),
		"SOAK_SECONDS=" + strconv.Itoa(int(cfg.soak.Seconds())),
		"IDLE_SECONDS=" + strconv.Itoa(int(cfg.idle.Seconds())),
		"REQUESTS=" + strconv.Itoa(cfg.requests),
		"OUT_DIR=/opt/vpsfit/out",
		"bash /opt/vpsfit/measure.sh",
	}, " ")
	if out, err := r.ssh(ctx, measure); err != nil {
		return fmt.Errorf("measure failed: %w\n%s", err, out)
	}

	logf("downloading results")
	local := filepath.Join(tmp, "download")
	if err := os.MkdirAll(local, 0o755); err != nil {
		return err
	}
	if err := r.download(ctx,
		fmt.Sprintf("/opt/vpsfit/out/%s", cfg.runID),
		local+"/"); err != nil {
		return err
	}

	runDir := filepath.Join(local, cfg.runID)
	rec, err := loadRecord(filepath.Join(runDir, "run.json"))
	if err != nil {
		return err
	}
	rec["harness_version"] = harnessVersion
	if err := validateRecord(rec, cfg.runID); err != nil {
		return err
	}

	if err := os.MkdirAll(cfg.out, 0o755); err != nil {
		return err
	}
	if err := writeJSON(filepath.Join(cfg.out, cfg.runID+".json"), rec); err != nil {
		return err
	}
	if err := copyRaw(runDir, filepath.Join(cfg.out, "raw", cfg.runID)); err != nil {
		return err
	}

	printSummary(rec)
	fmt.Printf("\nrecord  %s\nraw     %s\n", filepath.Join(cfg.out, cfg.runID+".json"),
		filepath.Join(cfg.out, "raw", cfg.runID))
	fmt.Println("\nDestroy the instance when the data is verified; billing does not stop on power-off.")
	return nil
}

// remote wraps ssh/scp against one host. The system ssh client handles key
// selection, known_hosts, and agent configuration consistently with the manual
// procedure this harness replaces.
type remote struct {
	host, user, key string
	port            int
}

func (r remote) ssh(ctx context.Context, command string) (string, error) {
	args := []string{
		"-i", r.key,
		"-o", "BatchMode=yes",
		"-o", "StrictHostKeyChecking=accept-new",
		"-o", "ConnectTimeout=15",
		"-o", "ServerAliveInterval=30",
		"-p", strconv.Itoa(r.port),
		r.user + "@" + r.host,
		command,
	}
	out, err := exec.CommandContext(ctx, "ssh", args...).CombinedOutput()
	return string(out), err
}

func (r remote) upload(ctx context.Context, local, dest string) error {
	args := []string{
		"-i", r.key,
		"-q", "-r",
		"-o", "BatchMode=yes",
		"-o", "StrictHostKeyChecking=accept-new",
		"-P", strconv.Itoa(r.port),
		local,
		r.user + "@" + r.host + ":" + dest,
	}
	out, err := exec.CommandContext(ctx, "scp", args...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("scp upload: %w: %s", err, out)
	}
	return nil
}

func (r remote) download(ctx context.Context, src, local string) error {
	args := []string{
		"-i", r.key,
		"-q", "-r",
		"-o", "BatchMode=yes",
		"-o", "StrictHostKeyChecking=accept-new",
		"-P", strconv.Itoa(r.port),
		r.user + "@" + r.host + ":" + src,
		local,
	}
	out, err := exec.CommandContext(ctx, "scp", args...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("scp download: %w: %s", err, out)
	}
	return nil
}

func extractScripts(dir string) error {
	return fs.WalkDir(scriptsFS, "scripts", func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		target := filepath.Join(dir, strings.TrimPrefix(strings.TrimPrefix(path, "scripts"), "/"))
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		data, err := scriptsFS.ReadFile(path)
		if err != nil {
			return err
		}
		mode := os.FileMode(0o644)
		if strings.HasSuffix(path, ".sh") {
			mode = 0o755
		}
		return os.WriteFile(target, data, mode)
	})
}

func loadRecord(path string) (map[string]any, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var rec map[string]any
	if err := json.Unmarshal(data, &rec); err != nil {
		return nil, fmt.Errorf("run.json: %w", err)
	}
	return rec, nil
}

func validateRecord(rec map[string]any, runID string) error {
	if got, _ := rec["run_id"].(string); got != runID {
		return fmt.Errorf("run.json run_id = %q, want %q", got, runID)
	}
	cg, ok := rec["cgroup"].(map[string]any)
	if !ok {
		return errors.New("run.json missing cgroup")
	}
	if v, ok := cg["memory_max_bytes"].(float64); !ok || int64(v) != 1<<30 {
		return fmt.Errorf("cgroup limit is %v, want 1073741824", cg["memory_max_bytes"])
	}
	metrics, ok := rec["metrics"].(map[string]any)
	if !ok {
		return errors.New("run.json missing metrics")
	}
	if _, ok := metrics["oom"].(bool); !ok {
		return errors.New("run.json missing metrics.oom")
	}
	return nil
}

func writeJSON(path string, rec map[string]any) error {
	data, err := json.MarshalIndent(rec, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, append(data, '\n'), 0o644)
}

func copyRaw(src, dst string) error {
	entries, err := os.ReadDir(src)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dst, 0o755); err != nil {
		return err
	}
	for _, e := range entries {
		if e.Name() == "run.json" || e.IsDir() {
			continue
		}
		data, err := os.ReadFile(filepath.Join(src, e.Name()))
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(dst, e.Name()), data, 0o644); err != nil {
			return err
		}
	}
	return nil
}

func printSummary(rec map[string]any) {
	metrics, _ := rec["metrics"].(map[string]any)
	idle, _ := metrics["idle_anon_mb"].(map[string]any)
	disk, _ := metrics["disk"].(map[string]any)
	fmt.Printf("\nrun %v\n", rec["run_id"])
	fmt.Printf("  idle anon   %v MB (max %v, %v samples)\n", idle["median"], idle["max"], idle["samples"])
	fmt.Printf("  peak anon   %v MB\n", metrics["peak_anon_mb"])
	fmt.Printf("  peak cgroup %v MB\n", metrics["cgroup_memory_peak_mb"])
	fmt.Printf("  image       %v bytes\n", disk["image_bytes"])
	fmt.Printf("  oom         %v\n", metrics["oom"])
}

func logf(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "[harness] "+format+"\n", args...)
}

func expandHome(path string) (string, error) {
	if !strings.HasPrefix(path, "~/") {
		return path, nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, path[2:]), nil
}

func sh(s string) string {
	if s == "" {
		return "''"
	}
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

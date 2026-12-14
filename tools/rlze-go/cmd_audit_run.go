package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

func usageAuditRun() string {
	return "usage: rlze audit-run [--repo PATH] [--tf2 root] [--css-vpk path] [--fastdl tf-web-root] [--collect|--report] [ported.bsp[=original.bsp] ...]\n"
}

func cmdAuditRun(args []string) int {
	repo, err := os.Getwd()
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-run: %v\n", err)
		return 2
	}
	tf2Root := ""
	cssVpk := ""
	fastdl := ""
	sshHost := ""
	remoteTf2 := "~/tf2server"
	remoteMaps := "~/tf2server/tf/maps"
	remoteCss := "~/css_assets/cstrike/cstrike_pak_dir.vpk"
	remoteFastdl := "/var/www/html/tf"
	mode := "both"
	positional := []string{}
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch {
		case a == "--repo" || strings.HasPrefix(a, "--repo="):
			v, n, ok := splitFlag(args, i, "--repo")
			if !ok {
				return 2
			}
			repo = v
			i += n - 1
		case a == "--tf2" || strings.HasPrefix(a, "--tf2="):
			v, n, ok := splitFlag(args, i, "--tf2")
			if !ok {
				return 2
			}
			tf2Root = v
			i += n - 1
		case a == "--css-vpk" || strings.HasPrefix(a, "--css-vpk="):
			v, n, ok := splitFlag(args, i, "--css-vpk")
			if !ok {
				return 2
			}
			cssVpk = v
			i += n - 1
		case a == "--fastdl" || strings.HasPrefix(a, "--fastdl="):
			v, n, ok := splitFlag(args, i, "--fastdl")
			if !ok {
				return 2
			}
			fastdl = v
			i += n - 1
		case a == "--ssh" || strings.HasPrefix(a, "--ssh="):
			v, n, ok := splitFlag(args, i, "--ssh")
			if !ok {
				return 2
			}
			sshHost = v
			i += n - 1
		case a == "--remote-tf2" || strings.HasPrefix(a, "--remote-tf2="):
			v, n, ok := splitFlag(args, i, "--remote-tf2")
			if !ok {
				return 2
			}
			remoteTf2 = v
			i += n - 1
		case a == "--remote-maps" || strings.HasPrefix(a, "--remote-maps="):
			v, n, ok := splitFlag(args, i, "--remote-maps")
			if !ok {
				return 2
			}
			remoteMaps = v
			i += n - 1
		case a == "--remote-css" || strings.HasPrefix(a, "--remote-css="):
			v, n, ok := splitFlag(args, i, "--remote-css")
			if !ok {
				return 2
			}
			remoteCss = v
			i += n - 1
		case a == "--remote-fastdl" || strings.HasPrefix(a, "--remote-fastdl="):
			v, n, ok := splitFlag(args, i, "--remote-fastdl")
			if !ok {
				return 2
			}
			remoteFastdl = v
			i += n - 1
		case a == "--collect":
			mode = "collect"
		case a == "--report":
			mode = "report"
		case a == "-h" || a == "--help":
			fmt.Print(usageAuditRun())
			return 0
		case strings.HasPrefix(a, "-"):
			fmt.Fprintf(os.Stderr, "rlze audit-run: unknown argument %q\n", a)
			return 2
		default:
			positional = append(positional, a)
		}
	}
	if tf2Root == "" {
		tf2Root = filepath.Dir(repo)
	}
	if mode != "report" {
		if sshHost != "" {
			return cmdAuditRunSSH(repo, sshHost, remoteTf2, remoteMaps, remoteCss, remoteFastdl, positional)
		}
		if len(positional) == 0 {
			mapsDir := filepath.Join(tf2Root, "tf", "maps")
			files, _ := filepath.Glob(filepath.Join(mapsDir, "ze_*.bsp"))
			zm, _ := filepath.Glob(filepath.Join(mapsDir, "zm_*.bsp"))
			files = append(files, zm...)
			positional = files
		}
		rawDir := filepath.Join(repo, "audit", "raw")
		if err := os.MkdirAll(rawDir, 0o755); err != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-run: %v\n", err)
			return 1
		}
		o := auditCollectOptions{tf2Root: tf2Root, cssVpk: cssVpk, fastdl: fastdl, maps: positional}
		for _, spec := range positional {
			ported, original, _ := strings.Cut(spec, "=")
			out, err := collectAuditMap(ported, original, o)
			if err != nil {
				out = map[string]any{"map": strings.TrimSuffix(filepath.Base(ported), filepath.Ext(ported)), "bsp": filepath.Base(ported), "fatal": err.Error()}
			}
			b, err := json.Marshal(out)
			if err != nil {
				fmt.Fprintf(os.Stderr, "rlze audit-run: %v\n", err)
				return 1
			}
			mapName, _ := out["map"].(string)
			path := filepath.Join(rawDir, mapName+".json")
			if err := os.WriteFile(path, b, 0o644); err != nil {
				fmt.Fprintf(os.Stderr, "rlze audit-run: %v\n", err)
				return 1
			}
			fmt.Printf("%s: collected\n", mapName)
		}
	}
	if mode != "collect" {
		return cmdAuditReport([]string{"--repo", repo})
	}
	return 0
}

func cmdAuditRunSSH(repo, host, remoteTf2, remoteMaps, remoteCss, remoteFastdl string, specs []string) int {
	moduleDir := filepath.Join(repo, "tools", "rlze-go")
	tmpDir := os.TempDir()
	name := "rlze-audit"
	if runtime.GOOS == "windows" {
		name = "rlze-audit.exe"
	}
	localBin := filepath.Join(tmpDir, name)
	build := exec.Command("go", "build", "-o", localBin, ".")
	build.Dir = moduleDir
	build.Env = append(os.Environ(), "GOOS=linux", "GOARCH=amd64")
	if out, err := build.CombinedOutput(); err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-run: cross-build failed: %v\n%s", err, out)
		return 1
	}
	defer os.Remove(localBin)

	remoteBin := "/tmp/rlze-audit"
	if out, err := exec.Command("scp", "-q", localBin, host+":"+remoteBin).CombinedOutput(); err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-run: upload failed: %v\n%s", err, out)
		return 1
	}
	defer exec.Command("ssh", host, "rm -f "+remoteBin).Run()

	if len(specs) == 0 {
		script := fmt.Sprintf("cd %s && for f in ze_*.bsp zm_*.bsp; do [ -f \"$f\" ] && echo \"%s/$f\"; done", remoteMaps, remoteMaps)
		out, err := exec.Command("ssh", host, script).CombinedOutput()
		if err != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-run: remote map listing failed: %v\n%s", err, out)
			return 1
		}
		for _, line := range strings.Split(strings.TrimSpace(string(out)), "\n") {
			if line != "" {
				specs = append(specs, strings.TrimSpace(line))
			}
		}
	}
	if len(specs) == 0 {
		fmt.Println("No ported BSPs found.")
		return 0
	}

	args := []string{host, remoteBin, "audit-collect",
		"--tf2", remoteTf2,
		"--css-vpk", remoteCss,
		"--fastdl", remoteFastdl}
	args = append(args, specs...)
	_ = args
	remoteArgs := append([]string{remoteBin, "audit-collect",
		"--tf2", remoteTf2,
		"--css-vpk", remoteCss,
		"--fastdl", remoteFastdl}, specs...)
	out, err := exec.Command("ssh", host, strings.Join(shellQuoteArgs(remoteArgs), " ")).CombinedOutput()
	if err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-run: remote collection failed: %v\n%s", err, out)
		return 1
	}

	rawDir := filepath.Join(repo, "audit", "raw")
	if err := os.MkdirAll(rawDir, 0o755); err != nil {
		fmt.Fprintf(os.Stderr, "rlze audit-run: %v\n", err)
		return 1
	}
	for _, line := range strings.Split(strings.TrimSpace(string(out)), "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		var d map[string]any
		if err := json.Unmarshal([]byte(line), &d); err != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-run: invalid JSON line: %v\n", err)
			continue
		}
		name, _ := d["map"].(string)
		if name == "" {
			continue
		}
		if err := os.WriteFile(filepath.Join(rawDir, name+".json"), []byte(line), 0o644); err != nil {
			fmt.Fprintf(os.Stderr, "rlze audit-run: %v\n", err)
			return 1
		}
		fmt.Printf("%s: collected\n", name)
	}
	return cmdAuditReport([]string{"--repo", repo})
}

func shellQuoteArgs(args []string) []string {
	out := make([]string, 0, len(args))
	for _, a := range args {
		if strings.ContainsAny(a, " \t\n\"'") {
			a = "'" + strings.ReplaceAll(a, "'", "'\"'\"'") + "'"
		}
		out = append(out, a)
	}
	return out
}

// Package tests holds the base image's contract tests: they read the Dockerfile, scripts, locks
// and notices and fail when they disagree.
package tests

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func mustRead(t *testing.T, name string) []byte {
	t.Helper()
	payload, err := os.ReadFile(name)
	if err != nil {
		t.Fatalf("read %s: %v", name, err)
	}
	return payload
}

func assertFileContains(t *testing.T, path, expected string) {
	t.Helper()
	if !strings.Contains(string(mustRead(t, path)), expected) {
		t.Errorf("%s does not contain %q", path, expected)
	}
}

// posixShell is dash when installed, as Debian's /bin/sh is.
func posixShell(t *testing.T) string {
	t.Helper()
	if dash, err := exec.LookPath("dash"); err == nil {
		return dash
	}
	return "sh"
}

// dockerfileStage is the text of the Dockerfile stage named name, from its
// FROM line up to the next FROM.
func dockerfileStage(t *testing.T, dockerfile, name string) (from, body string) {
	t.Helper()
	for _, stage := range strings.Split(dockerfile, "\nFROM ")[1:] {
		header, rest, _ := strings.Cut(stage, "\n")
		if strings.HasSuffix(header, " AS "+name) {
			return strings.TrimSuffix(header, " AS "+name), rest
		}
	}
	t.Fatalf("the Dockerfile has no %s stage", name)
	return "", ""
}

func writeFile(t *testing.T, path, content string, mode os.FileMode) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), mode); err != nil {
		t.Fatal(err)
	}
}

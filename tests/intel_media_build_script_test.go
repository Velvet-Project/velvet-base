package tests

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// gnuSHA256 finds a GNU sha256sum, for the build's --strict and --quiet, or returns "".
func gnuSHA256() string {
	for _, name := range []string{"sha256sum", "gsha256sum"} {
		if path, err := exec.LookPath(name); err == nil {
			if output, err := exec.Command(path, "--version").Output(); err == nil && strings.Contains(string(output), "GNU coreutils") {
				return path
			}
		}
	}
	return ""
}

// buildScriptRun runs body against the script's functions under set -eu, with a fixture readelf
// ($FAKE_READELF/<option>, or failure if $FAKE_READELF/fail exists) and GNU sha256sum on PATH.
func buildScriptRun(t *testing.T, dir, body string) (string, error) {
	t.Helper()
	script, err := filepath.Abs("../scripts/build-intel-media.sh")
	if err != nil {
		t.Fatal(err)
	}
	bin := filepath.Join(dir, "bin")
	writeFile(t, filepath.Join(bin, "readelf"), "#!/bin/sh\n[ ! -e \"$FAKE_READELF/fail\" ] || exit 1\ncat \"$FAKE_READELF/${1#--}\"\n", 0o755)
	if sha := gnuSHA256(); sha != "" {
		if err := os.Symlink(sha, filepath.Join(bin, "sha256sum")); err != nil {
			t.Fatal(err)
		}
	}
	work := filepath.Join(dir, "work")
	if err := os.MkdirAll(work, 0o755); err != nil {
		t.Fatal(err)
	}
	command := exec.Command(posixShell(t), "-c", `. "$SCRIPT"; set -eu; work=$WORK; `+body)
	command.Dir = dir
	command.Env = append(os.Environ(),
		"BUILD_INTEL_MEDIA_FUNCTIONS_ONLY=1", "SCRIPT="+script, "WORK="+work,
		"FAKE_READELF="+filepath.Join(dir, "readelf"), "PATH="+bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	output, err := command.CombinedOutput()
	return string(output), err
}

// Under dash, a failed listing or loop step stops the build; a pipe would hide a producer's failure.
func TestIntelMediaBuildLoopsFailTheBuild(t *testing.T) {
	const licence = "MIT license text\n"
	const licenceSHA = "9d0ed8eb2f7b9e1d7f1e5e8a4f52a3e2c2b5f8d0f1c1d0a6a5b9b5b4b3a2a1a0" // deliberately wrong
	sha := gnuSHA256()
	if sha == "" {
		t.Skip("GNU coreutils' sha256sum is not installed (the image build uses it)")
	}
	sum := func(t *testing.T, dir string) string {
		t.Helper()
		output, err := exec.Command(sha, filepath.Join(dir, "LICENSE")).Output()
		if err != nil {
			t.Fatal(err)
		}
		return strings.Fields(string(output))[0]
	}
	for _, test := range []struct {
		name    string
		setup   func(t *testing.T, dir string) string
		succeed bool
	}{
		{"licenses copied", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "src/LICENSE"), licence, 0o644)
			return `licence_sums() { echo "` + sum(t, filepath.Join(dir, "src")) + `  LICENSE"; }; install_licences gmmlib src out; cmp src/LICENSE out/LICENSE`
		}, true},
		{"license lookup fails", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "src/LICENSE"), licence, 0o644)
			return `licence_sums() { false; }; install_licences gmmlib src out`
		}, false},
		{"license differs from the lock", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "src/LICENSE"), licence, 0o644)
			return `licence_sums() { echo "` + licenceSHA + `  LICENSE"; }; install_licences gmmlib src out`
		}, false},
		{"license copy fails", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "src/LICENSE"), licence, 0o644)
			writeFile(t, filepath.Join(dir, "out"), "a file where the directory goes", 0o644)
			return `licence_sums() { echo "` + sum(t, filepath.Join(dir, "src")) + `  LICENSE"; }; install_licences gmmlib src out`
		}, false},
		{"libraries copied", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "lib/libva.so.2"), "elf", 0o644)
			writeFile(t, filepath.Join(dir, "lib/libva.so"), "development link", 0o644)
			return `copy_libraries lib out; test -f out/libva.so.2; test ! -e out/libva.so`
		}, true},
		{"library list fails", func(t *testing.T, dir string) string {
			return `copy_libraries missing out`
		}, false},
		{"library copy fails", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "lib/libva.so.2"), "elf", 0o644)
			writeFile(t, filepath.Join(dir, "out"), "a file where the directory goes", 0o644)
			return `copy_libraries lib out`
		}, false},
		{"stripped, hardened and fortified", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "readelf/section-headers"), "  [ 1] .text PROGBITS\n", 0o644)
			writeFile(t, filepath.Join(dir, "readelf/program-headers"), "  GNU_RELRO 0x1 0x1\n", 0o644)
			writeFile(t, filepath.Join(dir, "readelf/dynamic"), " 0x000000000000001e (FLAGS) BIND_NOW\n", 0o644)
			writeFile(t, filepath.Join(dir, "readelf/dyn-syms"), "    12: 0 0 FUNC GLOBAL DEFAULT UND __memcpy_chk@GLIBC_2.3.4 (3)\n", 0o644)
			return `echo lib.so >list; check_stripped list; check_hardened list; check_fortify_imports list`
		}, true},
		{"unstripped", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "readelf/section-headers"), "  [29] .symtab SYMTAB\n", 0o644)
			return `echo lib.so >list; check_stripped list`
		}, false},
		{"strip check cannot read", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "readelf/fail"), "", 0o644)
			return `echo lib.so >list; check_stripped list`
		}, false},
		{"no BIND_NOW", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "readelf/program-headers"), "  GNU_RELRO 0x1 0x1\n", 0o644)
			writeFile(t, filepath.Join(dir, "readelf/dynamic"), " 0x000000000000000e (SONAME) libva.so.2\n", 0o644)
			return `echo lib.so >list; check_hardened list`
		}, false},
		{"no GNU_RELRO", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "readelf/program-headers"), "  LOAD 0x0 0x0\n", 0o644)
			writeFile(t, filepath.Join(dir, "readelf/dynamic"), " 0x000000006ffffffb (FLAGS_1) Flags: NOW\n", 0o644)
			return `echo lib.so >list; check_hardened list`
		}, false},
		{"hardening check cannot read", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "readelf/fail"), "", 0o644)
			return `echo lib.so >list; check_hardened list`
		}, false},
		{"no fortified import", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "readelf/dyn-syms"), "    12: 0 0 FUNC GLOBAL DEFAULT UND memcpy@GLIBC_2.14 (4)\n", 0o644)
			return `echo lib.so >list; check_fortify_imports list`
		}, false},
		{"fortify check cannot read", func(t *testing.T, dir string) string {
			writeFile(t, filepath.Join(dir, "readelf/fail"), "", 0o644)
			return `echo lib.so >list; check_fortify_imports list`
		}, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			dir := t.TempDir()
			output, err := buildScriptRun(t, dir, test.setup(t, dir))
			if test.succeed && err != nil {
				t.Fatalf("failed: %v\n%s", err, output)
			}
			if !test.succeed && err == nil {
				t.Fatalf("passed, want the build to stop:\n%s", output)
			}
		})
	}
}

// Later flags must not override Debian's fortify, optimization or strong stack protector, as
// gmmlib's plain -fstack-protector would without the build's rewrite.
func TestIntelMediaBuildChecksCompileCommands(t *testing.T) {
	if _, err := exec.LookPath("python3"); err != nil {
		t.Skip("python3 is not installed (the image build installs it)")
	}
	debian := "-g -O2 -fstack-protector-strong -fcf-protection -Wdate-time -D_FORTIFY_SOURCE=3"
	for _, test := range []struct {
		name, command string
		succeed       bool
	}{
		{"Debian's flags", "c++ " + debian + " -fPIC -c a.cpp", true},
		{"a weaker stack protector after Debian's", "c++ " + debian + " -fstack-protector -c a.cpp", false},
		{"every function protected", "c++ " + debian + " -fstack-protector-all -c a.cpp", true},
		{"no flags", "c++ -O2 -c a.cpp", false},
		{"the project's level after Debian's", "c++ " + debian + " -D_FORTIFY_SOURCE=2 -c a.cpp", false},
		{"undefined after Debian's", "c++ " + debian + " -U_FORTIFY_SOURCE -c a.cpp", false},
		{"no optimization", "c++ " + debian + " -O0 -c a.cpp", false},
		{"no stack protector", "c++ " + debian + " -fno-stack-protector -c a.cpp", false},
	} {
		t.Run(test.name, func(t *testing.T) {
			dir := t.TempDir()
			commands := `[{"directory": "/b", "file": "/s/x.s", "command": "as x.s"}, {"directory": "/b", "file": "/s/a.cpp", "command": "` + test.command + `"}]`
			writeFile(t, filepath.Join(dir, "build/compile_commands.json"), commands, 0o644)
			output, err := buildScriptRun(t, dir, `check_compile_flags build 3`)
			if test.succeed != (err == nil) {
				t.Fatalf("%q: error %v, want success %v:\n%s", test.command, err, test.succeed, output)
			}
		})
	}
}

func TestIntelMediaBuildChecksTheSBOMAgainstTheLock(t *testing.T) {
	if _, err := exec.LookPath("python3"); err != nil {
		t.Skip("python3 is not installed (the image build installs it)")
	}
	lock := string(mustRead(t, "../media/intel-media-stack.lock.json"))
	sbom := string(mustRead(t, intelMediaSBOMPath))
	for _, test := range []struct {
		name, sbom string
		succeed    bool
	}{
		{"the committed SBOM", sbom, true},
		{"a changed license", strings.Replace(sbom, `"expression": "MIT"`, `"expression": "Apache-2.0"`, 1), false},
		{"a changed archive hash", strings.Replace(sbom, `"content": "`, `"content": "0`, 1), false},
	} {
		t.Run(test.name, func(t *testing.T) {
			if test.sbom == sbom && test.name != "the committed SBOM" {
				t.Fatal("the mutation did not change the SBOM")
			}
			dir := t.TempDir()
			writeFile(t, filepath.Join(dir, "lock.json"), lock, 0o644)
			writeFile(t, filepath.Join(dir, "sbom.json"), test.sbom, 0o644)
			output, err := buildScriptRun(t, dir, `check_sbom lock.json sbom.json`)
			if test.succeed != (err == nil) {
				t.Fatalf("error %v, want success %v:\n%s", err, test.succeed, output)
			}
		})
	}
}

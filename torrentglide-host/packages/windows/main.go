// TorrentGlide-Setup.exe: install.ps1 for a double click, with no window but
// its last message.
//
// It carries install.ps1, rqbit.exe and messages.json (build.ts copies them
// in beside this file), writes the first two to a temp folder and runs
// `install.ps1 -RqbitExe <rqbit.exe>` with Windows PowerShell, hidden. Then
// it says what happened in a message box, in Windows' display language: done,
// or the end of the script's error, with the whole output kept in
// %TEMP%\TorrentGlide-Setup.log. `-Uninstall` is passed on, without rqbit.
//
// It's a GUI program (-H windowsgui), so a double click opens no console.

//go:build windows

package main

import (
	_ "embed"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"
)

//go:embed install.ps1
var script []byte

//go:embed rqbit.exe
var rqbit []byte

//go:embed messages.json
var messagesJSON []byte

type text struct {
	Done        string `json:"done"`
	Failed      string `json:"failed"`
	Log         string `json:"log"`
	Uninstalled string `json:"uninstalled"`
}

var (
	user32   = syscall.NewLazyDLL("user32.dll")
	kernel32 = syscall.NewLazyDLL("kernel32.dll")
)

const (
	mbOK               = 0x0
	mbIconError        = 0x10
	mbIconInformation  = 0x40
	mbSetForeground    = 0x10000
	createNoWindow     = 0x08000000
	errorAlreadyExists = 183
)

func main() {
	t := pickText()
	// One at a time: a second double click while the first runs does nothing.
	name, _ := syscall.UTF16PtrFromString(`Local\TorrentGlide-Setup`)
	_, _, lastErr := kernel32.NewProc("CreateMutexW").Call(0, 0, uintptr(unsafe.Pointer(name)))
	if lastErr == syscall.Errno(errorAlreadyExists) {
		return
	}

	uninstall := false
	for _, arg := range os.Args[1:] {
		if strings.EqualFold(arg, "-Uninstall") {
			uninstall = true
		}
	}
	logPath := filepath.Join(os.TempDir(), "TorrentGlide-Setup.log")
	out, err := run(uninstall)
	_ = os.WriteFile(logPath, out, 0o644)
	if err != nil {
		reason := lastLines(string(out), 6)
		if reason == "" {
			reason = err.Error()
		}
		show(t.Failed+"\n\n"+reason+"\n\n"+strings.ReplaceAll(t.Log, "{log}", logPath), mbIconError)
		os.Exit(1)
	}
	if uninstall {
		show(t.Uninstalled, mbIconInformation)
	} else {
		show(t.Done, mbIconInformation)
	}
}

// run writes install.ps1 and rqbit.exe to a temp folder and runs the script
// there, hidden, returning everything it printed.
func run(uninstall bool) ([]byte, error) {
	dir, err := os.MkdirTemp("", "torrentglide-setup-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "install.ps1")
	if err := os.WriteFile(path, script, 0o644); err != nil {
		return nil, err
	}
	args := []string{"-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", path}
	if uninstall {
		args = append(args, "-Uninstall")
	} else {
		exe := filepath.Join(dir, "rqbit.exe")
		if err := os.WriteFile(exe, rqbit, 0o755); err != nil {
			return nil, err
		}
		args = append(args, "-RqbitExe", exe)
	}
	// Windows PowerShell by its full path: it comes with every Windows since 7.
	powershell := filepath.Join(os.Getenv("SystemRoot"), "System32", "WindowsPowerShell", "v1.0", "powershell.exe")
	cmd := exec.Command(powershell, args...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
	return cmd.CombinedOutput()
}

// pickText takes the messages in Windows' display language, English when
// there are none in it.
func pickText() text {
	var all map[string]text
	if err := json.Unmarshal(messagesJSON, &all); err != nil {
		panic(err)
	}
	id, _, _ := kernel32.NewProc("GetUserDefaultUILanguage").Call()
	// The primary language of a LANGID (its low 10 bits).
	languages := map[uintptr]string{
		0x07: "de", 0x09: "en", 0x0a: "es", 0x0c: "fr", 0x10: "it", 0x11: "ja",
		0x15: "pl", 0x16: "pt-BR", 0x19: "ru", 0x1f: "tr", 0x22: "uk", 0x04: "zh-CN",
	}
	if t, ok := all[languages[id&0x3ff]]; ok {
		return t
	}
	return all["en"]
}

// lastLines is the end of PowerShell's output, where a thrown error says why.
func lastLines(out string, n int) string {
	lines := []string{}
	for _, line := range strings.Split(strings.ReplaceAll(out, "\r\n", "\n"), "\n") {
		if line = strings.TrimSpace(line); line != "" {
			lines = append(lines, line)
		}
	}
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "\n")
}

func show(message string, icon uintptr) {
	m, _ := syscall.UTF16PtrFromString(message)
	title, _ := syscall.UTF16PtrFromString("TorrentGlide")
	user32.NewProc("MessageBoxW").Call(0, uintptr(unsafe.Pointer(m)), uintptr(unsafe.Pointer(title)), mbOK|icon|mbSetForeground)
}

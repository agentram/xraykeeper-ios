//go:build ios

package androidbridge

import (
	"os"
	"os/exec"
	"runtime"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

type allowAllSockets struct{}

func (allowAllSockets) Protect(int32) bool { return true }

// The tunnel extension restarts the engine on every network change and
// profile switch. Each stop must end the packet reader of that engine run.
//
// Build with -tags ios on a Mac. In a macOS test binary the first engine start
// stalls when Go's asynchronous preemption is on: a thread spins in the
// runtime waiting for an extra M, the path for a signal that arrives on a
// thread without one (issue #30). With GODEBUG=asyncpreemptoff=1 the test
// passes, so it runs itself again in a child process with that setting.
func TestEngineRestartsEndThePacketReader(t *testing.T) {
	if !strings.Contains(os.Getenv("GODEBUG"), "asyncpreemptoff=1") {
		child := exec.Command(os.Args[0], "-test.run=^TestEngineRestartsEndThePacketReader$",
			"-test.count=1", "-test.timeout=60s")
		godebug := "asyncpreemptoff=1"
		if current := os.Getenv("GODEBUG"); current != "" {
			godebug = current + "," + godebug
		}
		child.Env = append(os.Environ(), "GODEBUG="+godebug)
		if out, err := child.CombinedOutput(); err != nil {
			t.Fatalf("engine restarts in a child process: %v\n%s", err, out)
		}
		return
	}
	link := "vless://389fa2c5-8d43-47fc-a223-1bd35ed2f02b@restart.example.test:443?security=tls&type=tcp" +
		"&sni=restart.example.test&encryption=none&flow=xtls-rprx-vision&fp=chrome#Restart"
	run := func() {
		pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_DGRAM, 0)
		if err != nil {
			t.Fatal(err)
		}
		defer unix.Close(pair[0])
		defer unix.Close(pair[1])
		if code := Start(link, "127.0.0.1", int32(pair[1]), allowAllSockets{}); code != "" {
			t.Fatalf("start: %s", code)
		}
		time.Sleep(100 * time.Millisecond)
		Stop()
	}
	run()
	time.Sleep(200 * time.Millisecond)
	base := runtime.NumGoroutine()
	for i := 0; i < 8; i++ {
		run()
	}
	deadline := time.Now().Add(3 * time.Second)
	for runtime.NumGoroutine() > base+2 && time.Now().Before(deadline) {
		runtime.GC()
		time.Sleep(50 * time.Millisecond)
	}
	if n := runtime.NumGoroutine(); n > base+2 {
		t.Fatalf("goroutines grew from %d to %d after 8 engine restarts", base, n)
	}
}

// homeops-net is the desktop helper: it starts the shared tunnel node and
// prints one JSON line {"listen","token"} for the app, then serves until killed.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"

	"github.com/alfinjiji/homeops/native/homeops-net/core"
)

func main() {
	stateDir := flag.String("state-dir", "", "directory for node state (required)")
	hostname := flag.String("hostname", "homeops-client", "name of this node on the tailnet")
	authKey := flag.String("authkey", "", "single-use pre-auth key (first start only)")
	target := flag.String("target", "", "server host:port on the tailnet (required)")
	flag.Parse()
	if *stateDir == "" || *target == "" {
		fmt.Fprintln(os.Stderr, "usage: homeops-net --state-dir DIR --target HOST:443 [--hostname NAME] [--authkey KEY]")
		os.Exit(2)
	}
	n, err := core.Start(core.Config{StateDir: *stateDir, Hostname: *hostname, AuthKey: *authKey, Target: *target})
	if err != nil {
		fmt.Fprintln(os.Stderr, "homeops-net:", err)
		os.Exit(1)
	}
	defer n.Stop()
	line, _ := json.Marshal(n.End)
	fmt.Println(string(line)) // the only line written to stdout
	c := make(chan os.Signal, 1)
	signal.Notify(c, os.Interrupt)
	<-c
}

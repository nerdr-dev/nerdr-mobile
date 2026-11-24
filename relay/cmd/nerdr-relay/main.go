// nerdr-relay is the hosted server of nerdr's mobile app. Today it is the
// push gateway: it takes notifications from connectors and sends them to
// phones through Firebase.
//
//	nerdr-relay [--listen ADDR] [--data DIR] [--fcm KEYFILE]
//
// It speaks plain HTTP: run it on the connector's own machine, or behind
// a proxy that adds TLS.
package main

import (
	"flag"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/relay/internal/relay"
)

func main() {
	listen := flag.String("listen", "127.0.0.1:8787", "the address to listen on")
	data := flag.String("data", ".", "the folder the relay keeps its devices in")
	fcm := flag.String("fcm", "", "the Firebase service account's key file; without it, messages are logged and not sent")
	flag.Parse()

	if err := os.MkdirAll(*data, 0o700); err != nil {
		log.Fatal(err)
	}
	store, err := relay.OpenFileStore(filepath.Join(*data, "devices.json"))
	if err != nil {
		log.Fatal(err)
	}
	s := &relay.Server{Store: store, Log: log.Printf}
	if *fcm == "" {
		log.Print("no --fcm: messages are logged, not sent")
		s.Sender = relay.LogSender{Log: log.Printf}
	} else if s.Sender, err = relay.NewFCM(*fcm); err != nil {
		log.Fatal(err)
	}
	log.Printf("listening on %s", *listen)
	srv := &http.Server{Addr: *listen, Handler: s.Handler(), ReadHeaderTimeout: 10 * time.Second,
		// A request is small; one that trickles in holds no connection.
		ReadTimeout: 30 * time.Second, IdleTimeout: 2 * time.Minute}
	log.Fatal(srv.ListenAndServe())
}

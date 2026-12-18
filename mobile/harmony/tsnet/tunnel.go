package main

import (
	"context"
	"io"
	"net"
	"net/http"
	"regexp"
	"time"
)

var serveHost = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.ts\.net$`)

type tunnel struct {
	ctx  context.Context
	host string
	dial func(context.Context) (net.Conn, error)
}

func (t tunnel) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	// No arbitrary HTTP, port forwarding or cleartext access. TLS stays end to end.
	if r.Method != http.MethodConnect || r.RequestURI != t.host+":443" || r.Host != r.RequestURI || r.ContentLength != 0 || len(r.TransferEncoding) != 0 {
		http.Error(w, "Forbidden", 403)
		return
	}
	if t.ctx.Err() != nil {
		http.Error(w, "Offline", 502)
		return
	}
	// A disappearing WebView cancels its own dial without stopping the node.
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	detach := context.AfterFunc(t.ctx, cancel)
	upstream, err := t.dial(ctx)
	detach()
	if err == nil && (ctx.Err() != nil || t.ctx.Err() != nil) {
		upstream.Close()
		err = net.ErrClosed
	}
	cancel()
	if err != nil {
		http.Error(w, "Offline", 502)
		return
	}
	defer upstream.Close()
	client, buf, err := http.NewResponseController(w).Hijack()
	if err != nil {
		return
	}
	defer client.Close()
	stop := context.AfterFunc(t.ctx, func() { client.Close(); upstream.Close() })
	defer stop()
	client.SetDeadline(time.Time{})
	if _, err = io.WriteString(client, "HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
		return
	}
	go func() {
		_, err := io.Copy(upstream, buf.Reader)
		// A local half-close can leave response bytes in flight. Give the
		// upstream a bounded chance to finish, even on a silent route.
		if cw, ok := upstream.(interface{ CloseWrite() error }); err == nil && ok && cw.CloseWrite() == nil {
			until := time.Now().Add(5 * time.Second)
			if upstream.SetReadDeadline(until) == nil && client.SetWriteDeadline(until) == nil {
				return
			}
		}
		upstream.Close()
	}()
	io.Copy(client, upstream)
}

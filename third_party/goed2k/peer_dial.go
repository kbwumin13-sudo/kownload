package goed2k

import (
	"context"
	"net"
	"time"
)

// Only the session loop adopts a completed socket. A slow/offline candidate
// cannot block reads from the peers that are already supplying the file.
type pendingDial struct {
	ctx    context.Context
	cancel context.CancelFunc
	ready  chan net.Conn
}

func (c *Connection) beginDial(addr *net.TCPAddr) {
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	d := &pendingDial{ctx, cancel, make(chan net.Conn)}
	c.dial = d
	go func() {
		conn, err := (&net.Dialer{}).DialContext(ctx, "tcp4", addr.String())
		if err != nil {
			cancel()
			return
		}
		select {
		case d.ready <- conn:
		case <-ctx.Done():
			conn.Close()
		}
	}()
}

func (c *Connection) pollDial(connected func()) bool {
	d := c.dial
	if d == nil {
		return c.socket != nil
	}
	select {
	case <-d.ctx.Done():
		c.Close(IOException)
		return false
	case sock := <-d.ready:
		d.cancel()
		c.dial = nil
		c.socket = sock
		c.lastReceive = CurrentTime()
		connected()
		return true
	default:
		return false
	}
}

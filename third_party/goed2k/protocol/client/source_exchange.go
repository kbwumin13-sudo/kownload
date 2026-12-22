package client

import (
	"bytes"
	"encoding/binary"
	"errors"
	"math/bits"

	"github.com/monkeyWie/goed2k/protocol"
)

const (
	RequestSources     = 0x81
	AnswerSources      = 0x82
	RequestSources2    = 0x83
	AnswerSources2     = 0x84
	MaxExchangeVersion = 4
	MaxExchangeEntries = 501
)

var errExchange = errors.New("invalid source exchange payload")

type Source struct {
	Point   protocol.Endpoint
	Server  protocol.Endpoint
	Hash    protocol.Hash
	Options byte
	LowID   bool
}

// SX1 has no version byte. Its 28-byte entries need the handshake version
// to disambiguate the two IPv4 representations.
type Exchange struct {
	Opcode  byte
	Version byte
	File    protocol.Hash
	Count   int
	Entries []byte
}

func (x Exchange) Extended() bool { return x.Opcode == RequestSources2 || x.Opcode == AnswerSources2 }
func (x Exchange) Answer() bool   { return x.Opcode == AnswerSources || x.Opcode == AnswerSources2 }
func (x *Exchange) Get(src *bytes.Reader) error {
	if src.Len() > 1+16+2+MaxExchangeEntries*29 {
		return errExchange
	}
	raw := make([]byte, src.Len())
	if _, err := src.Read(raw); err != nil {
		return errExchange
	}
	if x.Extended() {
		if len(raw) < 1 || raw[0] == 0 {
			return errExchange
		}
		x.Version, raw = raw[0], raw[1:]
		if !x.Answer() {
			if len(raw) < 2 || binary.LittleEndian.Uint16(raw) != 0 {
				return errExchange
			}
			raw = raw[2:]
		}
	}
	if len(raw) < 16 {
		return errExchange
	}
	x.File, _ = protocol.HashFromBytes(raw[:16])
	raw = raw[16:]
	if !x.Answer() {
		if len(raw) != 0 {
			return errExchange
		}
		return nil
	}
	if len(raw) < 2 {
		return errExchange
	}
	x.Count = int(binary.LittleEndian.Uint16(raw))
	x.Entries = raw[2:]
	if x.Count > MaxExchangeEntries {
		return errExchange
	}
	return nil
}

func exchangeWidth(v byte) int {
	switch v {
	case 1:
		return 12
	case 2, 3:
		return 28
	case 4:
		return 29
	}
	return 0
}
func (x Exchange) Sources(negotiated byte) ([]Source, error) {
	v := negotiated
	if x.Extended() {
		if x.Version > negotiated {
			return nil, errExchange
		}
		v = x.Version
	}
	if !x.Answer() || exchangeWidth(v) == 0 || x.Count < 0 || x.Count > MaxExchangeEntries || len(x.Entries) != x.Count*exchangeWidth(v) {
		return nil, errExchange
	}
	entries := make([]Source, x.Count)
	r := bytes.NewReader(x.Entries)
	for i := range entries {
		e := &entries[i]
		e.Point, _ = protocol.ReadEndpoint(r)
		id := uint32(e.Point.IP())
		e.LowID = id < 1<<24
		if v >= 3 && !e.LowID {
			e.Point.SetIP(int32(bits.ReverseBytes32(id)))
		}
		e.Server, _ = protocol.ReadEndpoint(r)
		if v >= 2 {
			e.Hash, _ = protocol.ReadHash(r)
		}
		if v >= 4 {
			e.Options, _ = r.ReadByte()
		}
	}
	return entries, nil
}

func (x *Exchange) SetSources(entries []Source) error {
	if !x.Answer() || exchangeWidth(x.Version) == 0 || len(entries) > MaxExchangeEntries {
		return errExchange
	}
	var b bytes.Buffer
	for _, e := range entries {
		ep := e.Point
		if x.Version >= 3 && !e.LowID {
			ep.SetIP(int32(bits.ReverseBytes32(uint32(ep.IP()))))
		}
		protocol.WriteEndpoint(&b, ep)
		protocol.WriteEndpoint(&b, e.Server)
		if x.Version >= 2 {
			protocol.WriteHash(&b, e.Hash)
		}
		if x.Version >= 4 {
			b.WriteByte(e.Options)
		}
	}
	x.Count = len(entries)
	x.Entries = b.Bytes()
	return nil
}
func (x Exchange) Put(dst *bytes.Buffer) error {
	if x.Extended() {
		if exchangeWidth(x.Version) == 0 {
			return errExchange
		}
		dst.WriteByte(x.Version)
		if !x.Answer() {
			protocol.WriteUInt16(dst, 0)
		}
	}
	protocol.WriteHash(dst, x.File)
	if x.Answer() {
		if x.Count < 0 || x.Count > MaxExchangeEntries || exchangeWidth(x.Version) == 0 || len(x.Entries) != x.Count*exchangeWidth(x.Version) {
			return errExchange
		}
		protocol.WriteUInt16(dst, uint16(x.Count))
		dst.Write(x.Entries)
	}
	return nil
}
func (x Exchange) BytesCount() int {
	n := 16
	if x.Extended() {
		n++
		if !x.Answer() {
			n += 2
		}
	}
	if x.Answer() {
		n += 2 + len(x.Entries)
	}
	return n
}

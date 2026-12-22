package server

import (
	"bytes"
	"errors"

	"github.com/monkeyWie/goed2k/protocol"
)

type CallbackRequestIncoming struct {
	Point   protocol.Endpoint
	Options byte
	Hash    protocol.Hash
}

func (c *CallbackRequestIncoming) Get(src *bytes.Reader) error {
	ep, err := protocol.ReadEndpoint(src)
	if err != nil {
		return err
	}
	c.Point = ep
	if src.Len() == 0 {
		return nil
	}
	if src.Len() != 17 {
		return errors.New("invalid callback length")
	}
	c.Options, _ = src.ReadByte()
	c.Hash, err = protocol.ReadHash(src)
	return err
}

func (c CallbackRequestIncoming) Put(dst *bytes.Buffer) error {
	if err := protocol.WriteEndpoint(dst, c.Point); err != nil {
		return err
	}
	if c.BytesCount() == 6 {
		return nil
	}
	dst.WriteByte(c.Options)
	return protocol.WriteHash(dst, c.Hash)
}

func (c CallbackRequestIncoming) BytesCount() int {
	if c.Options != 0 || !c.Hash.IsZero() {
		return 23
	}
	return 6
}

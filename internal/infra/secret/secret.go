package secret

import (
	"crypto/rand"
	"encoding/hex"
	"math/big"
)

func Hex(size int) (string, error) {
	value := make([]byte, size)
	if _, err := rand.Read(value); err != nil {
		return "", err
	}
	return hex.EncodeToString(value), nil
}

// Clear the sign bit so the positive certificate serial fits in 20 DER bytes.
func Serial() (*big.Int, error) {
	value := make([]byte, 20)
	if _, err := rand.Read(value); err != nil {
		return nil, err
	}
	serial := new(big.Int).SetBytes(value)
	serial.Rsh(serial, 1)
	return serial, nil
}

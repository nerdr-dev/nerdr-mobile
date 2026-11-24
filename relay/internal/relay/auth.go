package relay

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// A connector signs each request with its Ed25519 key:
//
//	Authorization: Nerdr-Connector KEY.TIME.SIGNATURE
//
// KEY is its public key and SIGNATURE the signature, both in unpadded
// URL-safe base64; TIME is the Unix time in seconds. What is signed is
// SigningString. KEY is also the connector's name here: the relay keeps
// no secret of a connector's.

// maxSkew is how far a request's time may be from the relay's.
const maxSkew = 5 * time.Minute

// SigningString is what a connector signs of a request.
func SigningString(method, path string, unix int64, body []byte) []byte {
	sum := sha256.Sum256(body)
	return fmt.Appendf(nil, "%s\n%s\n%d\n%s", method, path, unix, hex.EncodeToString(sum[:]))
}

// Sign is the Authorization header of a request signed with key.
func Sign(key ed25519.PrivateKey, method, path string, unix int64, body []byte) string {
	enc := base64.RawURLEncoding
	return fmt.Sprintf("Nerdr-Connector %s.%d.%s", enc.EncodeToString(key.Public().(ed25519.PublicKey)),
		unix, enc.EncodeToString(ed25519.Sign(key, SigningString(method, path, unix, body))))
}

// verify is the connector that signed a request, from its Authorization
// header.
func verify(header, method, path string, body []byte, now time.Time) (string, error) {
	bad := refuse(http.StatusUnauthorized, "the request is not signed by a connector")
	rest, ok := strings.CutPrefix(header, "Nerdr-Connector ")
	parts := strings.Split(rest, ".")
	if !ok || len(parts) != 3 {
		return "", bad
	}
	enc := base64.RawURLEncoding
	key, err1 := enc.DecodeString(parts[0])
	unix, err2 := strconv.ParseInt(parts[1], 10, 64)
	sig, err3 := enc.DecodeString(parts[2])
	if err1 != nil || err2 != nil || err3 != nil || len(key) != ed25519.PublicKeySize {
		return "", bad
	}
	if d := now.Sub(time.Unix(unix, 0)); d > maxSkew || d < -maxSkew {
		return "", refuse(http.StatusUnauthorized, "the request's time is too far from the relay's; check the clock")
	}
	if !ed25519.Verify(key, SigningString(method, path, unix, body), sig) {
		return "", bad
	}
	// As the key is encoded anew: base64 takes several spellings of one
	// key, which would be several connectors.
	return enc.EncodeToString(key), nil
}

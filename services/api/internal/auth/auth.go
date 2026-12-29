package auth

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/SamNet-dev/wg-orchestrator/services/api/internal/config"
	"golang.org/x/crypto/argon2"
	"golang.org/x/crypto/curve25519"
)

// GenerateWireGuardKeys generates a Curve25519 key pair for WireGuard
func GenerateWireGuardKeys() (privateKey, publicKey string, err error) {
	var priv [32]byte
	if _, err := rand.Read(priv[:]); err != nil {
		return "", "", err
	}

	// Clamp the private key (to ensure it's a valid Curve25519 private key)
	priv[0] &= 248
	priv[31] &= 127
	priv[31] |= 64

	var pub [32]byte
	curve25519.ScalarBaseMult(&pub, &priv)

	privateKey = base64.StdEncoding.EncodeToString(priv[:])
	publicKey = base64.StdEncoding.EncodeToString(pub[:])
	return privateKey, publicKey, nil
}

// GetPublicKeyFromPrivate derives the WireGuard public key from a base64 encoded private key
func GetPublicKeyFromPrivate(privateKeyB64 string) (string, error) {
	priv, err := base64.StdEncoding.DecodeString(privateKeyB64)
	if err != nil {
		return "", err
	}
	if len(priv) != 32 {
		return "", errors.New("invalid private key length")
	}

	var pub [32]byte
	var privBytes [32]byte
	copy(privBytes[:], priv)
	curve25519.ScalarBaseMult(&pub, &privBytes)

	return base64.StdEncoding.EncodeToString(pub[:]), nil
}

// Argon2id default parameters (OWASP recommended)
// Can be overridden via env vars: ARGON2_TIME, ARGON2_MEMORY, ARGON2_THREADS
var (
	argon2TimeCost = getEnvIntOrDefault("ARGON2_TIME", 3)
	argon2Memory   = uint32(getEnvIntOrDefault("ARGON2_MEMORY", 64*1024))
	argon2Threads  = uint8(getEnvIntOrDefault("ARGON2_THREADS", 2))
	keyLen         = uint32(32)
	saltLen        = 16
)

func getEnvIntOrDefault(key string, defaultVal int) int {
	if v := os.Getenv(key); v != "" {
		var i int
		if _, err := fmt.Sscanf(v, "%d", &i); err == nil && i > 0 {
			return i
		}
	}
	return defaultVal
}

// dummyHash is checked when the user does not exist, so the answer takes as long
// as for a real user. Built on first use: the -encrypt/-decrypt tools do not need it.
var dummyHash = sync.OnceValue(func() string {
	salt := make([]byte, saltLen)
	return encodeHash(salt, make([]byte, keyLen))
})

// ErrBusy means too many password checks are already waiting
var ErrBusy = errors.New("too many password checks in progress")

// One hash needs 64 MB, so only a few run at once and the queue is short.
// Without this a burst of logins could use up the server's memory.
const (
	maxParallelHashes = 2
	maxWaitingHashes  = 40
)

var (
	hashSlots   = make(chan struct{}, maxParallelHashes)
	hashWaiting atomic.Int32
)

func argon2Key(password string, salt []byte, time, mem uint32, threads uint8) ([]byte, error) {
	defer hashWaiting.Add(-1)
	if hashWaiting.Add(1) > maxWaitingHashes+maxParallelHashes {
		return nil, ErrBusy
	}
	hashSlots <- struct{}{}
	defer func() { <-hashSlots }()
	return argon2.IDKey([]byte(password), salt, time, mem, threads, keyLen), nil
}

func VerifyPassword(encodedHash, password string) (bool, error) {
	// Format: $argon2id$v=19$m=65536,t=3,p=2$salt$hash
	parts := strings.Split(encodedHash, "$")
	if len(parts) != 6 {
		return false, errors.New("invalid hash format")
	}

	if parts[1] != "argon2id" {
		return false, errors.New("unsupported variant")
	}

	var mem, time, thr int
	_, err := fmt.Sscanf(parts[3], "m=%d,t=%d,p=%d", &mem, &time, &thr)
	if err != nil {
		return false, err
	}

	salt, err := base64.RawStdEncoding.DecodeString(parts[4])
	if err != nil {
		return false, err
	}

	decodedHash, err := base64.RawStdEncoding.DecodeString(parts[5])
	if err != nil {
		return false, err
	}

	newHash, err := argon2Key(password, salt, uint32(time), uint32(mem), uint8(thr))
	if err != nil {
		return false, err
	}

	if subtle.ConstantTimeCompare(decodedHash, newHash) == 1 {
		return true, nil
	}
	return false, nil
}

// VerifyPasswordConstantTime always runs Argon2id verification to prevent timing attacks.
// Call this even when user doesn't exist to prevent username enumeration.
func VerifyPasswordConstantTime(encodedHash, password string, userExists bool) (bool, error) {
	if !userExists {
		// The result is always false, but ErrBusy must look the same as for a real user
		_, err := VerifyPassword(dummyHash(), password)
		return false, err
	}
	return VerifyPassword(encodedHash, password)
}

// CheckPassword is an alias for VerifyPassword for API compatibility
func CheckPassword(encodedHash, password string) (bool, error) {
	return VerifyPassword(encodedHash, password)
}

func HashPassword(password string) (string, error) {
	salt := make([]byte, saltLen)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}

	hash, err := argon2Key(password, salt, uint32(argon2TimeCost), argon2Memory, argon2Threads)
	if err != nil {
		return "", err
	}
	return encodeHash(salt, hash), nil
}

func encodeHash(salt, hash []byte) string {
	b64Salt := base64.RawStdEncoding.EncodeToString(salt)
	b64Hash := base64.RawStdEncoding.EncodeToString(hash)

	return fmt.Sprintf("$argon2id$v=19$m=%d,t=%d,p=%d$%s$%s", argon2Memory, argon2TimeCost, argon2Threads, b64Salt, b64Hash)
}

// MaxSessionsPerUser limits concurrent sessions to prevent credential stuffing
const MaxSessionsPerUser = 5

// SessionTokenBytes is the entropy for session tokens (384 bits = quantum resistant)
const SessionTokenBytes = 48

// SessionLifetime is how long a login lasts
const SessionLifetime = 12 * time.Hour

func CreateSession(db *sql.DB, userID int) (string, error) {
	tokenBytes := make([]byte, SessionTokenBytes)
	if _, err := rand.Read(tokenBytes); err != nil {
		return "", err
	}
	token := base64.URLEncoding.EncodeToString(tokenBytes)

	tx, err := db.Begin()
	if err != nil {
		return "", err
	}
	defer tx.Rollback()

	now := time.Now().UTC()
	if _, err := tx.Exec("INSERT INTO sessions (token_hash, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)",
		HashToken(token), userID, now.Format(time.DateTime), now.Add(SessionLifetime).Format(time.DateTime)); err != nil {
		return "", err
	}
	// Drop the oldest sessions over the limit
	if _, err := tx.Exec(`DELETE FROM sessions WHERE user_id = ? AND id NOT IN (
		SELECT id FROM sessions WHERE user_id = ? ORDER BY id DESC LIMIT ?)`, userID, userID, MaxSessionsPerUser); err != nil {
		return "", err
	}
	return token, tx.Commit()
}

func HashToken(token string) string {
	hash := sha256.Sum256([]byte(token))
	return hex.EncodeToString(hash[:])
}

// Encrypt encrypts data using AES-256-GCM and the master key.
func Encrypt(plaintext string) (string, error) {
	key, err := GetMasterKey()
	if err != nil {
		return "", err
	}

	block, err := aes.NewCipher(key)
	if err != nil {
		return "", err
	}

	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}

	nonce := make([]byte, gcm.NonceSize())
	if _, err := io.ReadFull(rand.Reader, nonce); err != nil {
		return "", err
	}

	ciphertext := gcm.Seal(nonce, nonce, []byte(plaintext), nil)
	return base64.StdEncoding.EncodeToString(ciphertext), nil
}

// Decrypt decrypts data using AES-256-GCM and the master key.
func Decrypt(encoded string) (string, error) {
	key, err := readMasterKey() // never creates one: a new key cannot decrypt anything
	if err != nil {
		return "", err
	}

	data, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return "", err
	}

	block, err := aes.NewCipher(key)
	if err != nil {
		return "", err
	}

	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return "", err
	}

	nonceSize := gcm.NonceSize()
	if len(data) < nonceSize {
		return "", errors.New("ciphertext too short")
	}

	nonce, ciphertext := data[:nonceSize], data[nonceSize:]
	plaintext, err := gcm.Open(nil, nonce, ciphertext, nil)
	if err != nil {
		return "", err
	}

	return string(plaintext), nil
}

// readMasterKey returns an error for a missing, unreadable or wrong-size key
func readMasterKey() ([]byte, error) {
	path := config.Get().MasterKeyPath
	key, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("failed to read master key: %w", err)
	}
	if len(key) != 32 {
		return nil, fmt.Errorf("master key %s has %d bytes, expected 32: restore it from a backup", path, len(key))
	}
	return key, nil
}

// GetMasterKey loads the master key and creates it only if the file does not exist.
// An existing file is never replaced: that would make all stored peer keys unreadable.
func GetMasterKey() ([]byte, error) {
	key, err := readMasterKey()
	if !errors.Is(err, os.ErrNotExist) {
		return key, err
	}

	path := config.Get().MasterKeyPath
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return nil, fmt.Errorf("failed to create key directory: %w", err)
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".master.key.*") // mode 0600
	if err != nil {
		return nil, fmt.Errorf("failed to create master key: %w", err)
	}
	defer os.Remove(tmp.Name())
	defer tmp.Close()

	key = make([]byte, 32)
	if _, err := rand.Read(key); err != nil {
		return nil, fmt.Errorf("failed to generate key: %w", err)
	}
	if _, err := tmp.Write(key); err != nil {
		return nil, fmt.Errorf("failed to write master key: %w", err)
	}
	if err := tmp.Sync(); err != nil {
		return nil, fmt.Errorf("failed to write master key: %w", err)
	}

	// Link fails if another process was faster; then its key is the one to use
	if err := os.Link(tmp.Name(), path); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, fmt.Errorf("failed to save master key: %w", err)
	}
	return readMasterKey()
}

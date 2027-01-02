// SPDX-License-Identifier: BSD-3-Clause
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net"
	"os"
	"time"
)

// These files belong in a private per-user directory, never the web root.
// Keep the server key on the card host. Only pairing.txt goes to the phone.
type identity struct {
	Certificate, Key []byte
	Token, Service   string
}

func writeNew(name string, data []byte) error {
	f, err := os.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	_, err = f.Write(data)
	cerr := f.Close()
	if err != nil {
		return err
	}
	return cerr
}

func initialize(ip net.IP, service string) error {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return err
	}
	now := time.Now()
	config := &x509.Certificate{
		SerialNumber: serial, Subject: pkix.Name{CommonName: "Time Card Studio"},
		IPAddresses: []net.IP{ip}, NotBefore: now.Add(-5 * time.Minute), NotAfter: now.Add(180 * 24 * time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
	}
	cert, err := x509.CreateCertificate(rand.Reader, config, config, &key.PublicKey, key)
	if err != nil {
		return err
	}
	private, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return err
	}
	token := make([]byte, 32)
	if _, err := rand.Read(token); err != nil {
		return err
	}
	id := identity{cert, private, base64.RawURLEncoding.EncodeToString(token), service}
	data, err := json.Marshal(id)
	if err != nil {
		return err
	}
	if err = writeNew("identity.json", data); err != nil {
		return err
	}
	pairing := fmt.Sprintf("https://%s:9462/v1/snapshot#%x.%s\n", ip, sha256.Sum256(cert), id.Token)
	return writeNew("pairing.txt", []byte(pairing))
}

func credentials(ip net.IP, service string) (tls.Certificate, string, error) {
	var cert tls.Certificate
	data, err := os.ReadFile("identity.json")
	if err != nil {
		return cert, "", err
	}
	var id identity
	if json.Unmarshal(data, &id) != nil || len(id.Token) != 43 || id.Service != service {
		return cert, "", errors.New("invalid identity or different card")
	}
	leaf, err := x509.ParseCertificate(id.Certificate)
	if err != nil || leaf.VerifyHostname(ip.String()) != nil || time.Now().After(leaf.NotAfter) || time.Now().Before(leaf.NotBefore) {
		return cert, "", errors.New("check the bind address and certificate dates")
	}
	key, err := x509.ParsePKCS8PrivateKey(id.Key)
	if err != nil {
		return cert, "", err
	}
	return tls.Certificate{Certificate: [][]byte{id.Certificate}, PrivateKey: key, Leaf: leaf}, id.Token, nil
}

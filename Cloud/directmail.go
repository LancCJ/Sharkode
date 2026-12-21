package main

import (
	"crypto/tls"
	"errors"
	"net"
	"net/smtp"
	"os"
	"strconv"
	"strings"
	"time"

	bolt "go.etcd.io/bbolt"
)

const dmHost = "smtpdm.aliyun.com"
const dmSender = "no-reply@notify.legacy.example.invalid"
const dmReply = "hello@legacy.example.invalid"

func directMailSelected() bool { return os.Getenv("SHARKODE_OTP_TRANSPORT") == "aliyun" }
func dmSettings() (string, int, error) {
	setting := os.Getenv("SHARKODE_OTP_MONTHLY_LIMIT")
	limit, e := strconv.Atoi(setting)
	if setting == "unlimited" {
		limit = 0
	} else if e != nil || limit <= 0 {
		return "", 0, errors.New("missing DirectMail quota")
	}
	raw, e := os.ReadFile(os.Getenv("SHARKODE_OTP_PASSWORD_FILE"))
	if e != nil || strings.TrimSpace(string(raw)) == "" {
		return "", 0, errors.New("missing DirectMail credential")
	}
	return strings.TrimSpace(string(raw)), limit, nil
}
func (g *gateway) codeMailReady() bool {
	if !directMailSelected() {
		return g.mailReady()
	}
	_, _, e := dmSettings()
	return e == nil
}

// Count attempts before delivery. A lost SMTP reply must never allow the same budget to be spent twice.
func (g *gateway) reserveCodeMail(now time.Time, limit int) error {
	key := "directmail/otp/" + now.In(time.FixedZone("CST", 8*3600)).Format("2006-01")
	return g.biz.db.Update(func(tx *bolt.Tx) error {
		var n int
		if err := load(tx, "counts", key, &n); err != nil {
			return err
		}
		if n >= limit {
			return errors.New("DirectMail monthly limit reached")
		}
		return save(tx, "counts", key, n+1)
	})
}
func (g *gateway) sendDirectCode(m letter) error {
	if m.Code == "" || m.Unsubscribe != "" || normalizedEmail(m.To) == "" {
		return errors.New("invalid transactional letter")
	}
	return g.sendTransactionalMail(m)
}
func (g *gateway) sendTransactionalMail(m letter) error {
	if m.Unsubscribe != "" || normalizedEmail(m.To) == "" || (m.Code == "" && !strings.HasPrefix(m.URL, configuredPublicURL()+"/v1/newsletter/confirm?")) {
		return errors.New("invalid transactional letter")
	}
	pass, limit, err := dmSettings()
	if err != nil {
		return err
	}
	data, err := m.messageFrom(envOr("SHARKODE_OTP_SENDER", dmSender), envOr("SHARKODE_OTP_REPLY_TO", dmReply), publicURLHost())
	if err != nil {
		return err
	}
	conn, err := tls.DialWithDialer(&net.Dialer{Timeout: 5 * time.Second}, "tcp", dmHost+":465", &tls.Config{ServerName: dmHost, MinVersion: tls.VersionTLS12})
	if err != nil {
		return err
	}
	defer conn.Close()
	if err = conn.SetDeadline(time.Now().Add(10 * time.Second)); err != nil {
		return err
	}
	c, err := smtp.NewClient(conn, dmHost)
	if err != nil {
		return err
	}
	defer c.Close()
	sender := envOr("SHARKODE_OTP_SENDER", dmSender)
	if err = c.Auth(smtp.PlainAuth("", sender, pass, dmHost)); err != nil {
		return err
	}
	if limit > 0 {
		if err = g.reserveCodeMail(time.Now(), limit); err != nil {
			return err
		}
	}
	if err = c.Mail(sender); err != nil {
		return err
	}
	if err = c.Rcpt(m.To); err != nil {
		return err
	}
	w, err := c.Data()
	if err != nil {
		return err
	}
	if _, err = w.Write(data); err != nil {
		return err
	}
	return w.Close()
}

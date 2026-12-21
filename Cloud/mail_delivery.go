package main

import (
	"bytes"
	"crypto/rand"
	_ "embed"
	"encoding/base64"
	"fmt"
	"html/template"
	"mime"
	"mime/multipart"
	"net"
	"net/smtp"
	"net/textproto"
	"os"
	"strings"
	"time"
)

//go:embed mail_template.html
var mailHTML string
var messageTemplate = template.Must(template.New("mail").Parse(mailHTML))

type letter struct{ To, Lang, Title, Body, Code, URL, Action, Foot, Unsubscribe, Leave string }

func (m letter) message() ([]byte, error) {
	siteHost := publicURLHost()
	defaultFrom := "no-reply@gateway.example.invalid"
	defaultReply := "hello@gateway.example.invalid"
	if os.Getenv("SHARKODE_PUBLIC_URL") != "" {
		defaultFrom = "no-reply@" + siteHost
		defaultReply = "hello@" + siteHost
	}
	return m.messageFrom(envOr("SHARKODE_MAIL_FROM", defaultFrom), envOr("SHARKODE_MAIL_REPLY_TO", defaultReply), siteHost)
}

func (m letter) messageFrom(sender, reply, site string) ([]byte, error) {
	var out bytes.Buffer
	html, err := m.render(site)
	if err != nil {
		return nil, err
	}
	parts := multipart.NewWriter(&out)
	fmt.Fprintf(&out, "From: Sharkode <%s>\r\nTo: %s\r\nReply-To: %s\r\nDate: %s\r\nMessage-ID: <%s@%s>\r\n", sender, m.To, reply, time.Now().Format(time.RFC1123Z), rand.Text(), strings.SplitN(sender, "@", 2)[1])
	fmt.Fprintf(&out, "Subject: %s\r\nMIME-Version: 1.0\r\n", mime.BEncoding.Encode("UTF-8", m.Title))
	if m.Unsubscribe != "" {
		fmt.Fprintf(&out, "List-Unsubscribe: <%s>\r\nList-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n", m.Unsubscribe)
	}
	fmt.Fprintf(&out, "Content-Type: multipart/alternative; boundary=%q\r\n\r\n", parts.Boundary())
	plain := strings.Join([]string{"Sharkode", m.Title, m.Body, m.Code, m.URL, m.Foot, m.Unsubscribe}, "\n\n")
	for index, content := range []string{plain, html.String()} {
		kind := []string{"text/plain", "text/html"}[index]
		part, err := parts.CreatePart(textproto.MIMEHeader{"Content-Type": {kind + "; charset=utf-8"}, "Content-Transfer-Encoding": {"base64"}})
		if err != nil {
			return nil, err
		}
		encoded := base64.StdEncoding.EncodeToString([]byte(content))
		for len(encoded) > 76 {
			fmt.Fprint(part, encoded[:76]+"\r\n")
			encoded = encoded[76:]
		}
		fmt.Fprint(part, encoded+"\r\n")
	}
	err = parts.Close()
	return out.Bytes(), err
}

// Postfix on the same host handles DKIM, retry and direct delivery to destination mail servers.
func submitLetter(m letter) error {
	data, err := m.message()
	if err != nil {
		return err
	}
	conn, err := net.DialTimeout("tcp", "127.0.0.1:25", 3*time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(7 * time.Second))
	c, err := smtp.NewClient(conn, "localhost")
	if err != nil {
		return err
	}
	defer c.Close()
	defaultBounce := "bounces@gateway.example.invalid"
	if os.Getenv("SHARKODE_PUBLIC_URL") != "" {
		defaultBounce = "bounces@" + publicURLHost()
	}
	if err = c.Mail(envOr("SHARKODE_MAIL_BOUNCE_FROM", defaultBounce)); err != nil {
		return err
	}
	if err = c.Rcpt(m.To); err != nil {
		return err
	}
	msg, err := c.Data()
	if err != nil {
		return err
	}
	if _, err = msg.Write(data); err != nil {
		return err
	}
	return msg.Close()
}

func (g *gateway) mailReady() bool { return g.mailer != nil || os.Getenv("SHARKODE_MAIL_READY") == "1" }
func (g *gateway) deliver(m letter) error {
	if g.mailer != nil {
		return g.mailer(m)
	}
	if m.Code != "" && directMailSelected() {
		return g.sendDirectCode(m)
	}
	return submitLetter(m)
}

func bilingual(lang, zh, en string) string {
	if mailLang(lang) == "en" {
		return en
	}
	return zh
}

package main

import (
	"crypto/hmac"
	"encoding/json"
	"html/template"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"

	bolt "go.etcd.io/bbolt"
)

var validCampaign = regexp.MustCompile(`^(dy|red|x)-0[1-4]$`)

type subscriber struct {
	Email, Lang, State, Nonce, Source       string
	Requested, Confirmed, Submitted, Failed int64
}
type queuedLetter struct {
	Subscriber, Nonce, Campaign string
	Next                        int64
	Attempts                    int
}
type campaign struct {
	Title, Body               string
	Created                   int64
	Queued, Submitted, Failed int
}

func (g *gateway) subscriptionLink(id string, s subscriber, op string) string {
	token := encode.EncodeToString(g.mailMAC("newsletter/"+op, id+"/"+s.Nonce))
	return configuredPublicURL() + "/v1/newsletter/" + op + "?id=" + url.QueryEscape(id) + "&token=" + token
}

func (g *gateway) newsletter(w http.ResponseWriter, r *http.Request) {
	op := r.PathValue("op")
	if op == "subscribe" {
		var form struct{ Email, Language, Campaign string }
		if !g.publicBudget(r, "subscribe", 12, time.Hour) {
			w.WriteHeader(429)
			return
		}
		if json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&form) != nil {
			w.WriteHeader(400)
			return
		}
		email := normalizedEmail(form.Email)
		if email == "" {
			w.WriteHeader(400)
			return
		}
		id := encode.EncodeToString(g.mailMAC("subscriber", email))
		err := g.biz.db.Update(func(tx *bolt.Tx) error {
			var old subscriber
			if err := load(tx, "subscribers", id, &old); err != nil {
				return err
			}
			now := time.Now().Unix()
			if old.State == "active" || now-old.Requested < 86400 {
				return nil
			}
			s := subscriber{Email: email, Lang: mailLang(form.Language), State: "pending", Nonce: encode.EncodeToString(random(24)), Requested: now}
			s.Source = old.Source
			if old.Email == "" && validCampaign.MatchString(form.Campaign) {
				s.Source = form.Campaign
			}
			if err := save(tx, "subscribers", id, s); err != nil {
				return err
			}
			return save(tx, "mail-outbox", "confirm/"+id, queuedLetter{Subscriber: id, Nonce: s.Nonce})
		})
		if err != nil {
			w.WriteHeader(500)
			return
		}
		respond(w, map[string]bool{"deliveryReady": g.codeMailReady()})
		return
	}
	if op != "confirm" && op != "unsubscribe" {
		w.WriteHeader(404)
		return
	}
	id, token := r.URL.Query().Get("id"), r.URL.Query().Get("token")
	if len(id) != 43 || len(token) != 43 {
		w.WriteHeader(400)
		return
	}
	changed := false
	err := g.biz.db.Update(func(tx *bolt.Tx) error {
		var s subscriber
		if err := load(tx, "subscribers", id, &s); err != nil {
			return err
		}
		if s.Email == "" {
			if op == "unsubscribe" {
				changed = true
			}
			return nil
		}
		expected := encode.EncodeToString(g.mailMAC("newsletter/"+op, id+"/"+s.Nonce))
		if !hmac.Equal([]byte(token), []byte(expected)) {
			return nil
		}
		if op == "unsubscribe" {
			changed = true
			if err := bucket(tx, "mail-outbox").Delete([]byte("confirm/" + id)); err != nil {
				return err
			}
			return bucket(tx, "subscribers").Delete([]byte(id))
		}
		if s.State == "active" {
			changed = true
			return nil
		}
		if time.Now().Unix()-s.Requested > 30*86400 {
			return nil
		}
		s.State = "active"
		s.Confirmed = time.Now().Unix()
		changed = true
		return save(tx, "subscribers", id, s)
	})
	if err != nil {
		w.WriteHeader(500)
		return
	}
	if !changed {
		http.Error(w, "Link expired / 链接已失效", 410)
		return
	}
	text := "订阅已确认 · Subscription confirmed"
	if op == "unsubscribe" {
		text = "已退订 · Unsubscribed"
	}
	writeMailPage(w, text, false)
}

// GET is inert so mailbox link previews cannot confirm a subscription or unsubscribe anyone.
func (g *gateway) newsletterPage(w http.ResponseWriter, r *http.Request) {
	op := r.PathValue("op")
	if op != "confirm" && op != "unsubscribe" {
		w.WriteHeader(404)
		return
	}
	text := "确认订阅 · Confirm subscription"
	if op == "unsubscribe" {
		text = "取消订阅 · Unsubscribe"
	}
	writeMailPage(w, text, true)
}

var actionPage = template.Must(template.New("action").Parse(`<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Sharkode</title><style>body{background:#f8f7f2;color:#222;font:16px system-ui;max-width:440px;margin:20vh auto;padding:24px}strong{font:italic bold 32px Georgia}h1{font-size:22px;margin:32px 0}button,a{font:inherit;color:white;background:#20231f;padding:12px 22px;border:0;border-radius:30px;text-decoration:none}</style><strong>Sharkode</strong>{{if .Form}}<form method="post"><p><button>{{.Text}}</button></p></form>{{else}}<h1>{{.Text}}</h1><a href="{{.Site}}">{{.Site}}</a>{{end}}</html>`))

func writeMailPage(w http.ResponseWriter, text string, form bool) {
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'")
	actionPage.Execute(w, struct {
		Text string
		Form bool
		Site string
	}{text, form, configuredPublicURL()})
}

func (g *gateway) mailAdmin(w http.ResponseWriter, r *http.Request) {
	if r.Method == "GET" {
		var active, pending, waiting int
		sources := map[string]int{}
		rows := []map[string]any{}
		cursor := r.URL.Query().Get("after")
		next := ""
		last := ""
		err := g.biz.db.View(func(tx *bolt.Tx) error {
			waiting = bucket(tx, "mail-outbox").Stats().KeyN
			return bucket(tx, "subscribers").ForEach(func(k, v []byte) error {
				var s subscriber
				if err := json.Unmarshal(v, &s); err != nil {
					return err
				}
				if string(k) > cursor {
					if len(rows) < 50 {
						delivery := "待确认"
						switch {
						case s.State == "active":
							delivery = "已确认"
						case s.Submitted > 0:
							delivery = "确认邮件已提交"
						case s.Failed > 0:
							delivery = "投递失败"
						case bucket(tx, "mail-outbox").Get([]byte("confirm/"+string(k))) != nil:
							delivery = "等待投递"
						}
						rows = append(rows, map[string]any{"email": s.Email, "state": delivery, "requested": s.Requested, "submitted": s.Submitted})
						last = string(k)
					} else {
						next = last
					}
				}
				if s.State == "active" {
					active++
					source := s.Source
					if source == "" {
						source = "未标记"
					}
					sources[source]++
				} else {
					pending++
				}
				return nil
			})
		})
		if err != nil {
			w.WriteHeader(500)
			return
		}
		respond(w, map[string]any{"rows": rows, "next": next, "confirmReady": g.codeMailReady(), "sources": sources, "active": active, "pending": pending, "waiting": waiting, "ready": g.mailReady()})
		return
	}
	var b struct{ ID, Title, Body string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 16000)).Decode(&b) != nil || !deviceOK.MatchString(b.ID) || strings.TrimSpace(b.Title) == "" || len(b.Title) > 240 || strings.TrimSpace(b.Body) == "" || len(b.Body) > 12000 || strings.ContainsAny(b.Title, "\r\n") {
		w.WriteHeader(400)
		return
	}
	if !g.mailReady() {
		http.Error(w, "邮件投递通道尚未启用", 503)
		return
	}
	var c campaign
	err := g.biz.db.Update(func(tx *bolt.Tx) error {
		if err := load(tx, "mail-campaigns", b.ID, &c); err != nil {
			return err
		}
		if c.Created != 0 {
			return nil
		}
		c = campaign{Title: b.Title, Body: b.Body, Created: time.Now().Unix()}
		err := bucket(tx, "subscribers").ForEach(func(k, v []byte) error {
			var s subscriber
			if err := json.Unmarshal(v, &s); err != nil {
				return err
			}
			if s.State != "active" {
				return nil
			}
			c.Queued++
			return save(tx, "mail-outbox", b.ID+"/"+string(k), queuedLetter{Subscriber: string(k), Nonce: s.Nonce, Campaign: b.ID})
		})
		if err != nil {
			return err
		}
		if err := save(tx, "mail-campaigns", b.ID, c); err != nil {
			return err
		}
		return writeAudit(tx, who(r).Name, "通讯加入发送队列", b.ID)
	})
	if err != nil {
		w.WriteHeader(500)
		return
	}
	respond(w, map[string]int{"queued": c.Queued})
}

func (g *gateway) dispatchLetter() error {
	if !g.mailReady() && !g.codeMailReady() {
		return nil
	}
	var key string
	var job queuedLetter
	var recipient subscriber
	var batch campaign
	now := time.Now().Unix()
	err := g.biz.db.View(func(tx *bolt.Tx) error {
		cursor := bucket(tx, "mail-outbox").Cursor()
		for k, v := cursor.First(); k != nil; k, v = cursor.Next() {
			if err := json.Unmarshal(v, &job); err != nil {
				return err
			}
			if job.Next > now || (job.Campaign != "" && !g.mailReady()) {
				continue
			}
			key = string(k)
			if err := load(tx, "subscribers", job.Subscriber, &recipient); err != nil {
				return err
			}
			if job.Campaign != "" {
				return load(tx, "mail-campaigns", job.Campaign, &batch)
			}
			break
		}
		return nil
	})
	if err != nil || key == "" {
		return err
	}
	send := recipient.Email != "" && recipient.Nonce == job.Nonce
	m := letter{To: recipient.Email, Lang: recipient.Lang}
	if job.Campaign == "" {
		send = send && recipient.State == "pending" && now-recipient.Requested < 30*86400
		m.Title = bilingual(m.Lang, "确认订阅 Sharkode", "Confirm your Sharkode subscription")
		m.Body = bilingual(m.Lang, "确认后，你会收到版本更新、上架通知和优惠活动。", "Confirm to receive release news, launch announcements and offers.")
		m.Foot = bilingual(m.Lang, "如果你没有申请订阅，忽略这封邮件即可。", "If you didn’t request this, simply ignore this message.")
		m.Action = bilingual(m.Lang, "确认订阅", "Confirm subscription")
		m.URL = g.subscriptionLink(job.Subscriber, recipient, "confirm")
	} else {
		send = send && recipient.State == "active" && batch.Created > 0
		m.Title = batch.Title
		m.Body = batch.Body
		m.Leave = bilingual(m.Lang, "退订", "Unsubscribe")
		m.Unsubscribe = g.subscriptionLink(job.Subscriber, recipient, "unsubscribe")
	}
	var failure error
	if send {
		if job.Campaign == "" && g.mailer == nil && directMailSelected() {
			failure = g.sendTransactionalMail(m)
		} else {
			failure = g.deliver(m)
		}
	}
	return g.biz.db.Update(func(tx *bolt.Tx) error {
		var current queuedLetter
		if err := load(tx, "mail-outbox", key, &current); err != nil {
			return err
		}
		if current.Nonce != job.Nonce {
			return nil
		}
		if failure != nil && job.Attempts < 8 {
			job.Attempts++
			job.Next = now + int64(15<<job.Attempts)
			return save(tx, "mail-outbox", key, job)
		}
		if job.Campaign == "" && send {
			var latest subscriber
			if err := load(tx, "subscribers", job.Subscriber, &latest); err != nil {
				return err
			}
			if latest.Nonce == job.Nonce {
				if failure == nil {
					latest.Submitted = now
				} else {
					latest.Failed = now
				}
				if err := save(tx, "subscribers", job.Subscriber, latest); err != nil {
					return err
				}
			}
		}
		if job.Campaign != "" && send {
			if err := load(tx, "mail-campaigns", job.Campaign, &batch); err != nil {
				return err
			}
			if failure != nil {
				batch.Failed++
			} else {
				batch.Submitted++
			}
			if err := save(tx, "mail-campaigns", job.Campaign, batch); err != nil {
				return err
			}
		}
		return bucket(tx, "mail-outbox").Delete([]byte(key))
	})
}
func (g *gateway) expireMail() error {
	now := time.Now().Unix()
	return g.biz.db.Update(func(tx *bolt.Tx) error {
		for _, table := range []string{"email-proofs", "subscribers"} {
			var expired [][]byte
			err := bucket(tx, table).ForEach(func(k, v []byte) error {
				remove := false
				if table == "email-proofs" {
					var x emailProof
					if err := json.Unmarshal(v, &x); err != nil {
						return err
					}
					remove = x.Until < now
				} else {
					var x subscriber
					if err := json.Unmarshal(v, &x); err != nil {
						return err
					}
					remove = x.State == "pending" && now-x.Requested > 30*86400
				}
				if remove {
					expired = append(expired, append([]byte(nil), k...))
				}
				return nil
			})
			if err != nil {
				return err
			}
			for _, k := range expired {
				if err := bucket(tx, table).Delete(k); err != nil {
					return err
				}
				if table == "subscribers" {
					if err := bucket(tx, "mail-outbox").Delete([]byte("confirm/" + string(k))); err != nil {
						return err
					}
				}
			}
		}
		return nil
	})
}

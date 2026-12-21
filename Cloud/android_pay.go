package main

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"time"

	"github.com/smartwalle/alipay/v3"
	bolt "go.etcd.io/bbolt"
)

const payTable = "android-purchases"

type androidMerchant struct {
	app, seller string
	client      *alipay.Client
}

func loadMerchant() (*androidMerchant, error) {
	if os.Getenv("SHARKODE_ALIPAY_LIVE") != "1" {
		return nil, nil
	}
	m := &androidMerchant{app: os.Getenv("SHARKODE_ALIPAY_APP"), seller: os.Getenv("SHARKODE_ALIPAY_SELLER")}
	priv, e := os.ReadFile(os.Getenv("SHARKODE_ALIPAY_KEY_FILE"))
	pub, pe := os.ReadFile(os.Getenv("SHARKODE_ALIPAY_PLATFORM_FILE"))
	bad := errors.New("invalid Android merchant configuration")
	if e != nil || pe != nil || len(m.app) != 16 || len(m.seller) != 16 {
		return nil, bad
	}
	m.client, e = alipay.New(m.app, string(priv), true)
	if e != nil || m.client.LoadAliPayPublicKey(string(pub)) != nil {
		return nil, bad
	}
	return m, nil
}

type appOrder struct {
	ID, Token, SKU, Amount, Trade, State string
	Expires, PaidAt                      int64
}

func pendingAndroid(t *bolt.Tx, token string) (o appOrder, e error) {
	id := bucket(t, payTable).Get([]byte("pending/" + token))
	if id != nil {
		e = load(t, payTable, string(id), &o)
	}
	return
}
func activeAndroid(t *bolt.Tx, token string) bool {
	o, e := pendingAndroid(t, token)
	return e != nil || o.State == "pending" && o.Expires > time.Now().Unix()
}
func (b *business) androidReserve(u, sku string) (o appOrder, e error) {
	e = b.db.Update(func(t *bolt.Tx) error {
		c, err := person(t, u)
		if err != nil {
			return err
		}
		id, err := lifetimeChoice(t, u, c)
		if err != nil {
			return err
		}
		if c.NowHold > time.Now().Unix() || !lifetimeProduct(sku) || sku != id {
			return errDenied
		}
		var apple lifetimeOrder
		if err = load(t, "lifetime-orders", u, &apple); err != nil {
			return err
		}
		if apple.SKU != "" && !apple.Settled && time.Since(time.UnixMilli(apple.Reserved)) < 15*time.Minute {
			return errDenied
		}
		o, err = pendingAndroid(t, c.Token)
		if err != nil {
			return err
		}
		if o.State == "pending" && o.Expires > time.Now().Unix() {
			if o.SKU != sku {
				return errDenied
			}
			return nil
		}
		amount := fmt.Sprintf("%d.00", chinaPrices(time.Now())[sku]/100)
		o = appOrder{ID: hex.EncodeToString(random(16)), Token: c.Token, SKU: sku, Amount: amount, State: "pending", Expires: time.Now().Unix() + 900}
		if err = save(t, payTable, o.ID, o); err != nil {
			return err
		}
		return bucket(t, payTable).Put([]byte("pending/"+c.Token), []byte(o.ID))
	})
	return
}

// Only a platform-signed query or verified callback may change entitlements.
func (b *business) androidSettle(id, trade, amount, status string) error {
	return b.db.Update(func(t *bolt.Tx) error {
		var o appOrder
		if load(t, payTable, id, &o) != nil || o.ID == "" || o.ID != id || trade == "" || o.Amount != amount || o.Trade != "" && o.Trade != trade {
			return errDenied
		}
		if o.State == "closed" {
			return nil
		}
		var u string
		if load(t, "tokens", o.Token, &u) != nil || u == "" {
			return errDenied
		}
		var c customer
		if load(t, "accounts", u, &c) != nil || c.Token != o.Token {
			return errDenied
		}
		switch status {
		case "TRADE_SUCCESS", "TRADE_FINISHED":
			if o.State == "paid" {
				return nil
			}
			if c.permanent() {
				return errDenied
			}
			c.AndroidOrder = id
			o.State = "paid"
			o.PaidAt = time.Now().Unix()
			if err := c.number(t); err != nil {
				return err
			}
		case "TRADE_CLOSED":
			if c.AndroidOrder == id {
				c.AndroidOrder = ""
			}
			o.State = "closed"
		default:
			return errDenied
		}
		o.Trade = trade
		if err := save(t, payTable, id, o); err != nil {
			return err
		}
		if err := save(t, "accounts", u, c); err != nil {
			return err
		}
		return writeAudit(t, "system", "android-"+o.State, u)
	})
}
func (g *gateway) androidNotify(w http.ResponseWriter, r *http.Request) {
	m := g.androidPay
	if m == nil {
		w.WriteHeader(503)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, 65536)
	if r.ParseForm() != nil || r.PostForm.Get("sign_type") != "RSA2" {
		w.WriteHeader(400)
		return
	}
	for _, v := range r.PostForm {
		if len(v) != 1 {
			w.WriteHeader(400)
			return
		}
	}
	n, e := m.client.DecodeNotification(r.Context(), r.PostForm)
	if e != nil || n.AppId != m.app || n.SellerId != m.seller || g.biz.androidSettle(n.OutTradeNo, n.TradeNo, n.TotalAmount, string(n.TradeStatus)) != nil {
		w.WriteHeader(400)
		return
	}
	w.Write([]byte("success"))
}
func (g *gateway) androidCheckout(w http.ResponseWriter, r *http.Request, u, op string) {
	m := g.androidPay
	if m == nil {
		w.WriteHeader(503)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	var in struct{ SKU, ID string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&in) != nil {
		w.WriteHeader(400)
		return
	}
	if op == "android-order" {
		if g.now != nil {
			w.WriteHeader(409)
			return
		}
		o, e := g.biz.androidReserve(u, in.SKU)
		if e != nil {
			w.WriteHeader(409)
			return
		}
		signed, e := m.client.TradeAppPay(alipay.TradeAppPay{Trade: alipay.Trade{
			Subject: "Sharkode 永久 Pro", OutTradeNo: o.ID, TotalAmount: o.Amount, SellerId: m.seller, ProductCode: "QUICK_MSECURITY_PAY",
			TimeExpire: time.Unix(o.Expires, 0).In(time.FixedZone("CST", 8*3600)).Format("2006-01-02 15:04:05"),
			NotifyURL:  configuredPublicURL() + "/v1/alipay/notify"}})
		if e != nil {
			w.WriteHeader(502)
			return
		}
		respond(w, map[string]string{"ID": o.ID, "SKU": o.SKU, "Amount": o.Amount, "Order": signed})
		return
	}
	var o appOrder
	read := func(t *bolt.Tx) error {
		c, e := person(t, u)
		if e != nil || len(in.ID) != 32 || load(t, payTable, in.ID, &o) != nil || o.ID != in.ID || o.Token != c.Token {
			return errDenied
		}
		return nil
	}
	if g.biz.db.View(read) != nil {
		w.WriteHeader(404)
		return
	}
	if o.State == "pending" {
		g.checkAndroidOrder(r.Context(), o)
		if g.biz.db.View(read) != nil {
			w.WriteHeader(502)
			return
		}
		if o.State == "pending" && time.Now().Unix() > o.Expires+300 {
			o.State = "expired"
		}
	}
	respond(w, map[string]string{"State": o.State})
}

func (g *gateway) checkAndroidOrder(parent context.Context, o appOrder) {
	ctx, cancel := context.WithTimeout(parent, 5*time.Second)
	defer cancel()
	q, e := g.androidPay.client.TradeQuery(ctx, alipay.TradeQuery{OutTradeNo: o.ID})
	if e == nil && q != nil && q.IsSuccess() && q.OutTradeNo == o.ID && q.TradeStatus != "WAIT_BUYER_PAY" {
		_ = g.biz.androidSettle(o.ID, q.TradeNo, q.TotalAmount, string(q.TradeStatus))
	}
}

// Recover a lost callback even after the buyer closes the app. Never hold Bolt during I/O.
func (g *gateway) reconcileAndroid(ctx context.Context) {
	tick := time.NewTicker(time.Minute)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
		var pending []appOrder
		now := time.Now().Unix()
		err := g.biz.db.View(func(t *bolt.Tx) error {
			return bucket(t, payTable).ForEach(func(k, v []byte) error {
				if len(k) != 32 {
					return nil
				}
				var o appOrder
				if e := json.Unmarshal(v, &o); e != nil {
					return e
				}
				if o.State == "pending" && o.Expires+3600 > now {
					pending = append(pending, o)
				}
				return nil
			})
		})
		if err != nil {
			continue
		}
		for _, o := range pending {
			if ctx.Err() != nil {
				return
			}
			g.checkAndroidOrder(ctx, o)
		}
	}
}

// Only an explicitly enabled owner operation can request a full refund.
// Merchant-generated order IDs are stable across retries, including timeouts.
func (g *gateway) manageAndroidOrder(w http.ResponseWriter, r *http.Request) {
	actor := who(r)
	if actor.Role != "owner" || g.androidPay == nil || os.Getenv("SHARKODE_ALIPAY_OPERATIONS") != "1" || r.Header.Get("Content-Type") != "application/json" {
		w.WriteHeader(403)
		return
	}
	var in struct{ ID, Trade, Amount, Action string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&in) != nil || len(in.ID) != 32 || in.Action != "close" && in.Action != "refund" {
		w.WriteHeader(400)
		return
	}
	var o appOrder
	err := g.biz.db.Update(func(t *bolt.Tx) error {
		if load(t, payTable, in.ID, &o) != nil || o.ID != in.ID || in.Trade != o.Trade || o.Amount != in.Amount {
			return errDenied
		}
		if in.Action == "close" && o.State != "pending" || in.Action == "refund" && o.State != "paid" {
			return errDenied
		}
		return writeAudit(t, actor.Name, "android-"+in.Action+"-request", o.ID)
	})
	if err != nil {
		w.WriteHeader(409)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 12*time.Second)
	defer cancel()
	client := g.androidPay.client
	if in.Action == "close" {
		result, e := client.TradeClose(ctx, alipay.TradeClose{OutTradeNo: o.ID})
		if e != nil || result == nil || !result.IsSuccess() || result.OutTradeNo != o.ID || result.TradeNo == "" {
			w.WriteHeader(502)
			return
		}
		o.Trade = result.TradeNo
	} else {
		request := "full_" + o.ID
		result, e := client.TradeRefund(ctx, alipay.TradeRefund{OutTradeNo: o.ID, TradeNo: o.Trade, RefundAmount: o.Amount, OutRequestNo: request})
		if e != nil || result == nil || !result.IsSuccess() || result.OutTradeNo != o.ID || result.TradeNo != o.Trade || result.FundChange != "Y" || result.RefundFee != o.Amount {
			q, e := client.TradeFastPayRefundQuery(ctx, alipay.TradeFastPayRefundQuery{OutTradeNo: o.ID, OutRequestNo: request})
			if e != nil || q == nil || !q.IsSuccess() || q.OutTradeNo != o.ID || q.TradeNo != o.Trade || q.OutRequestNo != request || q.RefundAmount != o.Amount || q.RefundStatus != "REFUND_SUCCESS" {
				w.WriteHeader(502)
				return
			}
		}
	}
	if g.biz.androidSettle(o.ID, o.Trade, o.Amount, "TRADE_CLOSED") != nil {
		w.WriteHeader(500)
		return
	}
	w.WriteHeader(204)
}

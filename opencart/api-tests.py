#!/usr/bin/env python3
"""Calls every OpenCart 4.1 API that leonardo executors can use, and checks each answer.

    ./api-tests.py                 # Docker
    DC="podman compose" ./api-tests.py

OpenCart's API (index.php?route=api/order&call=...) is stateless: every call POSTs the whole
order (customer, products, addresses, shipping + payment method) and gets back products + totals.
Every call is signed: base64(HMAC-SHA1(key, route\\ncall\\nusername\\nhost\\npath\\nstore_id\\n
language\\ncurrency\\nmd5(http_build_query(POST))\\ntime\\n)).

Reads that the API does NOT offer (products, order lookup, stock) are checked straight in the
database here, only to show what happened; executors can't do those (see EXECUTOR-APIS.md).
Standard library only. Creates test orders and keeps them. Safe to run again.
"""
import base64, hashlib, hmac, json, os, shlex, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
DC = shlex.split(os.environ.get("DC", "docker compose"))
creds = {}
with open(os.path.join(HERE, "credentials.env")) as f:
    for line in f:
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            creds[k] = v
URL = creds["OPENCART_URL"].rstrip("/")
USER, KEY = creds["OPENCART_API_USERNAME"], creds["OPENCART_API_KEY"]
HOST = urllib.parse.urlparse(URL).netloc
LANG, CURRENCY, STORE = "en-gb", "USD", 0
PASS = FAIL = 0


def body_of(fields):
    """The exact string PHP's http_build_query($_POST) rebuilds (keys grouped, RFC1738)."""
    return urllib.parse.urlencode(fields, quote_via=urllib.parse.quote_plus)


def api(call, fields=(), route="api/order", extra=None):
    """One signed call. Returns (http_status, json_or_text)."""
    body = body_of(list(fields))
    ts = str(int(time.time()))
    to_sign = "\n".join([route, call, USER, HOST, "/", str(STORE), LANG, CURRENCY,
                         hashlib.md5(body.encode()).hexdigest(), ts]) + "\n"
    sig = base64.b64encode(hmac.new(KEY.encode(), to_sign.encode(), hashlib.sha1).digest()).decode()
    query = urllib.parse.urlencode({"route": route, "call": call, "username": USER, "store_id": STORE,
                                    "language": LANG, "currency": CURRENCY, "time": ts, "signature": sig, **(extra or {})})
    req = urllib.request.Request(f"{URL}/index.php?{query}", data=body.encode() if body else None,
                                 method="POST" if body else "GET",
                                 headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw, status = r.read().decode(), r.status
    except urllib.error.HTTPError as e:
        raw, status = e.read().decode(), e.code
    try:
        return status, json.loads(raw)
    except ValueError:
        return status, raw


def db(sql):
    out = subprocess.run(DC + ["exec", "-T", "db", "mariadb", "-uroot", "-proot", "opencart", "-N", "-e", sql],
                         cwd=HERE, capture_output=True, text=True)
    return out.stdout.strip()


def check(tid, what, ok, summary):
    global PASS, FAIL
    if ok:
        PASS += 1
        print(f"\033[32m✔\033[0m {tid:<4} {what:<62} → {summary}")
    else:
        FAIL += 1
        print(f"\033[31m✘\033[0m {tid:<4} {what:<62} → {summary}")


def section(t):
    print(f"\n\033[1m{t}\033[0m")


def totals(d):
    return {t["code"]: t["value"] for t in d.get("totals", [])} if isinstance(d, dict) else d


# ---- the order data every call carries -----------------------------------------------------
RO, CLUJ = 175, 2692
CUSTOMER = [("customer_id", 0), ("customer_group_id", 1), ("firstname", "Ana"), ("lastname", "Pop"),
            ("email", "ana.oc.api@example.com"), ("telephone", "0766666666")]
PAYMENT_ADDR = [("payment_address_id", 0), ("payment_firstname", "Ana"), ("payment_lastname", "Pop"),
                ("payment_company", ""), ("payment_address_1", "Str. Test 1"), ("payment_address_2", ""),
                ("payment_city", "Cluj-Napoca"), ("payment_postcode", "400000"),
                ("payment_country_id", RO), ("payment_zone_id", CLUJ)]
SHIP_ADDR = [("shipping_address_id", 0), ("shipping_firstname", "Ana"), ("shipping_lastname", "Pop"),
             ("shipping_company", ""), ("shipping_address_1", "Str. Test 1"), ("shipping_address_2", ""),
             ("shipping_city", "Cluj-Napoca"), ("shipping_postcode", "400000"),
             ("shipping_country_id", RO), ("shipping_zone_id", CLUJ)]


def products(*items):
    """items: (product_id, quantity, {product_option_id: product_option_value_id})"""
    out = []
    for i, (pid, qty, opts) in enumerate(items):
        out += [(f"product[{i}][product_id]", pid), (f"product[{i}][quantity]", qty)]
        out += [(f"product[{i}][option][{k}]", v) for k, v in opts.items()]
    return out


CART = products((40, 2, {}), (30, 1, {226: 15}))   # 2 × iPhone, 1 × Canon EOS 5D in Red


# ---------------------------------------------------------------------------------------------
section("0. Test setup (database, not API): enable demo coupon 2222 (-10%)")
db("UPDATE oc_coupon SET status=1, date_start='2000-01-01', date_end='2099-12-31', uses_total=0, uses_customer=0 WHERE code='2222'")
check("X0", "enable coupon 2222 for this test", db("SELECT status FROM oc_coupon WHERE code='2222'") == "1", "enabled")

section("1. Customer (validated, kept for the call)")
st, d = api("customer", CUSTOMER)
check("U1", "call=customer (firstname, lastname, email, telephone)", st == 200 and "error" not in d, str(d)[:90])

section("2. Cart / quote (products + totals)")
st, d = api("cart", CUSTOMER + CART)
ok = st == 200 and d.get("products")
check("Q1", "call=cart (customer + product[i][…])", bool(ok),
      f"{[(p['name'], p['quantity'], [o['value'] for o in p.get('option', [])]) for p in d.get('products', [])]} totals {totals(d)}")
st, d = api("product_add", CUSTOMER + CART + [("product_id", 43), ("quantity", 1)])
check("Q2", "call=product_add (product_id, quantity) — validates one more line", st == 200 and "error" not in d,
      f"products now {[(p['name'], p['quantity']) for p in d.get('products', [])]}")
st, d = api("cart", CUSTOMER + products((30, 1, {})))
check("Q3", "call=cart without a required option → error", st == 200 and "error" in d, f"{str(d.get('error'))[:90]}")

section("3. Addresses, shipping + payment methods")
st, d = api("payment_address", CUSTOMER + CART + PAYMENT_ADDR)
check("A1", "call=payment_address", st == 200 and "error" not in d, str(d)[:80])
st, d = api("shipping_address", CUSTOMER + CART + PAYMENT_ADDR + SHIP_ADDR)
check("A2", "call=shipping_address", st == 200 and "error" not in d, str(d)[:80])
st, d = api("shipping_methods", CUSTOMER + CART + PAYMENT_ADDR + SHIP_ADDR)
quotes = [q for m in d.get("shipping_methods", {}).values() for q in m.get("quote", {}).values()] if isinstance(d, dict) else []
check("M1", "call=shipping_methods (available options + cost)", st == 200 and bool(quotes),
      f"{[(q['code'], q['name'], q['cost']) for q in quotes]}")
SHIP = quotes[0] if quotes else {"code": "flat.flat", "name": "Flat Shipping Rate", "cost": 5, "tax_class_id": 9}
SHIP_METHOD = [("shipping_method[name]", SHIP["name"]), ("shipping_method[code]", SHIP["code"]),
               ("shipping_method[cost]", SHIP["cost"]), ("shipping_method[tax_class_id]", SHIP["tax_class_id"])]
st, d = api("shipping_method", CUSTOMER + CART + PAYMENT_ADDR + SHIP_ADDR + SHIP_METHOD)
check("M2", "call=shipping_method (choose one)", st == 200 and "error" not in d, str(d)[:80])
st, d = api("payment_methods", CUSTOMER + CART + PAYMENT_ADDR + SHIP_ADDR + SHIP_METHOD)
pays = [o for m in d.get("payment_methods", {}).values() for o in m.get("option", {}).values()] if isinstance(d, dict) else []
check("M3", "call=payment_methods", st == 200 and bool(pays), f"{[(p['code'], p['name']) for p in pays]}")
PAY = pays[0] if pays else {"code": "cod.cod", "name": "Cash On Delivery"}
PAY_METHOD = [("payment_method[name]", PAY["name"]), ("payment_method[code]", PAY["code"])]
st, d = api("payment_method", CUSTOMER + CART + PAYMENT_ADDR + SHIP_ADDR + SHIP_METHOD + PAY_METHOD)
check("M4", "call=payment_method (choose one)", st == 200 and "error" not in d, str(d)[:80])
ALL = CUSTOMER + CART + PAYMENT_ADDR + SHIP_ADDR + SHIP_METHOD + PAY_METHOD

section("4. Full quote, coupon")
st, d = api("cart", ALL)
check("Q4", "call=cart with addresses + methods (full quote)", st == 200 and d.get("totals"), f"{totals(d)}")
st, d = api("extension", ALL + [("coupon", "2222")], extra={"code": "coupon"})
check("D1", "call=extension&code=coupon (validate coupon 2222)", st == 200 and "coupon" in totals(d),
      f"{d.get('success') or d.get('error')} — totals {totals(d)}")
st, d = api("cart", ALL + [("coupon", "2222")])
check("D2", "call=cart with coupon=2222 (discounted quote)", st == 200 and "coupon" in totals(d), f"{totals(d)}")
st, d = api("extension", ALL + [("coupon", "NOPE99")], extra={"code": "coupon"})
check("D3", "call=extension&code=coupon (invalid code → error)", st == 200 and "error" in d, f"{d.get('error')}")

section("5. Order: create → paid")
stock0 = db("SELECT quantity FROM oc_product WHERE product_id=40")
st, d = api("confirm", ALL + [("coupon", "2222"), ("order_status_id", 1), ("comment", "agentic order")])
order_id = d.get("order_id") if isinstance(d, dict) else None
check("O1", "call=confirm (order_status_id=1 Pending)", st == 200 and bool(order_id),
      f"order {order_id} — totals {totals(d)}")
row = db(f"SELECT order_status_id, total, currency_code FROM oc_order WHERE order_id={order_id}") if order_id else ""
check("O2", "(db) the order as stored", bool(row), f"status/total/currency = {row}; iPhone stock {stock0}→{db('SELECT quantity FROM oc_product WHERE product_id=40')}")
st, d = api("history_add", [("order_id", order_id), ("order_status_id", 2),
                            ("comment", "Paid via Breeze, txn txn_oc_api"), ("notify", 1)])
check("O3", "call=history_add (2 Processing = paid, comment, notify buyer)", st == 200 and "success" in d,
      f"{d} — iPhone stock now {db('SELECT quantity FROM oc_product WHERE product_id=40')}")

section("6. Fulfilment (status + comment to the buyer)")
st, d = api("history_add", [("order_id", order_id), ("order_status_id", 3),
                            ("comment", "Shipped with FanCourier, AWB FC111222333"), ("notify", 1)])
check("T1", "call=history_add (3 Shipped, tracking in comment)", st == 200 and "success" in d, str(d))
st, d = api("history_add", [("order_id", order_id), ("order_status_id", 5), ("comment", "Delivered"), ("notify", 1)])
check("T2", "call=history_add (5 Complete)", st == 200 and "success" in d, str(d))
hist = db(f"SELECT GROUP_CONCAT(order_status_id ORDER BY order_history_id) FROM oc_order_history WHERE order_id={order_id}")
check("T3", "(db) order timeline", bool(hist), f"statuses {hist}")

section("7. Edit an existing order (confirm with order_id)")
st, d = api("confirm", ALL + [("order_id", order_id), ("order_status_id", 5), ("comment", "re-saved")])
check("E1", "call=confirm with order_id (edit order)", st == 200 and d.get("order_id") == order_id, f"order {d.get('order_id')} totals {totals(d)}")

section("8. Cancel / refund")
st, d = api("confirm", CUSTOMER + products((40, 3, {})) + PAYMENT_ADDR + SHIP_ADDR + SHIP_METHOD + PAY_METHOD + [("order_status_id", 2)])
order2 = d.get("order_id")
s1 = db("SELECT quantity FROM oc_product WHERE product_id=40")
st, d = api("history_add", [("order_id", order2), ("order_status_id", 7), ("comment", "Payment failed"), ("notify", 0)])
check("R1", "call=history_add (7 Canceled)", st == 200 and "success" in d,
      f"order {order2} cancelled — iPhone stock {s1}→{db('SELECT quantity FROM oc_product WHERE product_id=40')}")
st, d = api("history_add", [("order_id", order_id), ("order_status_id", 11), ("comment", "Refunded 10.00 by Breeze"), ("notify", 1)])
check("R2", "call=history_add (11 Refunded)", st == 200 and "success" in d, str(d))

section("9. Not available in the OpenCart API (checked, for the record)")
for call in ["products", "order", "orders", "info"]:
    st, d = api(call)
    check("N-", f"call={call}", isinstance(d, dict) and "error" in d, f"not a call: {d.get('error') if isinstance(d, dict) else d}")
st, d = api("", route="api/product")
check("N-", "route=api/product", st == 403 or (isinstance(d, dict) and "error" in d), f"HTTP {st}: blocked (only api/order and api/subscription)")

db("UPDATE oc_coupon SET status=0 WHERE code='2222'")
print(f"\n\033[1m{PASS} passed, {FAIL} failed\033[0m   (test orders kept: {order_id}, {order2})")
sys.exit(0 if FAIL == 0 else 1)

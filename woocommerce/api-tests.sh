#!/usr/bin/env bash
# Calls every WooCommerce API that leonardo executors will need, and checks each answer.
#
#   ./api-tests.sh            run all checks against the store in credentials.env
#
# Each check prints: ✔/✘  id  method path  →  what came back.
# It creates test data (a customer, a coupon, a few orders, a paused webhook) and leaves
# orders in place so they can be used to test executors. Safe to run again.

set -uo pipefail
cd "$(dirname "$0")"
[ -f credentials.env ] || { echo "credentials.env not found; run ./setup.sh first"; exit 1; }
# shellcheck disable=SC1091
source credentials.env
command -v python3 >/dev/null || { echo "python3 is needed to read the JSON answers"; exit 1; }

BASE="$WOO_URL/wp-json"
AUTH="$WOO_APP_USER:$WOO_APP_PASSWORD"
PASS=0; FAIL=0
BODY=$(mktemp); HEAD=$(mktemp); trap 'rm -f "$BODY" "$HEAD"' EXIT

# call METHOD PATH [JSON] [admin|store] [extra header]  → sets $CODE, body in $BODY, headers in $HEAD
call() {
  local method=$1 path=$2 data=${3:-} kind=${4:-admin} extra=${5:-}
  local args=(-s -m 60 -o "$BODY" -D "$HEAD" -w '%{http_code}' -X "$method" "$BASE$path")
  [ "$kind" = admin ] && args+=(-u "$AUTH")
  [ -n "$data" ] && args+=(-H 'Content-Type: application/json' -d "$data")
  [ -n "$extra" ] && args+=(-H "$extra")
  CODE=$(curl "${args[@]}" || echo 000)
}
# py EXPR  → evaluate a Python expression with the JSON answer as `d`
py() { python3 -c "import json,sys; d=json.load(open('$BODY')); print($1)" 2>/dev/null; }
header() { tr -d '\r' < "$HEAD" | awk -F': ' -v h="$(echo "$1" | tr 'A-Z' 'a-z')" 'tolower($1)==h {print $2}'; }

check() {   # check ID "METHOD path" EXPECTED_CODE "summary"
  local id=$1 what=$2 want=$3 summary=$4
  if [ "$CODE" = "$want" ]; then
    PASS=$((PASS + 1)); printf '\033[32m✔\033[0m %-4s %-58s → %s\n' "$id" "$what" "$summary"
  else
    FAIL=$((FAIL + 1)); printf '\033[31m✘\033[0m %-4s %-58s → HTTP %s (want %s): %s\n' "$id" "$what" "$CODE" "$want" \
      "$(head -c 200 "$BODY")"
  fi
}
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }

ADDR='{"first_name":"Ana","last_name":"Pop","address_1":"Str. Test 1","city":"Cluj-Napoca","state":"CJ","postcode":"400000","country":"RO","email":"ana.test@example.com","phone":"0700000000"}'
SHIP='{"first_name":"Ana","last_name":"Pop","address_1":"Str. Test 1","city":"Cluj-Napoca","state":"CJ","postcode":"400000","country":"RO"}'

# ---------------------------------------------------------------------------------------------
section "1. Store setup / onboarding"
call GET /wc/v3/settings/general
check S1 "GET /wc/v3/settings/general" 200 "currency $(py '[s["value"] for s in d if s["id"]=="woocommerce_currency"][0]'), country $(py '[s["value"] for s in d if s["id"]=="woocommerce_default_country"][0]')"
call GET /wc/v3/payment_gateways
check S2 "GET /wc/v3/payment_gateways" 200 "enabled: $(py '[g["id"] for g in d if g["enabled"]]')"
call GET /wc/v3/shipping/zones
check S3 "GET /wc/v3/shipping/zones" 200 "$(py '[(z["id"],z["name"]) for z in d]')"
call GET /wc/v3/shipping/zones/0/methods
check S4 "GET /wc/v3/shipping/zones/{id}/methods" 200 "$(py '[(m["method_id"],m["enabled"]) for m in d]')"
call GET /wc/v3/taxes
check S5 "GET /wc/v3/taxes" 200 "$(py 'len(d)') tax rates"

# ---------------------------------------------------------------------------------------------
section "2. Catalog sync"
call GET "/wc/v3/products?per_page=100&page=1"
check C1 "GET /wc/v3/products?per_page=100&page=N" 200 "$(py 'len(d)') products, total $(header x-wp-total), pages $(header x-wp-totalpages)"
TSHIRT=$(py '[p["id"] for p in d if p["sku"]=="WOO-TSHIRT"][0]'); MUG=$(py '[p["id"] for p in d if p["sku"]=="WOO-MUG"][0]')
call GET "/wc/v3/products?modified_after=2000-01-01T00:00:00&per_page=100"
check C2 "GET /wc/v3/products?modified_after=… (incremental sync)" 200 "$(py 'len(d)') changed products"
call GET "/wc/v3/products/$MUG"
check C3 "GET /wc/v3/products/{id}" 200 "$(py 'd["name"]'), price $(py 'd["price"]'), stock $(py 'd["stock_quantity"]')"
call GET "/wc/v3/products/$TSHIRT/variations"
check C4 "GET /wc/v3/products/{id}/variations" 200 "$(py '[(v["sku"],v["price"],v["stock_quantity"]) for v in d]')"
VAR_M=$(py '[v["id"] for v in d if v["sku"]=="WOO-TSHIRT-M"][0]')
call GET "/wc/v3/products/categories?per_page=100"
check C5 "GET /wc/v3/products/categories" 200 "$(py '[c["name"] for c in d]')"
call GET "/wc/store/v1/products?per_page=100" "" store
check C6 "GET /wc/store/v1/products (public, customer prices)" 200 "$(py 'len(d)') products, prices in minor units"

# ---------------------------------------------------------------------------------------------
section "3. Live product data (search / price / stock before ordering)"
call GET "/wc/v3/products?search=shoes"
check P1 "GET /wc/v3/products?search=…" 200 "$(py '[p["name"] for p in d]')"
call GET "/wc/v3/products?sku=WOO-MUG"
check P2 "GET /wc/v3/products?sku=…" 200 "$(py '[(p["id"],p["name"]) for p in d]')"
call GET "/wc/v3/products?include=$MUG,$TSHIRT"
check P3 "GET /wc/v3/products?include=id1,id2 (batch price/stock)" 200 "$(py '[(p["sku"],p["price"],p["stock_status"]) for p in d]')"
call GET "/wc/v3/products/$TSHIRT/variations/$VAR_M"
check P4 "GET /wc/v3/products/{id}/variations/{vid}" 200 "$(py 'd["sku"]'), price $(py 'd["price"]'), stock $(py 'd["stock_quantity"]')"

# ---------------------------------------------------------------------------------------------
section "4. Customer"
call GET "/wc/v3/customers?email=ana.test@example.com"
CUST=$(py 'd[0]["id"] if d else ""')
if [ -z "$CUST" ]; then
  call POST /wc/v3/customers "{\"email\":\"ana.test@example.com\",\"first_name\":\"Ana\",\"last_name\":\"Pop\",\"username\":\"ana.test\",\"billing\":$ADDR,\"shipping\":$SHIP}"
  check U1 "POST /wc/v3/customers (create)" 201 "customer $(py 'd["id"]')"
  CUST=$(py 'd["id"]')
else
  check U1 "POST /wc/v3/customers (create)" 200 "already exists: customer $CUST"
fi
call GET "/wc/v3/customers?email=ana.test@example.com"
check U2 "GET /wc/v3/customers?email=…" 200 "$(py '[(c["id"],c["email"]) for c in d]')"
call PUT "/wc/v3/customers/$CUST" "{\"shipping\":$SHIP}"
check U3 "PUT /wc/v3/customers/{id} (save address)" 200 "shipping city $(py 'd["shipping"]["city"]')"

# ---------------------------------------------------------------------------------------------
section "5. Discounts"
call GET "/wc/v3/coupons?code=test10"
if [ "$(py 'len(d)')" = 0 ]; then
  call POST /wc/v3/coupons '{"code":"test10","discount_type":"percent","amount":"10","individual_use":true}'
  check D1 "POST /wc/v3/coupons (create)" 201 "coupon $(py 'd["code"]') $(py 'd["amount"]')%"
else
  check D1 "POST /wc/v3/coupons (create)" 200 "already exists"
fi
call GET "/wc/v3/coupons?code=test10"
check D2 "GET /wc/v3/coupons?code=… (validate a code)" 200 "$(py '[(c["code"],c["discount_type"],c["amount"],c["usage_count"]) for c in d]')"

# ---------------------------------------------------------------------------------------------
section "6. Quote: shipping rates, taxes, discount (Store API cart, no login)"
call GET /wc/store/v1/cart "" store
TOKEN=$(header cart-token)
check Q1 "GET /wc/store/v1/cart (→ Cart-Token header)" 200 "token ${TOKEN:0:16}…"
call POST /wc/store/v1/cart/add-item "{\"id\":$MUG,\"quantity\":2}" store "Cart-Token: $TOKEN"
check Q2 "POST /wc/store/v1/cart/add-item" 201 "items $(py 'd["items_count"]'), total $(py 'd["totals"]["total_price"]')"
call POST /wc/store/v1/cart/add-item "{\"id\":$VAR_M,\"quantity\":1}" store "Cart-Token: $TOKEN"
check Q3 "POST /wc/store/v1/cart/add-item (variant)" 201 "items $(py 'd["items_count"]')"
call POST /wc/store/v1/cart/update-customer "{\"billing_address\":$ADDR,\"shipping_address\":$SHIP}" store "Cart-Token: $TOKEN"
check Q4 "POST /wc/store/v1/cart/update-customer (address)" 200 "rates $(py '[(r["rate_id"],r["price"]) for p in d["shipping_rates"] for r in p["shipping_rates"]]')"
call POST /wc/store/v1/cart/apply-coupon '{"code":"test10"}' store "Cart-Token: $TOKEN"
check Q5 "POST /wc/store/v1/cart/apply-coupon" 200 "discount $(py 'd["totals"]["total_discount"]'), tax $(py 'd["totals"]["total_tax"]'), total $(py 'd["totals"]["total_price"]') $(py 'd["totals"]["currency_code"]')"
call GET /wc/store/v1/cart "" store "Cart-Token: $TOKEN"
check Q6 "GET /wc/store/v1/cart (read quote)" 200 "items $(py 'd["items_count"]'), total $(py 'd["totals"]["total_price"]')"

# ---------------------------------------------------------------------------------------------
section "7. Order placement (leonardo takes payment itself, then tells the store)"
call POST /wc/v3/orders "{\"status\":\"pending\",\"customer_id\":$CUST,\"billing\":$ADDR,\"shipping\":$SHIP,
  \"line_items\":[{\"product_id\":$MUG,\"quantity\":2},{\"product_id\":$TSHIRT,\"variation_id\":$VAR_M,\"quantity\":1}],
  \"coupon_lines\":[{\"code\":\"test10\"}],
  \"shipping_lines\":[{\"method_id\":\"free_shipping\",\"method_title\":\"Free shipping\",\"total\":\"0\"}],
  \"meta_data\":[{\"key\":\"ucp_checkout_id\",\"value\":\"chk_apitest\"}]}"
check O1 "POST /wc/v3/orders (pending: reserve + price)" 201 "order $(py 'd["id"]') $(py 'd["status"]'), total $(py 'd["total"]'), discount $(py 'd["discount_total"]')"
ORDER=$(py 'd["id"]')
call PUT "/wc/v3/orders/$ORDER" '{"set_paid":true,"status":"processing","payment_method":"breeze","payment_method_title":"Breeze","transaction_id":"txn_apitest"}'
check O2 "PUT /wc/v3/orders/{id} (mark paid)" 200 "$(py 'd["status"]'), paid $(py 'd["date_paid"] is not None'), txn $(py 'd["transaction_id"]')"
call POST /wc/v3/orders "{\"status\":\"processing\",\"set_paid\":true,\"payment_method\":\"breeze\",\"transaction_id\":\"txn_apitest_1\",\"billing\":$ADDR,\"shipping\":$SHIP,\"line_items\":[{\"product_id\":$MUG,\"quantity\":1}]}"
check O3 "POST /wc/v3/orders (create already paid, one call)" 201 "order $(py 'd["id"]') $(py 'd["status"]'), total $(py 'd["total"]')"
ORDER2=$(py 'd["id"]')
call POST "/wc/v3/orders/$ORDER/notes" '{"note":"Payment captured by Breeze (txn_apitest)","customer_note":false}'
check O4 "POST /wc/v3/orders/{id}/notes" 201 "note $(py 'd["id"]')"

# ---------------------------------------------------------------------------------------------
section "8. Order status / tracking"
call GET "/wc/v3/orders/$ORDER"
check T1 "GET /wc/v3/orders/{id}" 200 "$(py 'd["status"]'), $(py 'len(d["line_items"])') lines, total $(py 'd["total"]') $(py 'd["currency"]')"
for q in "$ORDER" ana.test@example.com 0700000000; do
  call GET "/wc/v3/orders?search=$q"
  check T2 "GET /wc/v3/orders?search=$q" 200 "$(py '[o["id"] for o in d][:5]')"
done
call GET "/wc/v3/orders?customer=$CUST"
check T3 "GET /wc/v3/orders?customer={id} (order history)" 200 "$(py '[o["id"] for o in d][:5]')"
call PUT "/wc/v3/orders/$ORDER" '{"status":"completed","meta_data":[{"key":"_tracking_number","value":"AWB123456"},{"key":"_tracking_provider","value":"FanCourier"}]}'
check T4 "PUT /wc/v3/orders/{id} (shipped: completed + tracking)" 200 "$(py 'd["status"]'), tracking $(py '[m["value"] for m in d["meta_data"] if m["key"]=="_tracking_number"]')"
call GET "/wc/v3/orders/$ORDER/notes"
check T5 "GET /wc/v3/orders/{id}/notes" 200 "$(py 'len(d)') notes"

# ---------------------------------------------------------------------------------------------
section "9. Cancel / refund / returns"
call PUT "/wc/v3/orders/$ORDER2" '{"status":"cancelled"}'
check R1 "PUT /wc/v3/orders/{id} (cancel)" 200 "$(py 'd["status"]')"
call POST "/wc/v3/orders/$ORDER/refunds" "{\"amount\":\"10.00\",\"reason\":\"api test: partial refund\",\"api_refund\":false}"
check R2 "POST /wc/v3/orders/{id}/refunds (partial)" 201 "refund $(py 'd["id"]') $(py 'd["amount"]')"
call GET "/wc/v3/orders/$ORDER/refunds"
check R3 "GET /wc/v3/orders/{id}/refunds" 200 "$(py '[(r["id"],r["amount"]) for r in d]')"

# ---------------------------------------------------------------------------------------------
section "10. Store → leonardo events (webhooks)"
call POST /wc/v3/webhooks '{"name":"leonardo order updates (api test)","topic":"order.updated","delivery_url":"https://example.com/leonardo/woo/webhook","secret":"test-secret","status":"paused"}'
check W1 "POST /wc/v3/webhooks (subscribe order.updated)" 201 "webhook $(py 'd["id"]') $(py 'd["topic"]') $(py 'd["status"]')"
HOOK=$(py 'd["id"]')
call GET /wc/v3/webhooks
check W2 "GET /wc/v3/webhooks" 200 "$(py '[(w["id"],w["topic"]) for w in d]')"
call DELETE "/wc/v3/webhooks/$HOOK?force=true"
check W3 "DELETE /wc/v3/webhooks/{id}" 200 "deleted $(py 'd["id"]')"

printf '\n\033[1m%s passed, %s failed\033[0m   (test orders kept: %s, %s)\n' "$PASS" "$FAIL" "$ORDER" "$ORDER2"
[ "$FAIL" = 0 ]

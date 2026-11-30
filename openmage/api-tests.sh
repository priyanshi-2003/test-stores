#!/usr/bin/env bash
# Calls every OpenMage / Magento 1 API leonardo executors will need (JSON-RPC), and checks each answer.
#
#   ./api-tests.sh
#
# Endpoint: POST {base_url}/api.php?type=jsonrpc
#   {"jsonrpc":"2.0","method":"call","params":[session_or_null, "resource.method", [args]],"id":1}
# Auth: HTTP basic (API user : API key) with session null — one call per executor, no login step.
# Creates test data (customer, carts, orders) and keeps it. Safe to run again.

set -uo pipefail
cd "$(dirname "$0")"
# shellcheck disable=SC1091
source credentials.env
EP="$OPENMAGE_URL/api.php?type=jsonrpc"
PASS=0; FAIL=0
BODY=$(mktemp); trap 'rm -f "$BODY"' EXIT

# rpc 'resource.method' '[args]'  → answer in $BODY
rpc() {
  CODE=$(curl -s -m 60 -o "$BODY" -w '%{http_code}' -u "$OPENMAGE_API_USER:$OPENMAGE_API_KEY" \
    -H 'Content-Type: application/json' \
    -d "{\"jsonrpc\":\"2.0\",\"method\":\"call\",\"params\":[null,\"$1\",${2:-[]}],\"id\":1}" "$EP" || echo 000)
}
py() { python3 -c "import json; d=json.load(open('$BODY')); r=d.get('result'); print($1)" 2>/dev/null; }
check() {   # passes when HTTP 200 and the JSON-RPC answer has a result
  if [ "$CODE" = 200 ] && [ "$(py '"result" in d')" = True ]; then
    PASS=$((PASS + 1)); printf '\033[32m✔\033[0m %-4s %-58s → %s\n' "$1" "$2" "$3"
  else
    FAIL=$((FAIL + 1)); printf '\033[31m✘\033[0m %-4s %-58s → HTTP %s: %s\n' "$1" "$2" "$CODE" "$(head -c 300 "$BODY")"
  fi
}
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }
stock() { rpc cataloginventory_stock_item.list '[["OM-004"]]'; py 'r[0]["qty"]'; }
ADDR='"firstname":"Ana","lastname":"Pop","street":"1 Test St","city":"Los Angeles","region":"California","region_id":12,"postcode":"90001","country_id":"US","telephone":"5550001111"'

section "0. Auth"
CODE=$(curl -s -m 60 -o "$BODY" -w '%{http_code}' -H 'Content-Type: application/json' \
  -d "{\"jsonrpc\":\"2.0\",\"method\":\"login\",\"params\":[\"$OPENMAGE_API_USER\",\"$OPENMAGE_API_KEY\"],\"id\":1}" "$EP")
check A1 "login [user, key] → session id (alternative to basic auth)" "session $(py 'r[:10]')…"

section "1. Store setup"
rpc store.list;                          check S1 "store.list" "$(py '[(s["store_id"],s["code"],s["name"]) for s in r]')"
rpc directory_country.list;              check S2 "directory_country.list" "$(py 'len(r)') countries"
rpc directory_region.list '["US"]';      check S3 "directory_region.list [country]" "$(py 'len(r)') regions (California id $(py '[x["region_id"] for x in r if x["code"]=="CA"][0]'))"

section "2. Catalog sync"
rpc catalog_product.list;                check C1 "catalog_product.list (all)" "$(py '[(p["sku"],p["type"]) for p in r]')"
rpc catalog_product.list '[{"updated_at":{"from":"2000-01-01 00:00:00"}}]'
check C2 "catalog_product.list [{updated_at:{from}}] (incremental)" "$(py 'len(r)') changed"
rpc catalog_product.info '["OM-001", null, null, "sku"]'
check C3 "catalog_product.info [sku, store, attrs, 'sku']" "$(py 'r["name"]'), price $(py 'r["price"]'), status $(py 'r["status"]')"
rpc catalog_category.tree;               check C4 "catalog_category.tree" "$(py 'r["name"]') → $(py '[c["name"] for c in r["children"]]')"
rpc cataloginventory_stock_item.list '[["OM-001","OM-004"]]'
check C5 "cataloginventory_stock_item.list [[skus]]" "$(py '[(s["sku"],s["qty"],s["is_in_stock"]) for s in r]')"
rpc catalog_product_attribute_media.list '["OM-001", null, "sku"]'
check C6 "catalog_product_attribute_media.list (images)" "$(py 'len(r)') images"

section "3. Live product data"
rpc catalog_product.list '[{"name":{"like":"%Mug%"}}]'
check P1 "catalog_product.list [{name:{like:'%q%'}}] (search)" "$(py '[(p["sku"],p["name"]) for p in r]')"
rpc catalog_product.list '[{"sku":{"in":["OM-001","OM-004"]}}]'
check P2 "catalog_product.list [{sku:{in:[…]}}] (batch)" "$(py '[p["sku"] for p in r]')"

section "4. Customer (optional — guests can order)"
rpc customer.list '[{"email":"ana.om.api@example.com"}]'
CUST=$(py 'r[0]["customer_id"] if r else ""')
if [ -z "$CUST" ]; then
  rpc customer.create '[{"email":"ana.om.api@example.com","firstname":"Ana","lastname":"Pop","website_id":1,"store_id":1,"group_id":1}]'
  check U1 "customer.create" "customer $(py 'r')"; CUST=$(py 'r')
else
  CODE=200; echo '{"result":1}' > "$BODY"; check U1 "customer.create" "already exists: customer $CUST"
fi
rpc customer.list '[{"email":"ana.om.api@example.com"}]'
check U2 "customer.list [{email}]" "$(py '[(c["customer_id"],c["email"]) for c in r]')"

section "5. Cart (quote)"
rpc cart.create '[1]';                   check K1 "cart.create [store_id]" "quote $(py 'r')"; Q=$(py 'r')
rpc cart_product.add "[$Q, [{\"sku\":\"OM-004\",\"qty\":2},{\"sku\":\"OM-001\",\"qty\":1}]]"
check K2 "cart_product.add [quote, [{sku, qty}]]" "$(py 'r')"
rpc cart_product.list "[$Q]";            check K3 "cart_product.list [quote] (products, no qty)" "$(py '[(p["sku"],p["name"]) for p in r]')"
rpc cart.info "[$Q]";                    check K3b "cart.info [quote] (items with qty, totals)" "$(py '[(i["sku"],i["qty"]) for i in r["items"]]'), subtotal $(py 'r["subtotal"]')"
rpc cart_customer.set "[$Q, {\"mode\":\"guest\",\"firstname\":\"Ana\",\"lastname\":\"Pop\",\"email\":\"ana.om.api@example.com\",\"website_id\":1,\"store_id\":1}]"
check K4 "cart_customer.set [quote, {mode:'guest', …}]" "$(py 'r')"
rpc cart_customer.addresses "[$Q, [{\"mode\":\"shipping\",$ADDR},{\"mode\":\"billing\",$ADDR}]]"
check K5 "cart_customer.addresses [quote, [shipping, billing]]" "$(py 'r')"
rpc cart_shipping.list "[$Q]";           check K6 "cart_shipping.list [quote] (options + price)" "$(py '[(m["code"],m["price"]) for m in r]')"
rpc cart_shipping.method "[$Q, \"flatrate_flatrate\"]"
check K7 "cart_shipping.method [quote, code]" "$(py 'r')"
rpc cart_coupon.add "[$Q, \"TEST10\"]";  check K8 "cart_coupon.add [quote, code]" "$(py 'r')"
rpc cart_payment.list "[$Q]";            check K9 "cart_payment.list [quote]" "$(py '[m["code"] for m in r]')"
rpc cart_payment.method "[$Q, {\"method\":\"checkmo\"}]"
check K10 "cart_payment.method [quote, {method}]" "$(py 'r')"
rpc cart.totals "[$Q]";                  check K11 "cart.totals [quote] (amount to charge)" "$(py '[(t["title"],t["amount"]) for t in r]')"
rpc cart.license "[$Q]";                 check K12 "cart.license [quote] (terms to accept, if any)" "$(py 'r')"

section "6. Order → paid"
S0=$(stock)
rpc cart.order "[$Q]";                   ORDER=$(py 'r')
check O1 "cart.order [quote] (place order)" "order #$ORDER — stock OM-004 ${S0}→$(stock)"
rpc sales_order.info "[\"$ORDER\"]"
check O2 "sales_order.info [increment_id]" "$(py 'r["state"]')/$(py 'r["status"]'), total $(py 'r["grand_total"]'), paid $(py 'r.get("total_paid")')"
rpc sales_order_invoice.create "[\"$ORDER\", {}, \"Paid by Breeze, txn txn_om_api\", false, true]"
INV=$(py 'r'); check O3 "sales_order_invoice.create [order, {}, comment] (paid)" "invoice #$INV"
rpc sales_order.info "[\"$ORDER\"]";     check O4 "sales_order.info (after invoice)" "$(py 'r["state"]')/$(py 'r["status"]'), paid $(py 'r.get("total_paid")')"
rpc sales_order.addComment "[\"$ORDER\", \"processing\", \"Payment received by Breeze (txn_om_api)\", false]"
check O5 "sales_order.addComment [order, status, comment, notify]" "$(py 'r')"

section "7. Fulfilment / tracking"
rpc sales_order_shipment.create "[\"$ORDER\", {}, \"Shipped\", false, true]"
SHIP=$(py 'r'); check T1 "sales_order_shipment.create [order, {}, comment]" "shipment #$SHIP"
rpc sales_order_shipment.addTrack "[\"$SHIP\", \"custom\", \"FanCourier\", \"FC777888999\"]"
check T2 "sales_order_shipment.addTrack [shipment, carrier, title, number]" "track $(py 'r')"
rpc sales_order_shipment.info "[\"$SHIP\"]"
check T3 "sales_order_shipment.info [shipment]" "tracks $(py '[t["number"] for t in r["tracks"]]')"
rpc sales_order.info "[\"$ORDER\"]";     check T4 "sales_order.info (after shipment)" "$(py 'r["state"]')/$(py 'r["status"]')"
rpc sales_order.list "[{\"customer_email\":\"ana.om.api@example.com\"}]"
check T5 "sales_order.list [{customer_email}] (by email)" "$(py '[o["increment_id"] for o in r]')"
rpc sales_order.list '[{"updated_at":{"from":"2000-01-01 00:00:00"}}]'
check T6 "sales_order.list [{updated_at:{from}}] (poll for changes)" "$(py 'len(r)') orders"

section "8. Cancel / refund"
rpc cart.create '[1]'; Q2=$(py 'r')
rpc cart_product.add "[$Q2, [{\"sku\":\"OM-004\",\"qty\":3}]]"
rpc cart_customer.set "[$Q2, {\"mode\":\"guest\",\"firstname\":\"Ana\",\"lastname\":\"Pop\",\"email\":\"ana.om.api@example.com\",\"website_id\":1,\"store_id\":1}]"
rpc cart_customer.addresses "[$Q2, [{\"mode\":\"shipping\",$ADDR},{\"mode\":\"billing\",$ADDR}]]"
rpc cart_shipping.method "[$Q2, \"flatrate_flatrate\"]"
rpc cart_payment.method "[$Q2, {\"method\":\"checkmo\"}]"
rpc cart.order "[$Q2]"; ORDER2=$(py 'r'); S1=$(stock)
rpc sales_order.cancel "[\"$ORDER2\"]"
check R1 "sales_order.cancel [order] (unpaid)" "$(py 'r') — order #$ORDER2 — stock ${S1}→$(stock)"
rpc sales_order_creditmemo.create "[\"$ORDER\", {\"shipping_amount\":0,\"adjustment_positive\":0,\"adjustment_negative\":0}, \"Refund by Breeze\", false, true]"
check R2 "sales_order_creditmemo.create [order, data, comment]" "credit memo #$(py 'r')"
rpc sales_order.info "[\"$ORDER\"]";     check R3 "sales_order.info (after refund)" "$(py 'r["state"]')/$(py 'r["status"]'), refunded $(py 'r.get("total_refunded")')"

printf '\n\033[1m%s passed, %s failed\033[0m   (test orders kept: %s, %s)\n' "$PASS" "$FAIL" "$ORDER" "$ORDER2"
echo "Webhooks: none in OpenMage core — poll sales_order.list [{updated_at:{from}}] (T6)."
[ "$FAIL" = 0 ]

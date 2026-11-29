#!/usr/bin/env bash
# Calls every Magento REST API that leonardo executors will need, and checks each answer.
#
#   ./api-tests.sh
#
# Admin calls use the admin bearer token from credentials.env; guest cart calls need no token.
# Creates test data (a customer, a cart rule + coupon, carts, orders) and keeps it. Safe to run again.

set -uo pipefail
cd "$(dirname "$0")"
[ -f credentials.env ] || { echo "credentials.env not found; run ./setup.sh first"; exit 1; }
# shellcheck disable=SC1091
source credentials.env
command -v python3 >/dev/null || { echo "python3 is needed to read the JSON answers"; exit 1; }

API="$MAGENTO_URL/rest/V1"
PASS=0; FAIL=0
BODY=$(mktemp); trap 'rm -f "$BODY"' EXIT

# call METHOD PATH [JSON] [admin|guest]  → $CODE, body in $BODY
call() {
  local method=$1 path=$2 data=${3:-} kind=${4:-admin}
  local args=(-sg -m 60 -o "$BODY" -w '%{http_code}' -X "$method" "$API$path")
  [ "$kind" = admin ] && args+=(-H "Authorization: Bearer $MAGENTO_ADMIN_TOKEN")
  [ -n "$data" ] && args+=(-H 'Content-Type: application/json' -d "$data")
  CODE=$(curl "${args[@]}" || echo 000)
}
py() { python3 -c "import json; d=json.load(open('$BODY')); print($1)" 2>/dev/null; }
check() {
  if [ "$CODE" = "$3" ]; then
    PASS=$((PASS + 1)); printf '\033[32m✔\033[0m %-4s %-64s → %s\n' "$1" "$2" "$4"
  else
    FAIL=$((FAIL + 1)); printf '\033[31m✘\033[0m %-4s %-64s → HTTP %s (want %s): %s\n' "$1" "$2" "$CODE" "$3" "$(head -c 250 "$BODY")"
  fi
}
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }
salable() { call GET "/inventory/get-product-salable-quantity/$1/1"; cat "$BODY"; }
order_state() { call GET "/orders/$1"; py 'd["state"]+"/"+d["status"]'; }

ADDR='{"firstname":"Ana","lastname":"Pop","street":["1 Test St"],"city":"Los Angeles","region_id":12,"region_code":"CA","region":"California","postcode":"90001","country_id":"US","telephone":"5550001111","email":"ana.mg.api@example.com"}'

# ---------------------------------------------------------------------------------------------
section "1. Store setup / onboarding"
call GET /store/storeConfigs
check S1 "GET /store/storeConfigs" 200 "currency $(py 'd[0]["base_currency_code"]'), locale $(py 'd[0]["locale"]'), url $(py 'd[0]["base_url"]')"
call GET /directory/currency
check S2 "GET /directory/currency" 200 "base $(py 'd["base_currency_code"]'), allowed $(py 'd["available_currency_codes"]')"
call GET /directory/countries/US
check S3 "GET /directory/countries/{iso} (regions)" 200 "$(py 'd["full_name_english"]'), $(py 'len(d.get("available_regions",[]))') regions"
call GET "/taxRates/search?searchCriteria[pageSize]=5"
check S4 "GET /taxRates/search" 200 "$(py 'd["total_count"]') tax rates"
call GET "/salesRules/search?searchCriteria[pageSize]=20"
check S5 "GET /salesRules/search (promotions)" 200 "$(py 'd["total_count"]') rules"

# ---------------------------------------------------------------------------------------------
section "2. Catalog sync"
call GET "/products?searchCriteria[pageSize]=50&searchCriteria[currentPage]=1"
check C1 "GET /products?searchCriteria[pageSize]&[currentPage]" 200 "$(py 'len(d["items"])') products, total $(py 'd["total_count"]')"
call GET "/products?searchCriteria[filter_groups][0][filters][0][field]=updated_at&searchCriteria[filter_groups][0][filters][0][value]=2000-01-01%2000:00:00&searchCriteria[filter_groups][0][filters][0][condition_type]=gteq"
check C2 "GET /products?…updated_at gteq {from} (incremental)" 200 "$(py 'd["total_count"]') changed products"
call GET /products/TEST-001
check C3 "GET /products/{sku}" 200 "$(py 'd["name"]'), price $(py 'd["price"]'), type $(py 'd["type_id"]'), status $(py 'd["status"]')"
call GET "/categories"
check C4 "GET /categories (tree)" 200 "$(py 'd["name"]') → $(py '[c["name"] for c in d["children_data"]]')"
call GET /stockItems/TEST-001
check C5 "GET /stockItems/{sku}" 200 "qty $(py 'd["qty"]'), in stock $(py 'd["is_in_stock"]')"
call GET /products/TEST-001/media
check C6 "GET /products/{sku}/media (images)" 200 "$(py 'len(d)') images"
call GET /configurable-products/TEST-001/children
check C7 "GET /configurable-products/{sku}/children (variants)" 200 "$(py 'len(d)') children (TEST-001 is a simple product; configurable products list their size/colour children here)"

# ---------------------------------------------------------------------------------------------
section "3. Live product data (search / price / stock before ordering)"
call GET "/products?searchCriteria[filter_groups][0][filters][0][field]=name&searchCriteria[filter_groups][0][filters][0][value]=%25Mug%25&searchCriteria[filter_groups][0][filters][0][condition_type]=like"
check P1 "GET /products?…name like %q%" 200 "$(py '[(p["sku"],p["name"]) for p in d["items"]]')"
call GET "/products?searchCriteria[filter_groups][0][filters][0][field]=sku&searchCriteria[filter_groups][0][filters][0][value]=TEST-001,TEST-004&searchCriteria[filter_groups][0][filters][0][condition_type]=in"
check P2 "GET /products?…sku in (a,b) (batch price)" 200 "$(py '[(p["sku"],p["price"]) for p in d["items"]]')"
call GET /stockStatuses/TEST-004
check P3 "GET /stockStatuses/{sku}" 200 "qty $(py 'd["qty"]'), status $(py 'd["stock_status"]')"
call GET /inventory/get-product-salable-quantity/TEST-004/1
check P4 "GET /inventory/get-product-salable-quantity/{sku}/{stockId}" 200 "salable $(cat "$BODY") (stock minus open orders)"
call GET /inventory/is-product-salable-for-requested-qty/TEST-004/1/3
check P5 "GET /inventory/is-product-salable-for-requested-qty/{sku}/{stock}/{qty}" 200 "can sell 3: $(py 'd["salable"]')"

# ---------------------------------------------------------------------------------------------
section "4. Customer (optional — guests can order)"
call GET "/customers/search?searchCriteria[filter_groups][0][filters][0][field]=email&searchCriteria[filter_groups][0][filters][0][value]=ana.mg.api@example.com"
CUST=$(py 'd["items"][0]["id"] if d["items"] else ""')
if [ -z "$CUST" ]; then
  call POST /customers "{\"customer\":{\"email\":\"ana.mg.api@example.com\",\"firstname\":\"Ana\",\"lastname\":\"Pop\",\"website_id\":1,\"addresses\":[{\"firstname\":\"Ana\",\"lastname\":\"Pop\",\"street\":[\"1 Test St\"],\"city\":\"Los Angeles\",\"region_id\":12,\"postcode\":\"90001\",\"country_id\":\"US\",\"telephone\":\"5550001111\",\"default_shipping\":true,\"default_billing\":true}]}}"
  check U1 "POST /customers" 200 "customer $(py 'd["id"]')"
  CUST=$(py 'd["id"]')
else
  CODE=200; check U1 "POST /customers" 200 "already exists: customer $CUST"
fi
call GET "/customers/search?searchCriteria[filter_groups][0][filters][0][field]=email&searchCriteria[filter_groups][0][filters][0][value]=ana.mg.api@example.com"
check U2 "GET /customers/search?…email" 200 "$(py '[(c["id"],c["email"]) for c in d["items"]]')"
call GET "/customers/$CUST"
check U3 "GET /customers/{id}" 200 "$(py 'd["email"]'), $(py 'len(d["addresses"])') addresses"

# ---------------------------------------------------------------------------------------------
section "5. Discounts"
call GET "/coupons/search?searchCriteria[filter_groups][0][filters][0][field]=code&searchCriteria[filter_groups][0][filters][0][value]=TEST10"
if [ "$(py 'd["total_count"]')" = 0 ]; then
  call POST /salesRules '{"rule":{"name":"Test 10% off","is_active":true,"website_ids":[1],"customer_group_ids":[0,1,2,3],"coupon_type":"SPECIFIC_COUPON","simple_action":"by_percent","discount_amount":10,"stop_rules_processing":false,"uses_per_coupon":0,"uses_per_customer":0}}'
  check D1 "POST /salesRules (10% rule)" 200 "rule $(py 'd["rule_id"]')"
  RULE=$(py 'd["rule_id"]')
  call POST /coupons "{\"coupon\":{\"rule_id\":$RULE,\"code\":\"TEST10\",\"is_primary\":true}}"
  check D2 "POST /coupons (code TEST10)" 200 "coupon $(py 'd["coupon_id"]') $(py 'd["code"]')"
else
  CODE=200; check D1 "POST /salesRules (10% rule)" 200 "already exists"
  CODE=200; check D2 "POST /coupons (code TEST10)" 200 "already exists"
fi
call GET "/coupons/search?searchCriteria[filter_groups][0][filters][0][field]=code&searchCriteria[filter_groups][0][filters][0][value]=TEST10"
check D3 "GET /coupons/search?…code (validate a code)" 200 "$(py '[(c["code"],c["rule_id"],c["times_used"]) for c in d["items"]]')"

# ---------------------------------------------------------------------------------------------
section "6. Guest cart (quote with real totals)"
call POST /guest-carts "" guest
CART=$(py 'd'); check K1 "POST /guest-carts" 200 "cart ${CART:0:12}…"
call POST "/guest-carts/$CART/items" "{\"cartItem\":{\"sku\":\"TEST-004\",\"qty\":2,\"quote_id\":\"$CART\"}}" guest
check K2 "POST /guest-carts/{id}/items" 200 "$(py 'd["sku"]') × $(py 'd["qty"]') @ $(py 'd["price"]')"
call POST "/guest-carts/$CART/items" "{\"cartItem\":{\"sku\":\"TEST-001\",\"qty\":1,\"quote_id\":\"$CART\"}}" guest
ITEM=$(py 'd["item_id"]'); check K3 "POST /guest-carts/{id}/items (another)" 200 "$(py 'd["sku"]') item $ITEM"
call PUT "/guest-carts/$CART/items/$ITEM" "{\"cartItem\":{\"qty\":2,\"quote_id\":\"$CART\"}}" guest
check K4 "PUT /guest-carts/{id}/items/{itemId} (change qty)" 200 "qty $(py 'd["qty"]')"
call GET "/guest-carts/$CART/items" "" guest
check K5 "GET /guest-carts/{id}/items" 200 "$(py '[(i["sku"],i["qty"]) for i in d]')"
call POST "/guest-carts/$CART/estimate-shipping-methods" "{\"address\":$ADDR}" guest
check K6 "POST /guest-carts/{id}/estimate-shipping-methods" 200 "$(py '[(m["carrier_code"]+"_"+m["method_code"],m["amount"]) for m in d]')"
call PUT "/guest-carts/$CART/coupons/TEST10" "" guest
check K7 "PUT /guest-carts/{id}/coupons/{code}" 200 "applied: $(cat "$BODY")"
call POST "/guest-carts/$CART/shipping-information" "{\"addressInformation\":{\"shipping_address\":$ADDR,\"billing_address\":$ADDR,\"shipping_carrier_code\":\"flatrate\",\"shipping_method_code\":\"flatrate\"}}" guest
check K8 "POST /guest-carts/{id}/shipping-information" 200 "payment methods $(py '[m["code"] for m in d["payment_methods"]]'), total $(py 'd["totals"]["grand_total"]')"
call GET "/guest-carts/$CART/totals" "" guest
check K9 "GET /guest-carts/{id}/totals (quote)" 200 "subtotal $(py 'd["subtotal"]'), discount $(py 'd["discount_amount"]'), shipping $(py 'd["shipping_amount"]'), tax $(py 'd["tax_amount"]'), TOTAL $(py 'd["grand_total"]') $(py 'd["quote_currency_code"]')"

# ---------------------------------------------------------------------------------------------
section "7. Cart → order → paid"
S0=$(salable TEST-004)
call POST "/guest-carts/$CART/payment-information" "{\"email\":\"ana.mg.api@example.com\",\"paymentMethod\":{\"method\":\"checkmo\"},\"billingAddress\":$ADDR}" guest
ORDER=$(py 'd'); check O1 "POST /guest-carts/{id}/payment-information (place order)" 200 "order id $ORDER — salable TEST-004 ${S0}→$(salable TEST-004)"
call GET "/orders/$ORDER"
INC=$(py 'd["increment_id"]')
check O2 "GET /orders/{id}" 200 "#$INC $(py 'd["state"]')/$(py 'd["status"]'), total $(py 'd["grand_total"]'), paid $(py 'd.get("total_paid") or 0')"
call POST "/order/$ORDER/invoice" '{"capture":true,"notify":true}'
check O3 "POST /order/{id}/invoice (paid: capture offline)" 200 "invoice $(py 'd') — order $(order_state "$ORDER")"
call POST "/orders/$ORDER/comments" '{"statusHistory":{"comment":"Payment received by Breeze, txn txn_mg_api","is_customer_notified":0,"is_visible_on_front":1,"parent_id":0}}'
check O4 "POST /orders/{id}/comments (note; is_customer_notified=1 emails the buyer)" 200 "$(cat "$BODY")"
call GET "/invoices?searchCriteria[filter_groups][0][filters][0][field]=order_id&searchCriteria[filter_groups][0][filters][0][value]=$ORDER"
check O5 "GET /invoices?…order_id" 200 "$(py '[(i["entity_id"],i["grand_total"],i["state"]) for i in d["items"]]')"

# ---------------------------------------------------------------------------------------------
section "8. Fulfilment / tracking"
call POST "/order/$ORDER/ship" '{"notify":true,"tracks":[{"track_number":"FC444555666","title":"FanCourier","carrier_code":"custom"}]}'
check T1 "POST /order/{id}/ship (shipment + tracking number)" 200 "shipment $(py 'd') — order $(order_state "$ORDER") — salable TEST-004 now $(salable TEST-004)"
call GET "/shipments?searchCriteria[filter_groups][0][filters][0][field]=order_id&searchCriteria[filter_groups][0][filters][0][value]=$ORDER"
check T2 "GET /shipments?…order_id (with tracks)" 200 "$(py '[[t["track_number"] for t in s["tracks"]] for s in d["items"]]')"
call GET "/orders?searchCriteria[filter_groups][0][filters][0][field]=increment_id&searchCriteria[filter_groups][0][filters][0][value]=$INC"
check T3 "GET /orders?…increment_id (by order number)" 200 "$(py '[(o["entity_id"],o["increment_id"],o["status"]) for o in d["items"]]')"
call GET "/orders?searchCriteria[filter_groups][0][filters][0][field]=customer_email&searchCriteria[filter_groups][0][filters][0][value]=ana.mg.api@example.com&searchCriteria[sortOrders][0][field]=entity_id&searchCriteria[sortOrders][0][direction]=DESC"
check T4 "GET /orders?…customer_email (by email)" 200 "$(py '[o["increment_id"] for o in d["items"]][:5]')"
call GET "/orders/$ORDER/comments"
check T5 "GET /orders/{id}/comments (timeline)" 200 "$(py '[(c["status"],(c["comment"] or "")[:30]) for c in d["items"]]')"
call GET "/orders?searchCriteria[filter_groups][0][filters][0][field]=updated_at&searchCriteria[filter_groups][0][filters][0][value]=2000-01-01%2000:00:00&searchCriteria[filter_groups][0][filters][0][condition_type]=gteq&searchCriteria[pageSize]=5&searchCriteria[sortOrders][0][field]=updated_at&searchCriteria[sortOrders][0][direction]=DESC"
check T6 "GET /orders?…updated_at gteq {from} (poll for changes)" 200 "$(py '[(o["increment_id"],o["status"]) for o in d["items"]]')"

# ---------------------------------------------------------------------------------------------
section "9. Cancel / refund"
call POST /guest-carts "" guest; C2=$(py 'd')
call POST "/guest-carts/$C2/items" "{\"cartItem\":{\"sku\":\"TEST-004\",\"qty\":3,\"quote_id\":\"$C2\"}}" guest
call POST "/guest-carts/$C2/shipping-information" "{\"addressInformation\":{\"shipping_address\":$ADDR,\"billing_address\":$ADDR,\"shipping_carrier_code\":\"flatrate\",\"shipping_method_code\":\"flatrate\"}}" guest
call POST "/guest-carts/$C2/payment-information" "{\"email\":\"ana.mg.api@example.com\",\"paymentMethod\":{\"method\":\"checkmo\"},\"billingAddress\":$ADDR}" guest
ORDER2=$(py 'd'); S1=$(salable TEST-004)
call POST "/orders/$ORDER2/cancel"
check R1 "POST /orders/{id}/cancel (unpaid order)" 200 "$(cat "$BODY") — order $(order_state "$ORDER2") — salable ${S1}→$(salable TEST-004)"
call POST "/order/$ORDER/refund" '{"items":[],"notify":true,"arguments":{"shipping_amount":0,"adjustment_positive":0,"adjustment_negative":0}}'
check R2 "POST /order/{id}/refund (credit memo, offline)" 200 "credit memo $(py 'd') — order $(order_state "$ORDER")"
call GET "/creditmemos?searchCriteria[filter_groups][0][filters][0][field]=order_id&searchCriteria[filter_groups][0][filters][0][value]=$ORDER"
check R3 "GET /creditmemos?…order_id" 200 "$(py '[(c["entity_id"],c["grand_total"]) for c in d["items"]]')"

printf '\n\033[1m%s passed, %s failed\033[0m   (test orders kept: %s, %s)\n' "$PASS" "$FAIL" "$ORDER" "$ORDER2"
echo "Webhooks: none in Magento Open Source — poll /orders?…updated_at (T6)."
[ "$FAIL" = 0 ]

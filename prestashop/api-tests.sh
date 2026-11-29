#!/usr/bin/env bash
# Calls every PrestaShop webservice API that leonardo executors will need, and checks each answer.
#
#   ./api-tests.sh
#
# Reads are JSON (output_format=JSON). Writes send XML bodies (PrestaShop's webservice only accepts XML).
# Creates test data (a customer, an address, carts, orders) and keeps it. Safe to run again.
# One-time store setup it relies on (done in section 1 if missing): an "Awaiting Breeze payment"
# order status set as PS_OS_WS_PAYMENT, so orders created through the API wait for leonardo's payment.

set -uo pipefail
cd "$(dirname "$0")"
[ -f credentials.env ] || { echo "credentials.env not found; run ./setup.sh first"; exit 1; }
# shellcheck disable=SC1091
source credentials.env
command -v python3 >/dev/null || { echo "python3 is needed to read the JSON answers"; exit 1; }

API="$PRESTA_URL/api"
KEY="ws_key=$PRESTA_WS_KEY&output_format=JSON"
PASS=0; FAIL=0
BODY=$(mktemp); trap 'rm -f "$BODY"' EXIT

# call METHOD PATH [XML] [extra query]  → $CODE, body in $BODY
call() {
  local method=$1 path=$2 xml=${3:-} extra=${4:-} sep='?'
  [[ $path == *\?* ]] && sep='&'
  local args=(-sg -m 60 -o "$BODY" -w '%{http_code}' -X "$method" "$API/$path$sep$KEY${extra:+&$extra}")
  [ -n "$xml" ] && args+=(-H 'Content-Type: application/xml' --data-binary "$xml")
  CODE=$(curl "${args[@]}" || echo 000)
}
py() { python3 -c "import json; d=json.load(open('$BODY')); print($1)" 2>/dev/null; }
check() {   # check ID "what" EXPECTED_CODE "summary"
  if [ "$CODE" = "$3" ]; then
    PASS=$((PASS + 1)); printf '\033[32m✔\033[0m %-4s %-62s → %s\n' "$1" "$2" "$4"
  else
    FAIL=$((FAIL + 1)); printf '\033[31m✘\033[0m %-4s %-62s → HTTP %s (want %s): %s\n' "$1" "$2" "$CODE" "$3" "$(head -c 250 "$BODY")"
  fi
}
section() { printf '\n\033[1m%s\033[0m\n' "$1"; }
status_change() {   # status_change ORDER STATE  (sendemail=1 so the buyer is told, as a real store would)
  call POST order_histories "<prestashop><order_history><id_order>$1</id_order><id_order_state>$2</id_order_state></order_history></prestashop>" sendemail=1
  # A store that can't send mail answers 201 with a PHP mail warning instead of JSON; the status still changes.
}
order_state() { call GET "orders/$1"; py 'd["order"]["current_state"]'; }
stock() { call GET "stock_availables?display=[quantity]&filter[id_product]=$1&filter[id_product_attribute]=${2:-0}"; py 'd["stock_availables"][0]["quantity"]'; }

# ---------------------------------------------------------------------------------------------
section "1. Store setup / onboarding"
call GET "configurations?display=[name,value]&filter[name]=[PS_CURRENCY_DEFAULT|PS_COUNTRY_DEFAULT|PS_LANG_DEFAULT|PS_OS_WS_PAYMENT]"
check S1 "GET configurations?filter[name]=[…] (defaults)" 200 "$(py '{c["name"]:c["value"] for c in d["configurations"]}')"
call GET "currencies?display=[id,iso_code,active]"
check S2 "GET currencies" 200 "$(py '[(c["id"],c["iso_code"]) for c in d["currencies"]]')"
call GET "countries?display=[id,iso_code,contains_states,need_zip_code]&filter[iso_code]=RO"
check S3 "GET countries?filter[iso_code]=RO" 200 "$(py 'd["countries"]')"
RO=$(py 'd["countries"][0]["id"]')
call GET "states?display=[id,iso_code,name]&filter[id_country]=$RO&filter[iso_code]=CJ"
check S4 "GET states?filter[id_country]=…&filter[iso_code]=CJ" 200 "$(py 'd["states"]')"
CJ=$(py 'd["states"][0]["id"]')
call GET "carriers?display=[id,id_reference,name,active,is_free]&filter[deleted]=0&filter[active]=1"
check S5 "GET carriers?filter[active]=1" 200 "$(py '[(c["id"],c["name"],"free" if c["is_free"]=="1" else "paid") for c in d["carriers"]]')"
CARRIER=$(py '[c["id"] for c in d["carriers"] if c["is_free"]=="0"][0]')
call GET "order_states?display=[id,name,paid,shipped,delivery,logable]"
check S6 "GET order_states" 200 "$(py 'len(d["order_states"])') statuses"
AWAIT=$(py '[s["id"] for s in d["order_states"] if any(n["value"]=="Awaiting Breeze payment" for n in s["name"])][0] if d else ""')
if [ -z "$AWAIT" ]; then
  call POST order_states '<prestashop><order_state><name><language id="1">Awaiting Breeze payment</language><language id="2">Se asteapta plata Breeze</language></name><template><language id="1"></language><language id="2"></language></template><send_email>0</send_email><logable>0</logable><paid>0</paid><invoice>0</invoice><shipped>0</shipped><delivery>0</delivery><hidden>0</hidden><color>#4169E1</color><unremovable>0</unremovable><module_name></module_name></order_state></prestashop>'
  check S7 "POST order_states ('Awaiting Breeze payment', not paid)" 201 "status $(py 'd["order_state"]["id"]')"
  AWAIT=$(py 'd["order_state"]["id"]')
else
  CODE=200; check S7 "POST order_states ('Awaiting Breeze payment', not paid)" 200 "already exists: status $AWAIT"
fi
call GET "configurations?display=[id,value]&filter[name]=PS_OS_WS_PAYMENT"
CFG=$(py 'd["configurations"][0]["id"]')
call PUT "configurations/$CFG" "<prestashop><configuration><id>$CFG</id><name>PS_OS_WS_PAYMENT</name><value>$AWAIT</value></configuration></prestashop>"
check S8 "PUT configurations/{id} (PS_OS_WS_PAYMENT = awaiting status)" 200 "API orders start in status $(py 'd["configuration"]["value"]')"

# ---------------------------------------------------------------------------------------------
section "2. Catalog sync"
call GET "products?display=full&limit=0,50"
check C1 "GET products?display=full&limit={offset},{count}" 200 "$(py 'len(d["products"])') products (with names, prices, combination ids, categories)"
call GET "products?display=[id,reference,date_upd]&filter[date_upd]=[2000-01-01%2000:00:00,2099-01-01%2000:00:00]&date=1&limit=0,50"
check C2 "GET products?filter[date_upd]=[from,to]&date=1 (incremental)" 200 "$(py 'len(d["products"])') changed products"
call GET "combinations?display=[id,id_product,reference,price,default_on]&filter[id_product]=1"
check C3 "GET combinations?filter[id_product]={id} (variants)" 200 "$(py '[(c["id"],c["reference"],c["price"]) for c in d["combinations"]][:4]')"
COMBO=$(py 'd["combinations"][0]["id"]')
call GET "combinations/$COMBO"
check C4 "GET combinations/{id} (variant option values)" 200 "option values $(py '[o["id"] for o in d["combination"]["associations"]["product_option_values"]]')"
call GET "product_option_values?display=[id,id_attribute_group,name]&limit=0,6"
check C5 "GET product_option_values (size/colour names)" 200 "$(py '[(o["id"],o["name"][0]["value"]) for o in d["product_option_values"]]')"
call GET "stock_availables?display=[id_product,id_product_attribute,quantity]&filter[id_product]=1"
check C6 "GET stock_availables?filter[id_product]={id}" 200 "$(py '[(s["id_product_attribute"],s["quantity"]) for s in d["stock_availables"]][:4]')"
call GET "categories?display=[id,id_parent,name,active]"
check C7 "GET categories" 200 "$(py 'len(d["categories"])') categories"
call GET "specific_prices?display=[id,id_product,reduction,reduction_type]&filter[id_product]=1"
check C8 "GET specific_prices?filter[id_product]={id} (sale prices)" 200 "$(py 'd.get("specific_prices", [])')"
# The image list only works as XML (PrestaShop's JSON output breaks on it).
CODE=$(curl -sg -m 60 -o "$BODY" -w '%{http_code}' "$API/images/products/1?ws_key=$PRESTA_WS_KEY" || echo 000)
check C9 "GET images/products/{id} (XML only)" 200 "$(grep -o 'images/products/1/[0-9]*' "$BODY" | sort -u | wc -l | tr -d ' ') images; file: $API/images/products/1/{image_id}"

# ---------------------------------------------------------------------------------------------
section "3. Live product data (search / price / stock before ordering)"
call GET "products?display=[id,name,reference,price]&filter[name]=%[mug]%"
check P1 "GET products?filter[name]=%[q]% (search by name)" 200 "$(py '[(p["id"],p["name"][0]["value"]) for p in d["products"]]')"
call GET "products?display=[id,name]&filter[reference]=demo_1"
check P2 "GET products?filter[reference]={sku}" 200 "$(py '[(p["id"],p["name"][0]["value"]) for p in d["products"]]')"
call GET "products?display=[id,price,active]&filter[id]=[1|3]"
check P3 "GET products?filter[id]=[id1|id2] (batch price)" 200 "$(py '[(p["id"],p["price"]) for p in d["products"]]')"
call GET "stock_availables?display=[id_product,id_product_attribute,quantity]&filter[id_product]=[1|3]"
check P4 "GET stock_availables?filter[id_product]=[id1|id2] (batch stock)" 200 "$(py 'len(d["stock_availables"])') stock rows"

# ---------------------------------------------------------------------------------------------
section "4. Customer + address"
EMAIL=ana.ps.api@example.com
call GET "customers?display=[id,email]&filter[email]=$EMAIL"
CU=$(py 'd["customers"][0]["id"] if d.get("customers") else ""')
if [ -z "$CU" ]; then
  call POST customers "<prestashop><customer><lastname>Pop</lastname><firstname>Ana</firstname><email>$EMAIL</email><passwd>Test12345!</passwd><active>1</active><id_default_group>3</id_default_group><associations><groups><group><id>3</id></group></groups></associations></customer></prestashop>"
  check U1 "POST customers" 201 "customer $(py 'd["customer"]["id"]')"
  CU=$(py 'd["customer"]["id"]')
else
  CODE=200; check U1 "POST customers" 200 "already exists: customer $CU"
fi
call GET "customers?display=[id,email,firstname]&filter[email]=$EMAIL"
check U2 "GET customers?filter[email]=…" 200 "$(py 'd["customers"]')"
call POST addresses "<prestashop><address><id_customer>$CU</id_customer><id_country>$RO</id_country><id_state>$CJ</id_state><alias>Home</alias><lastname>Pop</lastname><firstname>Ana</firstname><address1>Str. Test 1</address1><city>Cluj-Napoca</city><postcode>400000</postcode><phone>0755555555</phone></address></prestashop>"
check U3 "POST addresses" 201 "address $(py 'd["address"]["id"]')"
AD=$(py 'd["address"]["id"]')
call GET "addresses?display=[id,id_customer,city]&filter[id_customer]=$CU"
check U4 "GET addresses?filter[id_customer]={id}" 200 "$(py 'len(d["addresses"])') addresses"

# ---------------------------------------------------------------------------------------------
section "5. Discounts"
call GET "cart_rules?display=[id,code,reduction_percent,reduction_amount,active]&limit=0,10"
check D1 "GET cart_rules (coupons)" 200 "$(py 'd.get("cart_rules", [])')"
echo "      note: the cart API only takes product rows — a coupon code can't be attached to a cart through the API"

# ---------------------------------------------------------------------------------------------
section "6. Cart"
ROWS="<cart_row><id_product>3</id_product><id_product_attribute>0</id_product_attribute><id_address_delivery>$AD</id_address_delivery><quantity>2</quantity></cart_row><cart_row><id_product>1</id_product><id_product_attribute>$COMBO</id_product_attribute><id_address_delivery>$AD</id_address_delivery><quantity>1</quantity></cart_row>"
cart_xml() { echo "<prestashop><cart>${1:+<id>$1</id>}<id_currency>1</id_currency><id_lang>1</id_lang><id_customer>$CU</id_customer><id_address_delivery>$AD</id_address_delivery><id_address_invoice>$AD</id_address_invoice><id_carrier>$CARRIER</id_carrier><id_shop>1</id_shop><id_shop_group>1</id_shop_group><associations><cart_rows>$2</cart_rows></associations></cart></prestashop>"; }
call POST carts "$(cart_xml '' "<cart_row><id_product>3</id_product><id_product_attribute>0</id_product_attribute><id_address_delivery>$AD</id_address_delivery><quantity>1</quantity></cart_row>")"
check K1 "POST carts (customer, address, carrier, rows)" 201 "cart $(py 'd["cart"]["id"]') — no totals in the answer"
CART=$(py 'd["cart"]["id"]')
call PUT "carts/$CART" "$(cart_xml "$CART" "$ROWS")"
check K2 "PUT carts/{id} (replace rows: 2 × product 3 + 1 × variant)" 200 "$(py '[(r["id_product"],r["id_product_attribute"],r["quantity"]) for r in d["cart"]["associations"]["cart_rows"]]')"
call GET "carts/$CART"
check K3 "GET carts/{id}" 200 "rows $(py 'len(d["cart"]["associations"]["cart_rows"])'), carrier $(py 'd["cart"]["id_carrier"]')"

# ---------------------------------------------------------------------------------------------
section "7. Cart → order → payment"
S0=$(stock 3)
call POST orders "<prestashop><order><id_address_delivery>$AD</id_address_delivery><id_address_invoice>$AD</id_address_invoice><id_cart>$CART</id_cart><id_currency>1</id_currency><id_lang>1</id_lang><id_customer>$CU</id_customer><id_carrier>$CARRIER</id_carrier><module>ps_wirepayment</module><payment>Breeze</payment><total_paid>0</total_paid><total_paid_real>0</total_paid_real><total_products>0</total_products><total_products_wt>0</total_products_wt><conversion_rate>1</conversion_rate></order></prestashop>"
check O1 "POST orders (from cart; starts 'Awaiting Breeze payment')" 201 "order $(py 'd["order"]["id"]')"
ORDER=$(py 'd["order"]["id"]')
call GET "orders/$ORDER"
check O2 "GET orders/{id} (total to charge)" 200 "$(py 'd["order"]["reference"]') status $(py 'd["order"]["current_state"]'), TOTAL $(py 'd["order"]["total_paid_tax_incl"]') (products $(py 'd["order"]["total_products_wt"]'), shipping $(py 'd["order"]["total_shipping"]'), tax $(py 'round(float(d["order"]["total_paid_tax_incl"])-float(d["order"]["total_paid_tax_excl"]),2)')) — stock ${S0}→$(stock 3)"
REF=$(call GET "orders/$ORDER" && py 'd["order"]["reference"]')
status_change "$ORDER" 2
CODE=$([ "$(order_state "$ORDER")" = 2 ] && echo 201 || echo "$CODE")
check O3 "POST order_histories (status 2 'Payment accepted')" 201 "status $(order_state "$ORDER")"
call GET "order_payments?display=[id,amount,payment_method,transaction_id]&filter[order_reference]=$REF"
PAY=$(py 'd["order_payments"][0]["id"]')
call PATCH "order_payments/$PAY" "<prestashop><order_payment><id>$PAY</id><transaction_id>txn_ps_api</transaction_id><payment_method>Breeze</payment_method></order_payment></prestashop>"
check O4 "PATCH order_payments/{id} (transaction id)" 200 "$(py 'd["order_payment"]["amount"]') paid, txn $(py 'd["order_payment"]["transaction_id"]')"
call POST customer_threads "<prestashop><customer_thread><id_lang>1</id_lang><id_shop>1</id_shop><id_customer>$CU</id_customer><id_order>$ORDER</id_order><id_contact>0</id_contact><email>$EMAIL</email><token>t$ORDER</token><status>open</status></customer_thread></prestashop>"
check O5 "POST customer_threads (conversation on the order)" 201 "thread $(py 'd["customer_thread"]["id"]')"
THREAD=$(py 'd["customer_thread"]["id"]')
call POST customer_messages "<prestashop><customer_message><id_customer_thread>$THREAD</id_customer_thread><id_employee>1</id_employee><message>Payment received by Breeze (txn_ps_api). Thank you!</message><private>0</private></customer_message></prestashop>"
check O6 "POST customer_messages (message on the order)" 201 "message $(py 'd["customer_message"]["id"]')"

# ---------------------------------------------------------------------------------------------
section "8. Fulfilment / tracking"
call GET "order_carriers?display=[id,id_carrier,tracking_number]&filter[id_order]=$ORDER"
OC=$(py 'd["order_carriers"][0]["id"]')
call PATCH "order_carriers/$OC" "<prestashop><order_carrier><id>$OC</id><tracking_number>FC555666777</tracking_number></order_carrier></prestashop>"
check T1 "PATCH order_carriers/{id} (tracking number)" 200 "tracking $(py 'd["order_carrier"]["tracking_number"]')"
status_change "$ORDER" 4
CODE=$([ "$(order_state "$ORDER")" = 4 ] && echo 201 || echo "$CODE")
check T2 "POST order_histories (status 4 'Shipped')" 201 "status $(order_state "$ORDER")"
status_change "$ORDER" 5
CODE=$([ "$(order_state "$ORDER")" = 5 ] && echo 201 || echo "$CODE")
check T3 "POST order_histories (status 5 'Delivered')" 201 "status $(order_state "$ORDER")"
call GET "orders?display=[id,reference,current_state,total_paid]&filter[reference]=$REF"
check T4 "GET orders?filter[reference]={ref}" 200 "$(py 'd["orders"]')"
call GET "orders?display=[id,reference,current_state]&filter[id_customer]=$CU&sort=[id_DESC]&limit=0,5"
check T5 "GET orders?filter[id_customer]={id} (by email → customer → orders)" 200 "$(py '[o["id"] for o in d["orders"]]')"
call GET "addresses?display=[id,id_customer]&filter[phone]=0755555555"
check T6 "GET addresses?filter[phone]=… (by phone → customer)" 200 "customers $(py 'sorted({a["id_customer"] for a in d["addresses"]})')"
call GET "order_histories?display=[id_order_state,date_add]&filter[id_order]=$ORDER&sort=[id_ASC]"
check T7 "GET order_histories?filter[id_order]={id} (timeline)" 200 "$(py '[h["id_order_state"] for h in d["order_histories"]]')"
call GET "orders?display=[id,current_state,date_upd]&filter[date_upd]=[2000-01-01%2000:00:00,2099-01-01%2000:00:00]&date=1&sort=[date_upd_DESC]&limit=0,5"
check T8 "GET orders?filter[date_upd]=[from,to]&date=1 (poll for changes)" 200 "$(py '[(o["id"],o["current_state"]) for o in d["orders"]]')"

# ---------------------------------------------------------------------------------------------
section "9. Cancel / refund"
call POST carts "$(cart_xml '' "<cart_row><id_product>3</id_product><id_product_attribute>0</id_product_attribute><id_address_delivery>$AD</id_address_delivery><quantity>3</quantity></cart_row>")"
C2=$(py 'd["cart"]["id"]')
call POST orders "<prestashop><order><id_address_delivery>$AD</id_address_delivery><id_address_invoice>$AD</id_address_invoice><id_cart>$C2</id_cart><id_currency>1</id_currency><id_lang>1</id_lang><id_customer>$CU</id_customer><id_carrier>$CARRIER</id_carrier><module>ps_wirepayment</module><payment>Breeze</payment><total_paid>0</total_paid><total_paid_real>0</total_paid_real><total_products>0</total_products><total_products_wt>0</total_products_wt><conversion_rate>1</conversion_rate></order></prestashop>"
ORDER2=$(py 'd["order"]["id"]'); S1=$(stock 3)
status_change "$ORDER2" 6
CODE=$([ "$(order_state "$ORDER2")" = 6 ] && echo 201 || echo "$CODE")
check R1 "POST order_histories (status 6 'Canceled', payment failed)" 201 "order $ORDER2 cancelled — stock ${S1}→$(stock 3) (restocked)"
call POST order_slip "<prestashop><order_slip><id_customer>$CU</id_customer><id_order>$ORDER</id_order><conversion_rate>1</conversion_rate><total_products_tax_excl>10</total_products_tax_excl><total_products_tax_incl>10</total_products_tax_incl><total_shipping_tax_excl>0</total_shipping_tax_excl><total_shipping_tax_incl>0</total_shipping_tax_incl><amount>10</amount><shipping_cost>0</shipping_cost><shipping_cost_amount>0</shipping_cost_amount><partial>1</partial></order_slip></prestashop>"
check R2 "POST order_slip (credit slip = refund record)" 201 "slip $(py 'd["order_slip"]["id"]') for 10.00"
status_change "$ORDER" 7
CODE=$([ "$(order_state "$ORDER")" = 7 ] && echo 201 || echo "$CODE")
check R3 "POST order_histories (status 7 'Refunded')" 201 "status $(order_state "$ORDER")"
call GET "order_slip?display=[id,id_order,amount]&filter[id_order]=$ORDER"
check R4 "GET order_slip?filter[id_order]={id}" 200 "$(py 'd["order_slips"]')"

printf '\n\033[1m%s passed, %s failed\033[0m   (test orders kept: %s, %s)\n' "$PASS" "$FAIL" "$ORDER" "$ORDER2"
echo "Webhooks: PrestaShop core has none — poll orders?filter[date_upd] (T8) or install a webhook module."
[ "$FAIL" = 0 ]

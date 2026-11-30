#!/usr/bin/env bash
# The guest cart → order flow through Magento's GraphQL API (no login needed).
#
#   ./graphql-tests.sh
#
# Why GraphQL: Adobe Commerce as a Cloud Service (SaaS) has no customer/guest REST APIs
# ("/V1/guest-carts/..."), only GraphQL. GraphQL exists on Magento 2.3+, Open Source, Mage-OS,
# Adobe Commerce PaaS and SaaS, so one set of cart executors works on all of them.
# After the order, admin actions (invoice, ship, refund, lookup) use REST: see api-tests.sh.

set -uo pipefail
cd "$(dirname "$0")"
# shellcheck disable=SC1091
source credentials.env
GQL="$MAGENTO_URL/graphql"
PASS=0; FAIL=0
BODY=$(mktemp); trap 'rm -f "$BODY"' EXIT

# gql 'QUERY' → $CODE, answer in $BODY. Variables are inlined by the caller.
gql() {
  local payload
  payload=$(python3 -c 'import json,sys; print(json.dumps({"query": sys.argv[1]}))' "$1")
  CODE=$(curl -s -m 60 -o "$BODY" -w '%{http_code}' -X POST "$GQL" -H 'Content-Type: application/json' \
         -H 'Store: default' -d "$payload" || echo 000)
}
py() { python3 -c "import json; d=json.load(open('$BODY')); print($1)" 2>/dev/null; }
check() {   # check ID "what" "summary"  — passes when HTTP 200 and no GraphQL errors
  if [ "$CODE" = 200 ] && [ "$(py '"errors" in d')" = False ]; then
    PASS=$((PASS + 1)); printf '\033[32m✔\033[0m %-4s %-58s → %s\n' "$1" "$2" "$3"
  else
    FAIL=$((FAIL + 1)); printf '\033[31m✘\033[0m %-4s %-58s → HTTP %s: %s\n' "$1" "$2" "$CODE" "$(head -c 300 "$BODY")"
  fi
}
ADDR='{ firstname: "Ana", lastname: "Pop", street: ["1 Test St"], city: "Los Angeles", region: "CA", region_id: 12, postcode: "90001", country_code: "US", telephone: "5550001111", save_in_address_book: false }'

printf '\n\033[1mCatalog (storefront GraphQL)\033[0m\n'
gql '{ products(search: "mug", pageSize: 5) { total_count items { sku name stock_status price_range { minimum_price { final_price { value currency } } } } } }'
check G1 "query products(search) (price + stock)" "$(py '[(p["sku"],p["name"],p["price_range"]["minimum_price"]["final_price"]["value"],p["stock_status"]) for p in d["data"]["products"]["items"]]')"
gql '{ products(filter: { sku: { in: ["TEST-001","TEST-004"] } }) { items { sku name __typename } } }'
check G2 "query products(filter sku in) (batch)" "$(py '[(p["sku"],p["__typename"]) for p in d["data"]["products"]["items"]]')"

printf '\n\033[1mGuest cart\033[0m\n'
gql 'mutation { createGuestCart { cart { id } } }'
check G3 "mutation createGuestCart (2.4.7+; older: createEmptyCart)" "cart $(py 'd["data"]["createGuestCart"]["cart"]["id"][:12]')…"
CART=$(py 'd["data"]["createGuestCart"]["cart"]["id"]')
gql "mutation { addProductsToCart(cartId: \"$CART\", cartItems: [{ sku: \"TEST-004\", quantity: 2 }, { sku: \"TEST-001\", quantity: 1 }]) { cart { items { uid product { sku } quantity } } user_errors { code message } } }"
check G4 "mutation addProductsToCart (2.4.0+)" "$(py '[(i["product"]["sku"],i["quantity"]) for i in d["data"]["addProductsToCart"]["cart"]["items"]]') errors $(py 'd["data"]["addProductsToCart"]["user_errors"]')"
gql "mutation { setGuestEmailOnCart(input: { cart_id: \"$CART\", email: \"ana.gql@example.com\" }) { cart { email } } }"
check G5 "mutation setGuestEmailOnCart" "$(py 'd["data"]["setGuestEmailOnCart"]["cart"]["email"]')"
gql "mutation { setShippingAddressesOnCart(input: { cart_id: \"$CART\", shipping_addresses: [{ address: $ADDR }] }) { cart { shipping_addresses { available_shipping_methods { carrier_code method_code amount { value } } } } } }"
check G6 "mutation setShippingAddressesOnCart (→ shipping options)" "$(py '[(m["carrier_code"]+"_"+m["method_code"],m["amount"]["value"]) for m in d["data"]["setShippingAddressesOnCart"]["cart"]["shipping_addresses"][0]["available_shipping_methods"]]')"
gql "mutation { setBillingAddressOnCart(input: { cart_id: \"$CART\", billing_address: { address: $ADDR } }) { cart { billing_address { city } } } }"
check G7 "mutation setBillingAddressOnCart" "$(py 'd["data"]["setBillingAddressOnCart"]["cart"]["billing_address"]["city"]')"
gql "mutation { setShippingMethodsOnCart(input: { cart_id: \"$CART\", shipping_methods: [{ carrier_code: \"flatrate\", method_code: \"flatrate\" }] }) { cart { shipping_addresses { selected_shipping_method { carrier_code amount { value } } } } } }"
check G8 "mutation setShippingMethodsOnCart" "$(py 'd["data"]["setShippingMethodsOnCart"]["cart"]["shipping_addresses"][0]["selected_shipping_method"]')"
gql "mutation { applyCouponToCart(input: { cart_id: \"$CART\", coupon_code: \"TEST10\" }) { cart { applied_coupons { code } } } }"
check G9 "mutation applyCouponToCart" "$(py 'd["data"]["applyCouponToCart"]["cart"]["applied_coupons"]')"
gql "{ cart(cart_id: \"$CART\") { available_payment_methods { code title } prices { subtotal_excluding_tax { value } discounts { amount { value } } applied_taxes { amount { value } } grand_total { value currency } } shipping_addresses { selected_shipping_method { amount { value } } } } }"
check G10 "query cart (quote: subtotal, discount, shipping, tax, total)" "subtotal $(py 'd["data"]["cart"]["prices"]["subtotal_excluding_tax"]["value"]'), discount $(py 'sum(x["amount"]["value"] for x in (d["data"]["cart"]["prices"]["discounts"] or []))'), shipping $(py 'd["data"]["cart"]["shipping_addresses"][0]["selected_shipping_method"]["amount"]["value"]'), TOTAL $(py 'd["data"]["cart"]["prices"]["grand_total"]["value"]') $(py 'd["data"]["cart"]["prices"]["grand_total"]["currency"]'); payment methods $(py '[m["code"] for m in d["data"]["cart"]["available_payment_methods"]]')"
gql "mutation { setPaymentMethodOnCart(input: { cart_id: \"$CART\", payment_method: { code: \"checkmo\" } }) { cart { selected_payment_method { code } } } }"
check G11 "mutation setPaymentMethodOnCart" "$(py 'd["data"]["setPaymentMethodOnCart"]["cart"]["selected_payment_method"]["code"]')"
gql "mutation { placeOrder(input: { cart_id: \"$CART\" }) { orderV2 { number token } errors { code message } } }"
check G12 "mutation placeOrder (orderV2: 2.4.7+; older: order { order_number })" "order #$(py 'd["data"]["placeOrder"]["orderV2"]["number"]') errors $(py 'd["data"]["placeOrder"]["errors"]')"
NUM=$(py 'd["data"]["placeOrder"]["orderV2"]["number"]')

printf '\n\033[1mAfter the order: admin REST (as in api-tests.sh)\033[0m\n'
CODE=$(curl -sg -m 60 -o "$BODY" -w '%{http_code}' -H "Authorization: Bearer $MAGENTO_ADMIN_TOKEN" \
  "$MAGENTO_URL/rest/V1/orders?searchCriteria[filter_groups][0][filters][0][field]=increment_id&searchCriteria[filter_groups][0][filters][0][value]=$NUM")
if [ "$CODE" = 200 ]; then PASS=$((PASS + 1)); printf '\033[32m✔\033[0m %-4s %-58s → %s\n' R1 "GET /rest/V1/orders?…increment_id=$NUM" "$(py '[(o["entity_id"],o["status"],o["grand_total"],o["customer_email"]) for o in d["items"]]')"
else FAIL=$((FAIL + 1)); printf '\033[31m✘\033[0m R1 order lookup HTTP %s\n' "$CODE"; fi

printf '\n\033[1m%s passed, %s failed\033[0m\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

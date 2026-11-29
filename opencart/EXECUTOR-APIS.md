# OpenCart APIs for leonardo executors

What leonardo can do with an OpenCart store through OpenCart's own API **without vayu**, and what it can't. Each row is one call.

Every call was tested against the local store by [`api-tests.py`](api-tests.py): **29/29 passed** (OpenCart 4.1.0.4).

## ⚠️ Two blockers first
1. **Executors can't sign OpenCart calls today.** Every call needs `signature = base64(HMAC-SHA1(api_key, route⏎call⏎username⏎host⏎/⏎store_id⏎language⏎currency⏎md5(form body)⏎time⏎))`, with `time` within ±450 s of the store's clock. Temple has no `md5`, `hmac` or "current time" function, and wire-jack only supports `bearer` / `basic` auth. Options:
   - add an **`opencart` signing scheme to wire-jack** (or `hmac_sha1`, `md5`, `now` functions to Temple): a code change in those libraries, after which every call below works as an executor;
   - or install a REST-API extension on the merchant's store (token auth);
   - or ship a small **Breeze OpenCart extension** with simple token-auth JSON endpoints, like the Breeze WordPress plugin vayu used.
2. **The API only creates and updates orders.** It only allows `route=api/order` (and `api/subscription`). There is **no API to read products, stock, customers or orders.** Catalog sync, "where's my order" and order search need one of: the store's database, a product export (CSV) for catalog import, or the same extension as above.

Also: OpenCart checks the **caller's IP** against the API user's list (System → Users → API → IP Addresses). leonardo's outbound IP must be added for every merchant.

## How the API works
- **One endpoint:** `POST {base_url}/index.php?route=api/order&call={call}&username={api_user}&store_id=0&language=en-gb&currency={CUR}&time={unix}&signature={sig}`
- **Stateless:** every call POSTs the **whole order** as form fields. OpenCart rebuilds the cart from them and answers with `products` + `totals` (or `error`).
- **Body:** `application/x-www-form-urlencoded`. Nested fields: `product[0][product_id]=40&product[0][quantity]=2&product[0][option][226]=15`. The signature covers `md5` of exactly this body, as PHP's `http_build_query` rebuilds it (same key order, `+` for spaces).
- **Money:** numbers in the store currency, e.g. `338.16`.

## Shared executor state (set once per merchant)
| Key | Type | Example |
|---|---|---|
| `base_url` | plain | `https://shop.example.ro` |
| `api_username` | plain | `Default` |
| `api_key` | **secret** | 256-character key (System → Users → API) |
| `language`, `currency`, `store_id` | plain | `en-gb`, `RON`, `0` |
| `status_pending`, `status_paid`, `status_shipped`, `status_complete`, `status_canceled`, `status_refunded` | plain | `1, 2, 3, 5, 7, 11` (from the store; ids differ per store) |

## Form fields every order call carries
| Group | Fields |
|---|---|
| Customer | `customer_id` (0 = guest), `customer_group_id`, `firstname`, `lastname`, `email`, `telephone` |
| Products | `product[i][product_id]`, `product[i][quantity]`, `product[i][option][{product_option_id}]={product_option_value_id}` (variants: size, colour, …) |
| Payment address | `payment_firstname`, `payment_lastname`, `payment_address_1`, `payment_city`, `payment_postcode`, `payment_country_id`, `payment_zone_id` (+ `payment_address_id`, `payment_company`, `payment_address_2`) |
| Shipping address | same with the `shipping_` prefix |
| Shipping method | `shipping_method[name]`, `[code]`, `[cost]`, `[tax_class_id]` (one of the options from `shipping_methods`) |
| Payment method | `payment_method[name]`, `[code]` (one of the options from `payment_methods`) |
| Optional | `coupon`, `comment`, `affiliate_id` |

## Calls
| Executor | `call=` | Sends | Returns | Test |
|---|---|---|---|---|
| `oc-validate-customer` | `customer` | customer fields | success / field errors | U1 |
| `oc-quote` | `cart` | customer + products (+ addresses, methods, `coupon`) | **products + totals** (`sub_total`, `shipping`, `coupon`, `tax`, `total`). A missing required option returns a field error. | Q1, Q3, Q4, D2 |
| `oc-add-product` | `product_add` | the order + `product_id`, `quantity` (+ `option[…]`) | products after adding one more line | Q2 |
| `oc-set-payment-address` | `payment_address` | + payment address | success / field errors | A1 |
| `oc-set-shipping-address` | `shipping_address` | + shipping address | success / field errors | A2 |
| `oc-shipping-methods` | `shipping_methods` | customer + products + addresses | **available shipping options with cost** (e.g. `flat.flat` 5.00) | M1 |
| `oc-set-shipping-method` | `shipping_method` | + `shipping_method[…]` | success | M2 |
| `oc-payment-methods` | `payment_methods` | + shipping method | available payment methods (e.g. `cod.cod`) | M3 |
| `oc-set-payment-method` | `payment_method` | + `payment_method[…]` | success | M4 |
| `oc-apply-coupon` | `extension` + query `code=coupon` | the order + `coupon` | discount applied (totals), or "invalid, expired or reached its usage limit" | D1, D3 |
| `oc-order-create` | `confirm` | the whole order + `coupon?` + `order_status_id` + `comment` | **`order_id` + totals**. The order is created in the status given. | O1 |
| `oc-order-update` | `confirm` | the whole order + `order_id` | edits that order (totals recomputed from what is sent) | E1 |
| `oc-order-status` | `history_add` | `order_id`, `order_status_id`, `comment`, `notify` (1 = email the buyer), `override` | success | O3, T1, T2, R1, R2 |

## Tested flow (order 3)
```
cart (2 × iPhone, 1 × Canon EOS 5D in Red) + addresses (Cluj, RO) + flat shipping + coupon 2222
  quote:   sub_total 302.00 + shipping 5.00 − coupon 30.20 + tax 55.36 = 338.16 USD
confirm   order_status_id=1 (Pending)   → order 3, total 338.16 — stock taken now (970 → 968)
history_add 2 (Processing)  "Paid via Breeze, txn txn_oc_api"            notify buyer
history_add 3 (Shipped)     "Shipped with FanCourier, AWB FC111222333"   notify buyer
history_add 5 (Complete)    "Delivered"
history_add 11 (Refunded)   "Refunded 10.00 by Breeze"
separate order → history_add 7 (Canceled): stock put back (965 → 968)
timeline: 1 → 2 → 3 → 5 (→ 11)
```

Notes:
- **Stock is taken when the order is created in a "processing" status.** Pending counts as one by default (`config_processing_status` includes 1), so it's held while leonardo charges. A cancel puts it back.
- **Payment:** the order needs a payment method the store offers (`cash on delivery` here). leonardo records its own payment with `history_add` (status Processing + transaction id in the comment). A dedicated "Breeze" payment method would make the order look right in the admin.
- **Shipping cost** comes from the store (`shipping_methods`), and leonardo sends the chosen one back.
- **Tracking:** OpenCart has no shipment object. The AWB goes in the "Shipped" comment, which the buyer gets by email.
- **Refund:** status "Refunded" + comment. There is no refund record object; leonardo returns the money itself.

## Not available in the API (tested: "API call not found" / 403)
| Need | Status | Way around it |
|---|---|---|
| Product list / catalog sync | ❌ no call | CSV export → leonardo auto-import, or an extension |
| Product price / stock lookup | ❌ | the quote (`call=cart`) errors when stock is short (if the store blocks out-of-stock checkout) |
| Order lookup / search ("where's my order") | ❌ | an extension, or leonardo keeps its own copy of what it created |
| Customer lookup | ❌ | not needed for guest orders |
| Webhooks | ❌ | an extension (OpenCart events) |

## Compared with the others
| | WooCommerce | PrestaShop | OpenCart |
|---|---|---|---|
| Auth an executor can do | ✅ basic auth | ✅ key | ❌ HMAC signature + time (needs a library change) |
| Quote with totals before the order | ✅ | ❌ | ✅ (`call=cart`) |
| Coupon codes | ✅ | ❌ | ✅ |
| Create order | ✅ from cart | ✅ from cart (one-time status setup) | ✅ `confirm` |
| Status / fulfilment | ✅ | ✅ | ✅ `history_add` |
| Read products / orders | ✅ | ✅ | ❌ |
| Webhooks | ✅ | ❌ (poll) | ❌ |

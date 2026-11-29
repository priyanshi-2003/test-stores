# WooCommerce APIs for leonardo executors

Every API leonardo needs from a WooCommerce store to run the full agentic commerce journey **without vayu**. Each row is one executor (one HTTP call).

Every call was tested against the local store by [`api-tests.sh`](api-tests.sh): **43/43 passed** (WooCommerce 11.3.1, WordPress 7.1.5). The **Test** column gives the check id in that script.

## Shared executor state (set once per merchant)
| Key | Type | Example |
|---|---|---|
| `base_url` | plain | `https://shop.example.ro` |
| `username` | plain | WordPress user with the `shop_manager` or `administrator` role |
| `app_password` | **secret** | WordPress application password, sent as HTTP basic auth |

Auth types in the tables:
- **admin**: basic auth `username:app_password` on `/wp-json/wc/v3/*`. Over HTTPS, a WooCommerce `ck_/cs_` key pair also works as basic auth.
- **store**: no login. The public Store API at `/wp-json/wc/store/v1/*`. Cart calls carry a `Cart-Token` header.

Money:
- **Admin API**: decimal strings, e.g. `"39.00"`.
- **Store API**: integer minor units, e.g. `3900`, with `currency_minor_unit: 2`.

## 1. Store setup (onboarding a merchant)
| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-store-settings` | `GET /wc/v3/settings/general` | admin | currency, country, store address | S1 |
| `woo-payment-gateways` | `GET /wc/v3/payment_gateways` | admin | enabled gateways (e.g. `cod`) | S2 |
| `woo-shipping-zones` | `GET /wc/v3/shipping/zones` | admin | zones | S3 |
| `woo-shipping-methods` | `GET /wc/v3/shipping/zones/{id}/methods` | admin | methods per zone (free, flat rate, …) | S4 |
| `woo-tax-rates` | `GET /wc/v3/taxes` | admin | tax rates | S5 |

## 2. Catalog sync (fills leonardo's index)
| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-products-list` | `GET /wc/v3/products?per_page=100&page={n}` | admin | products. Page count is in the `X-WP-TotalPages` response header. | C1 |
| `woo-products-changed` | `GET /wc/v3/products?modified_after={iso}&per_page=100&page={n}` | admin | products changed since the last sync | C2 |
| `woo-product-get` | `GET /wc/v3/products/{id}` | admin | one product: price, stock, images, attributes | C3 |
| `woo-product-variations` | `GET /wc/v3/products/{id}/variations` | admin | variants: sku, price, stock, attribute values | C4 |
| `woo-categories` | `GET /wc/v3/products/categories?per_page=100` | admin | categories | C5 |

## 3. Live product data (before ordering)
| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-product-search` | `GET /wc/v3/products?search={q}` | admin | matching products | P1 |
| `woo-product-by-sku` | `GET /wc/v3/products?sku={sku}` | admin | product for a SKU | P2 |
| `woo-products-stock` | `GET /wc/v3/products?include={id1,id2,…}` | admin | price + `stock_status` for many products in one call | P3 |
| `woo-variation-get` | `GET /wc/v3/products/{id}/variations/{vid}` | admin | one variant's price and stock | P4 |

## 4. Customer
| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-customer-create` | `POST /wc/v3/customers` `{email, first_name, last_name, billing, shipping}` | admin | customer id | U1 |
| `woo-customer-find` | `GET /wc/v3/customers?email={email}` | admin | customer (or empty) | U2 |
| `woo-customer-update` | `PUT /wc/v3/customers/{id}` `{billing?, shipping?}` | admin | updated customer | U3 |

Guest orders don't need a customer. Use these to link orders to a returning buyer.

## 5. Discounts
| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-coupon-find` | `GET /wc/v3/coupons?code={code}` | admin | type, amount, usage, expiry (to validate a code) | D2 |
| `woo-coupon-create` | `POST /wc/v3/coupons` | admin | coupon (merchant-side campaigns; optional) | D1 |

## 6. Quote via cart (OPTIONAL)
**Not needed for the main flow:** a direct order (section 7) already gets WooCommerce's prices, coupon discount and tax. Use the cart only when the store has complex shipping rules and the buyer must pick a shipping option before the order exists, because a direct order does **not** compute shipping.

The Store API cart computes the real total with the store's own tax, shipping-zone and coupon logic. It is session-based: the first call returns a `Cart-Token` header, and every later call sends it back.

| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-cart-start` | `GET /wc/store/v1/cart` | store | `Cart-Token` (read from `response.headers["cart-token"]`) | Q1 |
| `woo-cart-add-item` | `POST /wc/store/v1/cart/add-item` `{id, quantity}` (id = product or variation id) | store + Cart-Token | cart with totals | Q2, Q3 |
| `woo-cart-set-address` | `POST /wc/store/v1/cart/update-customer` `{billing_address, shipping_address}` | store + Cart-Token | cart + `shipping_rates` | Q4 |
| `woo-cart-apply-coupon` | `POST /wc/store/v1/cart/apply-coupon` `{code}` | store + Cart-Token | cart with discount, tax, total | Q5 |
| `woo-cart-get` | `GET /wc/store/v1/cart` | store + Cart-Token | full quote | Q6 |

## 7. Order placement: direct, no cart (leonardo collects payment itself)
```
1. woo-products-stock          check price + stock just before payment
2. woo-order-create-pending    → WooCommerce's exact total (prices, coupon, tax) + leonardo's shipping_lines
3. leonardo charges that total
4a. paid   → woo-order-mark-paid   (stock is reduced here)
4b. failed → woo-order-cancel      (API orders are never auto-cancelled by WooCommerce)
```

Tested behaviour of a direct order (order 35, 2 × lamp, coupon `test10`, temporary 19% VAT):
- **Prices, coupon and tax: computed.** 378.00 − 37.80 discount, + 64.64 tax (19% of 340.20) = 404.84.
- **Shipping: NOT computed.** Without `shipping_lines` the order has shipping 0.00. leonardo must send the cost, from the merchant's zones/methods read at onboarding (S3/S4).
- **Stock: NOT held while pending.** Lamp stock 99 → 99 after the pending order → 97 when marked paid → 99 again after cancel. Re-check stock right before charging.

| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-order-create-pending` | `POST /wc/v3/orders` `{status:"pending", billing, shipping, line_items:[{product_id, variation_id?, quantity}], coupon_lines?, shipping_lines, customer_id?, meta_data:[{key:"ucp_checkout_id",…}]}` | admin | order id, number, total, discount, tax, `payment_url`. Fixes the amount to charge; does **not** hold stock. | O1 |
| `woo-order-mark-paid` | `PUT /wc/v3/orders/{id}` `{set_paid:true, status:"processing", payment_method, payment_method_title, transaction_id}` | admin | order `processing`, `date_paid` set | O2 |
| `woo-order-create-paid` | `POST /wc/v3/orders` `{status:"processing", set_paid:true, transaction_id, …}` | admin | paid order in one call (when no pending step is needed) | O3 |
| `woo-order-add-note` | `POST /wc/v3/orders/{id}/notes` `{note, customer_note}` | admin | note id (payment reference, messages to the buyer) | O4 |

## 8. Order status / tracking
| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-order-get` | `GET /wc/v3/orders/{id}` | admin | order → map to leonardo `PlatformOrder` | T1 |
| `woo-order-search` | `GET /wc/v3/orders?search={q}` | admin | orders matching an order number, **email or phone** | T2 |
| `woo-customer-orders` | `GET /wc/v3/orders?customer={customer_id}` | admin | a buyer's order history | T3 |
| `woo-order-mark-shipped` | `PUT /wc/v3/orders/{id}` `{status:"completed", meta_data:[{_tracking_number}, {_tracking_provider}]}` | admin | order `completed` with tracking | T4 |
| `woo-order-notes` | `GET /wc/v3/orders/{id}/notes` | admin | order timeline | T5 |

WooCommerce core has no shipment object. "Shipped" means status `completed`, and tracking lives in order `meta_data` (or comes from a shipment-tracking plugin, if the merchant has one).

## 9. Cancel / refund / returns
| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-order-cancel` | `PUT /wc/v3/orders/{id}` `{status:"cancelled"}` | admin | `cancelled`; stock is restocked | R1 |
| `woo-order-refund` | `POST /wc/v3/orders/{id}/refunds` `{amount, reason, line_items?, api_refund:false}` | admin | refund id, amount. `api_refund:false` only records it: leonardo returns the money itself, since it took the payment. | R2 |
| `woo-order-refunds` | `GET /wc/v3/orders/{id}/refunds` | admin | refunds on an order | R3 |

WooCommerce core has no return-request object. A return is: a note (`woo-order-add-note`), then a refund (`woo-order-refund`), and a status change if needed.

## 10. Store → leonardo events (webhooks)
| Executor | Call | Auth | Returns | Test |
|---|---|---|---|---|
| `woo-webhook-create` | `POST /wc/v3/webhooks` `{name, topic, delivery_url, secret}` | admin | webhook id | W1 |
| `woo-webhook-list` | `GET /wc/v3/webhooks` | admin | webhooks | W2 |
| `woo-webhook-delete` | `DELETE /wc/v3/webhooks/{id}?force=true` | admin | deleted | W3 |

Useful topics: `order.updated` (status changes made in WP admin), `product.updated` / `product.deleted` (keeps the catalog fresh without polling). WooCommerce signs each delivery with `X-WC-Webhook-Signature` (base64 HMAC-SHA256 of the body using `secret`). A new webhook starts **active** even when `status:"paused"` is sent.

## Not store APIs (leonardo's own work without vayu)
- **Payment:** collect it (Juspay/Euler or another provider) before `woo-order-mark-paid`. Pass the provider's id as `transaction_id`.
- **Refund money:** return it through the payment provider. `woo-order-refund` only records it in WooCommerce.
- **Notifications** (email/WhatsApp), and **carrier tracking** (the existing `LEONARDO_LOGISTICS` executors).

## Journey → executors
```
onboard     woo-store-settings, woo-payment-gateways, woo-shipping-zones/methods, woo-tax-rates, woo-webhook-create
catalog     woo-products-list → woo-product-variations, woo-categories;  later woo-products-changed
chat        (leonardo index)  + woo-products-stock / woo-variation-get for live price & stock
checkout    woo-products-stock, woo-coupon-find, woo-customer-find/create (optional), woo-order-create-pending
            (woo-cart-* only for stores with complex shipping rules)
pay         leonardo payment  →  woo-order-mark-paid (+ woo-order-add-note)   |   failed → woo-order-cancel
after       woo-order-get / woo-order-search, woo-order-mark-shipped, woo-order-cancel, woo-order-refund
```

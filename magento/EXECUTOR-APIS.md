# Magento APIs for leonardo executors

Every API leonardo needs from a Magento (Open Source / Adobe Commerce) store to run the full agentic commerce journey **without vayu**. Each row is one executor (one HTTP call).

Every call was tested against the local store by [`api-tests.sh`](api-tests.sh): **46/46 passed** (Magento Open Source 2.4.8-p5).

## How the Magento REST API works
- **Base:** `{base_url}/rest/V1` (store-specific: `{base_url}/rest/{store_code}/V1`).
- **Admin calls:** `Authorization: Bearer {token}`. In production, use an **Integration token** (System → Integrations), which doesn't expire. From 2.4.4 it only works as a bearer token if *Stores → Configuration → Services → OAuth → "Allow OAuth Access Tokens to be used as standalone Bearer tokens"* is on (`oauth/consumer/enable_integration_as_bearer = 1`). Admin tokens from `/integration/admin/token` are JWTs from 2.4.4 that last **60 minutes** unless `webapi/jwtauth/admin_expiration` (minutes) is raised, and need 2FA turned off.
- **Other Magento versions and editions** (2.3, Adobe Commerce SaaS, Magento 1 / OpenMage): see [`VERSIONS.md`](VERSIONS.md). On Adobe Commerce SaaS the guest-cart REST calls in section 6 don't exist; use the GraphQL cart flow in [`graphql-tests.sh`](graphql-tests.sh), which works on every Magento 2.
- **Guest cart calls** (`/guest-carts/{cartId}/…`): **no auth**. The cart id is a random masked id that acts as the key.
- **Search:** `searchCriteria[filter_groups][0][filters][0][field]=…&[value]=…&[condition_type]=eq|like|in|gteq…`, `searchCriteria[pageSize]`, `[currentPage]`, `[sortOrders][0][field|direction]`.
- **Bodies:** JSON. **Money:** numbers, e.g. `86.6`.

## Shared executor state (set once per merchant)
| Key | Type | Example |
|---|---|---|
| `base_url` | plain | `https://shop.example.com` |
| `store_code` | plain | `default` |
| `token` | **secret** | Integration access token |
| `stock_id` | plain | `1` (default stock; read with `GET /inventory/stocks` on multi-source stores) |

## 1. Store setup (onboarding a merchant)
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-store-config` | `GET /store/storeConfigs` | currency, locale, base URL, store code | S1 |
| `mg-currency` | `GET /directory/currency` | base / allowed currencies | S2 |
| `mg-country` | `GET /directory/countries/{iso}` | regions (`region_id`), needed in addresses | S3 |
| `mg-tax-rates` | `GET /taxRates/search?searchCriteria[pageSize]=100` | tax rates | S4 |
| `mg-sales-rules` | `GET /salesRules/search` | promotions | S5 |

## 2. Catalog sync
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-products-list` | `GET /products?searchCriteria[pageSize]=100&searchCriteria[currentPage]={n}` | products + `total_count` | C1 |
| `mg-products-changed` | `GET /products?…[field]=updated_at&[value]={from}&[condition_type]=gteq` | products changed since the last sync | C2 |
| `mg-product-get` | `GET /products/{sku}` | one product (price, type, status, attributes) | C3 |
| `mg-categories` | `GET /categories` | category tree | C4 |
| `mg-stock-item` | `GET /stockItems/{sku}` | quantity, in stock | C5 |
| `mg-product-media` | `GET /products/{sku}/media` | images | C6 |
| `mg-configurable-children` | `GET /configurable-products/{sku}/children` | **variants** (size/colour children) of a configurable product | C7 |

## 3. Live product data (before ordering)
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-product-search` | `GET /products?…[field]=name&[value]=%25{q}%25&[condition_type]=like` | matching products | P1 |
| `mg-products-by-sku` | `GET /products?…[field]=sku&[value]={sku1},{sku2}&[condition_type]=in` | prices for many SKUs | P2 |
| `mg-stock-status` | `GET /stockStatuses/{sku}` | quantity + status | P3 |
| `mg-salable-qty` | `GET /inventory/get-product-salable-quantity/{sku}/{stock_id}` | **salable** qty = stock minus open orders | P4 |
| `mg-can-sell` | `GET /inventory/is-product-salable-for-requested-qty/{sku}/{stock_id}/{qty}` | `salable: true/false` | P5 |

## 4. Customer (optional: guests can order)
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-customer-create` | `POST /customers` `{customer:{email, firstname, lastname, website_id, addresses:[…]}}` | customer id | U1 |
| `mg-customer-find` | `GET /customers/search?…[field]=email&[value]={email}` | customer (or none) | U2 |
| `mg-customer-get` | `GET /customers/{id}` | customer + saved addresses | U3 |

## 5. Discounts
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-rule-create` | `POST /salesRules` `{rule:{name, coupon_type:"SPECIFIC_COUPON", simple_action:"by_percent", discount_amount, …}}` | rule id (merchant campaigns; optional) | D1 |
| `mg-coupon-create` | `POST /coupons` `{coupon:{rule_id, code}}` | coupon | D2 |
| `mg-coupon-find` | `GET /coupons/search?…[field]=code&[value]={code}` | coupon, rule, times used | D3 |

## 6. Guest cart (quote with real totals)
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-cart-create` | `POST /guest-carts` | masked cart id | K1 |
| `mg-cart-add-item` | `POST /guest-carts/{id}/items` `{cartItem:{sku, qty, quote_id}}` (configurable: + `product_option.extension_attributes.configurable_item_options`) | item id, price | K2, K3 |
| `mg-cart-update-item` | `PUT /guest-carts/{id}/items/{itemId}` `{cartItem:{qty, quote_id}}` | updated item | K4 |
| `mg-cart-items` | `GET /guest-carts/{id}/items` | items | K5 |
| `mg-cart-shipping-options` | `POST /guest-carts/{id}/estimate-shipping-methods` `{address}` | shipping options with cost (e.g. `flatrate_flatrate` 20) | K6 |
| `mg-cart-apply-coupon` | `PUT /guest-carts/{id}/coupons/{code}` | `true`, or an error for a bad code | K7 |
| `mg-cart-set-shipping` | `POST /guest-carts/{id}/shipping-information` `{addressInformation:{shipping_address, billing_address, shipping_carrier_code, shipping_method_code}}` | **payment methods + totals** | K8 |
| `mg-cart-totals` | `GET /guest-carts/{id}/totals` | **subtotal, discount, shipping, tax, grand_total** | K9 |

## 7. Cart → order → paid
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-cart-place-order` | `POST /guest-carts/{id}/payment-information` `{email, paymentMethod:{method:"checkmo"}, billingAddress}` | **order id**. Order is `new/pending`; **stock is reserved** (salable 98 → 96). | O1 |
| `mg-order-get` | `GET /orders/{id}` | increment_id (order number), state/status, totals, items, addresses | O2 |
| `mg-order-mark-paid` | `POST /order/{id}/invoice` `{capture:true, notify:true}` | invoice id; order → `processing` (paid) | O3 |
| `mg-order-comment` | `POST /orders/{id}/comments` `{statusHistory:{comment, is_customer_notified, is_visible_on_front}}` | `true` (e.g. the payment's transaction id; `is_customer_notified:1` emails the buyer) | O4 |
| `mg-order-invoices` | `GET /invoices?…[field]=order_id&[value]={id}` | invoices | O5 |

`paymentMethod.method` must be a payment method the store has turned on. `checkmo` (Check / Money order) is an offline method that leaves the order unpaid until the invoice. A dedicated "Breeze" payment method module would make the order look right in the admin.

Tested: 2 × Mug + 2 × T-shirt, coupon TEST10, flat rate → subtotal 74.00 − 7.40 + 20.00 shipping = **86.60 USD** → order #000000001 → invoice (paid) → shipped with tracking → complete.

## 8. Fulfilment / tracking
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-order-ship` | `POST /order/{id}/ship` `{notify:true, tracks:[{track_number, title, carrier_code}]}` | shipment id; order → `complete` (if invoiced). The buyer gets the shipment email with tracking. | T1 |
| `mg-order-shipments` | `GET /shipments?…[field]=order_id&[value]={id}` | shipments with tracking numbers | T2 |
| `mg-order-by-number` | `GET /orders?…[field]=increment_id&[value]={number}` | order by its number (`000000001`) | T3 |
| `mg-orders-by-email` | `GET /orders?…[field]=customer_email&[value]={email}&…sortOrders DESC` | a buyer's orders | T4 |
| `mg-order-history` | `GET /orders/{id}/comments` | status history / comments | T5 |
| `mg-orders-changed` | `GET /orders?…[field]=updated_at&[value]={from}&[condition_type]=gteq` | orders changed since the last poll (no webhooks in Open Source) | T6 |

## 9. Cancel / refund
| Executor | Call | Returns | Test |
|---|---|---|---|
| `mg-order-cancel` | `POST /orders/{id}/cancel` | `true`; order `canceled`, **stock released** (salable 93 → 96). Only before it is invoiced. | R1 |
| `mg-order-refund` | `POST /order/{id}/refund` `{items:[{order_item_id, qty}], notify, arguments:{shipping_amount, adjustment_positive, adjustment_negative}}` (empty `items` = everything) | credit memo id (offline: records it; leonardo returns the money). Shipping is refunded only if passed in `shipping_amount`. | R2 |
| `mg-order-creditmemos` | `GET /creditmemos?…[field]=order_id&[value]={id}` | refunds on an order | R3 |

## Journey → executors
```
onboard     mg-store-config, mg-currency, mg-country, mg-tax-rates
catalog     mg-products-list → mg-configurable-children, mg-categories, mg-product-media; later mg-products-changed
chat        (leonardo index) + mg-products-by-sku / mg-salable-qty / mg-can-sell for live data
checkout    mg-cart-create → mg-cart-add-item (×n) → mg-cart-shipping-options → mg-cart-apply-coupon?
            → mg-cart-set-shipping → mg-cart-totals (amount to charge) → mg-cart-place-order
pay         leonardo payment → mg-order-mark-paid (invoice) → mg-order-comment (txn id)
            failed → mg-order-cancel
after       mg-order-ship (tracking) ; mg-order-get / mg-order-by-number / mg-orders-by-email / mg-order-history ;
            mg-orders-changed (poll)
refund      mg-order-refund
```

## Compared with the others
| | WooCommerce | PrestaShop | OpenCart | **Magento** |
|---|---|---|---|---|
| Auth an executor can do | ✅ basic | ✅ key | ❌ HMAC + time | ✅ bearer token |
| Quote with totals before the order | ✅ | ❌ | ✅ | ✅ |
| Coupon codes | ✅ | ❌ | ✅ | ✅ |
| Cart → order | ✅ checkout | ✅ one-time status setup | ✅ confirm | ✅ payment-information |
| Mark paid | status | status | status | **invoice** |
| Shipment with tracking | meta + note | carrier tracking + status | comment | ✅ **shipment object with tracks** |
| Refund record | ✅ refund | ✅ credit slip | status only | ✅ **credit memo** |
| Read products / orders | ✅ | ✅ | ❌ | ✅ |
| Webhooks | ✅ | ❌ poll | ❌ | ❌ poll (Open Source) |

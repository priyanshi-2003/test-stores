# OpenMage / Magento 1 APIs for leonardo executors

Magento 1 (end of life since June 2020) lives on as **OpenMage LTS**, the maintained community fork. Its API is completely different from Magento 2: the "v1" API (resources such as `cart`, `sales_order`), reached over **JSON-RPC**, SOAP or XML-RPC.

Every call was tested against the local store by [`api-tests.sh`](api-tests.sh): **41/41 passed** (OpenMage v20.19.1).

## Which Magento 1 stores executors can reach
| Version | API | Executors? |
|---|---|---|
| **OpenMage v20.1.1+** (Sep 2023 →) | **JSON-RPC** at `api.php?type=jsonrpc` (JSON in, JSON out), plus SOAP / XML-RPC | ✅ yes |
| OpenMage v19.x, v20.0–v20.1.0 | SOAP v1/v2, XML-RPC only | ❌ answers are XML, which Temple can't read |
| Original Magento 1.9.x (unmaintained) | SOAP v1/v2, XML-RPC; REST `/api/rest` (OAuth 1.0a 3-legged, few resources) | ❌ XML answers / OAuth 1.0a signing |

For ❌ stores: the merchant upgrades to OpenMage v20.1.1+ (the usual Magento 1 path), or installs a JSON / basic-auth API extension.

## How the JSON-RPC API works
- **Endpoint:** `POST {base_url}/api.php?type=jsonrpc` (the short `/api/jsonrpc` address is commented out in OpenMage's `.htaccess`).
- **Request:** `{"jsonrpc":"2.0","method":"call","params":[null, "resource.method", [args…]],"id":1}`
- **Auth:** HTTP **basic** with the API user + API key, and `null` as the session, so **one HTTP call per executor**. (Alternative: `login [user, key]` → session id, then pass it instead of `null`.)
- **Answer:** `{"result": …}` or `{"error": {"code", "message"}}`, with **HTTP 200 in both cases**. An executor must check for `error`.
- **Filters** (in `*.list`): `[{"field": value}]` or `[{"field": {"like": "%x%"}}]`, `{"in": […]}`, `{"from": "2026-01-01 00:00:00"}`.
- **Money:** strings with 4 decimals, e.g. `"59.1000"`.
- **One-time store setup:** an API role + API user (System → Web Services → SOAP/XML-RPC Roles / Users), with access to the resources below.

## Shared executor state
| Key | Type |
|---|---|
| `base_url` | plain |
| `api_user` | plain |
| `api_key` | **secret** |
| `store_id`, `website_id` | plain (usually `1`) |

## Calls (`resource.method [args]`)
| Stage | Executor | Call | Returns | Test |
|---|---|---|---|---|
| setup | `om-stores` | `store.list` | stores (id, code) | S1 |
| setup | `om-countries` / `om-regions` | `directory_country.list`, `directory_region.list ["US"]` | countries, region ids | S2, S3 |
| catalog | `om-products-list` | `catalog_product.list` | products (id, sku, type) | C1 |
| catalog | `om-products-changed` | `catalog_product.list [{"updated_at":{"from":…}}]` | changed since the last sync | C2 |
| catalog | `om-product-get` | `catalog_product.info [sku, null, null, "sku"]` | name, price, status, attributes | C3 |
| catalog | `om-categories` | `catalog_category.tree` | category tree | C4 |
| catalog | `om-stock` | `cataloginventory_stock_item.list [[skus]]` | qty, in stock | C5 |
| catalog | `om-images` | `catalog_product_attribute_media.list [sku, null, "sku"]` | images | C6 |
| live | `om-product-search` | `catalog_product.list [{"name":{"like":"%q%"}}]` | matches | P1 |
| live | `om-products-by-sku` | `catalog_product.list [{"sku":{"in":[…]}}]` | batch | P2 |
| customer | `om-customer-create` / `om-customer-find` | `customer.create [{email, firstname, lastname, website_id, store_id, group_id}]` / `customer.list [{"email":…}]` | customer id (optional: guests can order) | U1, U2 |
| cart | `om-cart-create` | `cart.create [store_id]` | quote id | K1 |
| cart | `om-cart-add` | `cart_product.add [quote, [{sku, qty}]]` | true | K2 |
| cart | `om-cart-items` | `cart.info [quote]` (`cart_product.list` has no qty) | items with qty | K3 |
| cart | `om-cart-guest` | `cart_customer.set [quote, {mode:"guest", firstname, lastname, email, website_id, store_id}]` | true | K4 |
| cart | `om-cart-addresses` | `cart_customer.addresses [quote, [{mode:"shipping",…},{mode:"billing",…}]]` | true | K5 |
| cart | `om-cart-shipping-options` | `cart_shipping.list [quote]` | options with price | K6 |
| cart | `om-cart-set-shipping` | `cart_shipping.method [quote, "flatrate_flatrate"]` | true | K7 |
| cart | `om-cart-coupon` | `cart_coupon.add [quote, code]` (`cart_coupon.remove`) | true / error | K8 |
| cart | `om-cart-payment-options` / `om-cart-set-payment` | `cart_payment.list [quote]` / `cart_payment.method [quote, {method:"checkmo"}]` | methods / true | K9, K10 |
| cart | `om-cart-totals` | `cart.totals [quote]` | **subtotal, discount, shipping, grand total** (amount to charge) | K11 |
| order | `om-cart-order` | `cart.order [quote]` | **order increment id**; stock taken now (100 → 98) | O1 |
| order | `om-order-get` | `sales_order.info [increment_id]` | state/status, totals, items, addresses | O2 |
| paid | `om-order-invoice` | `sales_order_invoice.create [order, {}, comment, notify, includeComment]` | invoice id; order → `processing`, paid | O3, O4 |
| paid | `om-order-comment` | `sales_order.addComment [order, status, comment, notify]` | true (e.g. payment transaction id) | O5 |
| ship | `om-order-ship` | `sales_order_shipment.create [order, {}, comment, notify, includeComment]` | shipment id; order → `complete` | T1 |
| ship | `om-shipment-track` | `sales_order_shipment.addTrack [shipment, "custom", title, number]` | track id | T2 |
| ship | `om-shipment-get` | `sales_order_shipment.info [shipment]` | tracks | T3 |
| lookup | `om-orders-by-email` | `sales_order.list [{"customer_email":…}]` | orders | T5 |
| lookup | `om-orders-changed` | `sales_order.list [{"updated_at":{"from":…}}]` | poll for changes (no webhooks in core) | T6 |
| cancel | `om-order-cancel` | `sales_order.cancel [order]` | true; stock put back (95 → 98) | R1 |
| refund | `om-order-refund` | `sales_order_creditmemo.create [order, {shipping_amount, adjustment_positive, adjustment_negative, qtys?}, comment, notify, includeComment]` | credit memo id (records it; leonardo returns the money) | R2, R3 |

Tested: 2 × Mug + 1 × T-shirt, coupon TEST10, flat rate → **59.10** → order #100000001 → invoice → shipment `FC777888999` → complete → credit memo.

The journey is the same shape as Magento 2's: cart → order → invoice (paid) → shipment with tracking → credit memo. Only the calls differ.

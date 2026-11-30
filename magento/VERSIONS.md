# Magento versions and editions: what executors need for each

"Magento" covers several platforms with different APIs. This note says which API to use for each, what was tested, and how one set of executors can cover as many of them as possible. (Checked 2026-11-30.)

## The editions and versions
| Platform | Versions in the wild | Support status (Nov 2026) | API |
|---|---|---|---|
| **Magento 1** (original) | 1.9.x | ❌ end of life since June 2020 | SOAP / XML-RPC (XML), REST with OAuth 1.0a |
| **OpenMage LTS** (Magento 1 fork) | v19.x, **v20.x** (latest v20.19.1, 2026-11-19) | ✅ community-maintained | + **JSON-RPC from v20.1.1** |
| **Magento Open Source 2** | 2.3.x, 2.4.0 – **2.4.9** | 2.4.7 → May 2027, 2.4.8 → May 2028, 2.4.9 → May 2029; ≤ 2.4.6 out of support for Open Source | REST `/rest/V1` + GraphQL `/graphql` |
| **Mage-OS** (Magento 2 fork) | 1.x / 2.x (tracks 2.4.x) | ✅ | same as Magento 2 |
| **Adobe Commerce PaaS** (on-prem / Cloud) | 2.4.x | same dates; Adobe Commerce adds extended support | same as Magento 2, + B2B, RMA (`/V1/returns`), gift cards, reward points |
| **Adobe Commerce as a Cloud Service** (SaaS) | always latest | ✅ | REST (smaller) + GraphQL; **IMS auth**; different base URL |

## What changes between them, for executors
| Topic | Magento 2 Open Source / Mage-OS / Adobe PaaS | Adobe Commerce SaaS | OpenMage / Magento 1 |
|---|---|---|---|
| **Base URL** | `{host}/rest/{store_code}/V1/…`, `{host}/graphql` | `https://{server}.api.commerce.adobe.com/{tenant-id}/V1/…` (no `/rest`, no store code; store via `Store` header) | `{host}/api.php?type=jsonrpc` |
| **Admin auth** | Integration token as bearer (**2.4.4+: must turn on `oauth/consumer/enable_integration_as_bearer`**), or admin token (2.4.4+: JWT, 60 min unless `webapi/jwtauth/admin_expiration` is raised; 2.4.0+ needs 2FA off), or OAuth 1.0a (signing: ❌ for executors) | **Adobe IMS only**: `POST https://ims-na1.adobelogin.com/ims/token/v3` (`client_credentials`, scope incl. `commerce.accs`) → bearer + headers `x-api-key`, `x-gw-ims-org-id`. Admin/integration tokens don't exist. | HTTP basic (API user : key) |
| **Guest cart / checkout** | REST `/V1/guest-carts/…` ✅ **or** GraphQL ✅ | ❌ **no customer/guest REST APIs** — **GraphQL only** | `cart.*` calls |
| **After the order** (invoice, ship, refund, lookup) | REST ✅ | REST ✅ (IMS auth) | `sales_order*` calls |
| **Stock** | 2.3+: MSI (`/inventory/get-product-salable-quantity/{sku}/{stock}`); always `/stockItems/{sku}` | as PaaS | `cataloginventory_stock_item.list` |
| **Webhooks** | ❌ Open Source; Adobe Commerce 2.4.4+ has a webhooks module | ✅ events / webhooks (App Builder) | ❌ |

## GraphQL cart calls: which version has what
| Step | Works on all 2.3.0 – 2.4.9 (and SaaS) | Newer form (optional) |
|---|---|---|
| Create guest cart | `createEmptyCart` | `createGuestCart { cart { id } }` (2.4.7+) |
| Add items | `addSimpleProductsToCart`, `addConfigurableProductsToCart` | `addProductsToCart(cartId, cartItems:[{sku, quantity, selected_options}])` (2.4.0+) |
| Email, addresses, shipping, coupon, payment | `setGuestEmailOnCart`, `setShippingAddressesOnCart` (returns shipping options), `setBillingAddressOnCart`, `setShippingMethodsOnCart`, `applyCouponToCart`, `setPaymentMethodOnCart` | — |
| Quote | `cart(cart_id) { prices { grand_total … } }` | — |
| Place order | `placeOrder { order { order_number } }` | `placeOrder { orderV2 { number token } }` (2.4.7+), top-level `errors` (2.4.9) |

Tested on 2.4.8-p5: both the old forms (`createEmptyCart` → `addSimpleProductsToCart` → … → `order { order_number }`, order #000000008) and the new forms (`createGuestCart` → `addProductsToCart` → … → `orderV2`, order #000000007) work.

## Recommended executor design for Magento
1. **One Magento 2 template set** for Open Source, Mage-OS, Adobe PaaS and SaaS:
   - **Cart and checkout: GraphQL** with the **2.3-compatible calls** (`createEmptyCart`, `addSimpleProductsToCart` / `addConfigurableProductsToCart`, …, `placeOrder { order { order_number } }`). One set works on 2.3.0 → 2.4.9 and SaaS. Guest GraphQL needs no auth on any of them.
   - **After the order: REST** (`/V1/order/{id}/invoice`, `/V1/order/{id}/ship`, `/V1/order/{id}/refund`, `/V1/orders…`).
   - **Per-merchant state** decides the variant: `base_url`, `rest_prefix` (`/rest/default/V1` vs `/V1` on SaaS), `auth` (bearer token vs IMS), `store_code` (URL vs `Store` header).
2. **SaaS needs one extra step:** an IMS token call (`client_credentials`) before admin REST calls; the token is cached until `expires_in`. Executors don't cache, so leonardo does that, or the template runs the token call first.
3. **One OpenMage template set** (JSON-RPC) for OpenMage v20.1.1+. Older Magento 1 stores need an upgrade or an extension.

## What was tested here
| Platform | Script | Result |
|---|---|---|
| Magento Open Source 2.4.8-p5, REST | `api-tests.sh` | 46/46 |
| Magento Open Source 2.4.8-p5, GraphQL cart (new and 2.3-compatible forms) | `graphql-tests.sh` | 13/13 + old-form order |
| OpenMage v20.19.1, JSON-RPC | `../openmage/api-tests.sh` | 41/41 |
| Adobe Commerce SaaS | not testable locally (needs an Adobe tenant) | from Adobe's docs |
| Magento 2.3.x | not installed (end of life); covered by the 2.3-compatible GraphQL forms | from Adobe's docs |

## Sources
- REST base URLs, SaaS IMS auth, "customer and guest REST APIs not available" on SaaS: https://developer.adobe.com/commerce/webapi/rest/
- SaaS server-to-server token: https://developer.adobe.com/commerce/webapi/rest/authentication/server-to-server
- SaaS doesn't support REST calls that modify a guest/customer cart: https://developer.adobe.com/commerce/webapi/rest/modules/custom-attributes
- `orderV2` (2.4.7), top-level errors (2.4.9): https://developer.adobe.com/commerce/webapi/graphql/schema/cart/mutations/place-order/
- Integration tokens not bearer by default from 2.4.4: https://developer.adobe.com/commerce/webapi/get-started/authentication/gs-authentication-token
- OpenMage JSON-RPC: https://docs.openmage.org/api/jsonrpc/ (added in OpenMage v20.1.1, PR #2273)
- 2.4.x support dates (third-party summaries of Adobe's lifecycle policy): https://magento.watch/versions/eol

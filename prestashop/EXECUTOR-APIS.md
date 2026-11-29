# PrestaShop APIs for leonardo executors

Every API leonardo needs from a PrestaShop store to run the full agentic commerce journey **without vayu**. Each row is one executor (one HTTP call).

Every call was tested against the local store by [`api-tests.sh`](api-tests.sh): **47/47 passed** (PrestaShop 8.2.9). The **Test** column gives the check id in that script.

## How the PrestaShop webservice works
- **Base:** `{base_url}/api/{resource}`. If URL rewriting is off, use `{base_url}/webservice/dispatcher.php?url={resource}`.
- **Auth:** the webservice key, as `?ws_key={key}` or as the basic-auth username with an empty password.
- **Reads:** add `output_format=JSON`. Use `display=[field,…]` or `display=full`; `filter[field]=value`, `filter[field]=[a|b]` (any of), `filter[field]=%[text]%` (contains); `sort=[field_DESC]`; `limit={offset},{count}`.
- **Writes:** `POST` (create) / `PUT` (full replace) / `PATCH` (some fields) with an **XML body** (`<prestashop><resource>…</resource></prestashop>`). PrestaShop does not accept JSON bodies. Add `output_format=JSON` to get a JSON answer.
- **Money:** decimal strings with 6 places, e.g. `"91.770000"`.

## Shared executor state (set once per merchant)
| Key | Type | Example |
|---|---|---|
| `base_url` | plain | `https://shop.example.ro` |
| `ws_key` | **secret** | 32-character webservice key (Advanced Parameters → Webservice) |
| `id_lang`, `id_currency`, `id_shop` | plain | read at onboarding (S1) |
| `await_status_id` | plain | id of the "Awaiting Breeze payment" status (S7) |

## Key behaviour to know
- **The cart has no totals.** `POST/GET carts` only return the rows. PrestaShop computes the total **when the order is created**.
- **An API order is "already paid" by default.** `POST orders` runs `validateOrder` with the status in `PS_OS_WS_PAYMENT` (default 11 "Remote payment accepted"), and that status counts as paid. If `total_paid` doesn't match the cart total **exactly**, the order becomes **"Payment error" (8)**. Because the cart has no totals, the exact amount isn't known in advance.
- **Fix (one-time store setup, S7–S8):** create a status "Awaiting Breeze payment" that does **not** count as paid and sends no email, and set `PS_OS_WS_PAYMENT` to it. Then `POST orders` creates the order **without checking the amount**. PrestaShop computes the real total, **holds the stock**, and leonardo charges that total. This changes how *every* API-created order on that store starts, so confirm with the merchant that no other integration creates orders through the API.
- **Coupons:** the cart API only accepts product rows. A coupon code **can't be attached to a cart through the API**; cart rules without a code (automatic promotions) still apply. Supporting codes would need a small PrestaShop module.
- **Webhooks:** none in PrestaShop core. Poll `orders?filter[date_upd]` (T8), or install a webhook module.

## 1. Store setup (onboarding a merchant)
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-config` | `GET configurations?display=[name,value]&filter[name]=[PS_CURRENCY_DEFAULT\|PS_COUNTRY_DEFAULT\|PS_LANG_DEFAULT\|PS_OS_WS_PAYMENT]` | default currency, country, language; current API order status | S1 |
| `ps-currencies` | `GET currencies?display=[id,iso_code,active]` | currency ids | S2 |
| `ps-country` | `GET countries?filter[iso_code]={ISO}` | country id; whether it has states / needs a postcode | S3 |
| `ps-states` | `GET states?filter[id_country]={id}&filter[iso_code]={code}` | state (county) id, needed for addresses in countries with states (RO) | S4 |
| `ps-carriers` | `GET carriers?filter[deleted]=0&filter[active]=1` | active carriers (id, name, free/paid) | S5 |
| `ps-order-statuses` | `GET order_states?display=[id,name,paid,shipped,delivery,logable]` | status ids (2 paid, 4 shipped, 5 delivered, 6 cancelled, 7 refunded) | S6 |
| `ps-create-await-status` | `POST order_states` (name "Awaiting Breeze payment", `paid/logable/send_email = 0`) | status id | S7 |
| `ps-set-api-order-status` | `PUT configurations/{id}` `PS_OS_WS_PAYMENT = {await_status_id}` | API orders now wait for payment | S8 |

## 2. Catalog sync
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-products-list` | `GET products?display=full&limit={offset},50` | products with names, price (tax excl.), reference, category and combination ids | C1 |
| `ps-products-changed` | `GET products?display=full&filter[date_upd]=[{from},{to}]&date=1` | products changed since the last sync | C2 |
| `ps-combinations` | `GET combinations?display=full&filter[id_product]={id}` | variants: reference, price impact, option value ids | C3, C4 |
| `ps-option-values` | `GET product_option_values?display=[id,id_attribute_group,name]` | option names (S, M, Gray, …) | C5 |
| `ps-stock` | `GET stock_availables?filter[id_product]={id}` | stock per product / variant (`id_product_attribute`) | C6 |
| `ps-categories` | `GET categories?display=[id,id_parent,name,active]` | category tree | C7 |
| `ps-specific-prices` | `GET specific_prices?filter[id_product]={id}` | sale prices / discounts per product | C8 |
| `ps-images` | `GET images/products/{id}` (**XML only**, no `output_format=JSON`) | image ids; image file at `images/products/{id}/{image_id}` | C9 |

## 3. Live product data (before ordering)
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-product-search` | `GET products?display=[id,name,reference,price]&filter[name]=%[{q}]%` | matching products | P1 |
| `ps-product-by-sku` | `GET products?filter[reference]={sku}` | product for a SKU | P2 |
| `ps-products-price` | `GET products?display=[id,price,active]&filter[id]=[{id1}\|{id2}]` | prices for many products | P3 |
| `ps-products-stock` | `GET stock_availables?filter[id_product]=[{id1}\|{id2}]` | stock for many products | P4 |

## 4. Customer + address (needed before a cart)
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-customer-create` | `POST customers` `<customer><firstname/><lastname/><email/><passwd/><active>1</active><id_default_group>3</id_default_group>…` | customer id | U1 |
| `ps-customer-find` | `GET customers?filter[email]={email}` | customer (or empty) | U2 |
| `ps-address-create` | `POST addresses` `<address><id_customer/><id_country/><id_state/><alias/><firstname/><lastname/><address1/><city/><postcode/><phone/>…` | address id | U3 |
| `ps-addresses` | `GET addresses?filter[id_customer]={id}` | the customer's addresses | U4 |

A PrestaShop cart needs a customer and an address. For a guest, leonardo creates a customer from the buyer's email.

## 5. Discounts
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-cart-rules` | `GET cart_rules?display=[id,code,reduction_percent,reduction_amount,active]` | coupons and promotions (a code can't be applied to a cart via the API; see above) | D1 |

## 6. Cart
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-cart-create` | `POST carts` `<cart><id_currency/><id_lang/><id_customer/><id_address_delivery/><id_address_invoice/><id_carrier/><id_shop/><id_shop_group/><associations><cart_rows><cart_row><id_product/><id_product_attribute/><id_address_delivery/><quantity/></cart_row>…` | cart id (no totals) | K1 |
| `ps-cart-update` | `PUT carts/{id}` (same body with `<id>`; rows are replaced) | updated rows | K2 |
| `ps-cart-get` | `GET carts/{id}` | rows, carrier | K3 |

`id_product_attribute` = the combination (variant) id, or `0` for a product without variants.

## 7. Cart → order → payment
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-order-create` | `POST orders` `<order><id_cart/><id_customer/><id_address_delivery/><id_address_invoice/><id_currency/><id_lang/><id_carrier/><module>ps_wirepayment</module><payment>Breeze</payment><total_paid>0</total_paid><total_paid_real>0</total_paid_real><total_products>0</total_products><total_products_wt>0</total_products_wt><conversion_rate>1</conversion_rate>…` | order id, status = awaiting. **Holds stock.** (`module` must be an installed payment module.) | O1 |
| `ps-order-get` | `GET orders/{id}` | `reference`, **`total_paid_tax_incl` (amount to charge)**, `total_products_wt`, `total_shipping`, rows | O2 |
| `ps-order-mark-paid` | `POST order_histories?sendemail=1` `<order_history><id_order/><id_order_state>2</id_order_state>…` | status "Payment accepted"; PrestaShop records a payment for the full total | O3 |
| `ps-payment-set-txn` | `GET order_payments?filter[order_reference]={ref}` then `PATCH order_payments/{id}` `<transaction_id/><payment_method>Breeze</payment_method>` | payment with leonardo's transaction id | O4 |
| `ps-order-thread` | `POST customer_threads` `<id_customer/><id_order/><email/><token/><status>open</status>…` | thread id (once per order) | O5 |
| `ps-order-message` | `POST customer_messages` `<id_customer_thread/><id_employee>1</id_employee><message/><private>0</private>` | message to the buyer, shown on the order | O6 |

Tested: cart of 2 × product 3 + 1 × T-shirt variant → order 12, **total 91.77 RON (tax 14.65)**, stock 1492 → 1490 when the order was created.

## 8. Fulfilment / tracking
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-order-set-tracking` | `GET order_carriers?filter[id_order]={id}` then `PATCH order_carriers/{id}` `<tracking_number/>` | tracking number on the order | T1 |
| `ps-order-mark-shipped` | `POST order_histories?sendemail=1` `id_order_state=4` | "Shipped" (buyer gets the shipped email with tracking) | T2 |
| `ps-order-mark-delivered` | `POST order_histories` `id_order_state=5` | "Delivered" | T3 |
| `ps-order-by-reference` | `GET orders?filter[reference]={ref}` | order by its reference (e.g. `WBEPDFNIK`) | T4 |
| `ps-orders-of-customer` | `GET orders?filter[id_customer]={id}&sort=[id_DESC]` | a buyer's orders. Search by email: `ps-customer-find` first. | T5 |
| `ps-customer-by-phone` | `GET addresses?filter[phone]={phone}` | customer id(s) for a phone number | T6 |
| `ps-order-timeline` | `GET order_histories?filter[id_order]={id}&sort=[id_ASC]` | status history (tested: 14 → 2 → 4 → 5) | T7 |
| `ps-orders-changed` | `GET orders?filter[date_upd]=[{from},{to}]&date=1&sort=[date_upd_DESC]` | orders changed since the last poll (no webhooks in core) | T8 |

## 9. Cancel / refund
| Executor | Call | Returns | Test |
|---|---|---|---|
| `ps-order-cancel` | `POST order_histories` `id_order_state=6` | "Canceled"; **stock is put back** (tested 1487 → 1490) | R1 |
| `ps-order-credit-slip` | `POST order_slip` `<id_customer/><id_order/><amount/><total_products_tax_incl/>…<partial>1</partial>` | credit slip (refund record). leonardo returns the money itself. | R2 |
| `ps-order-mark-refunded` | `POST order_histories` `id_order_state=7` | "Refunded" | R3 |
| `ps-order-slips` | `GET order_slip?filter[id_order]={id}` | refunds on an order | R4 |

## Journey → executors
```
onboard     ps-config, ps-currencies, ps-country/states, ps-carriers, ps-order-statuses,
            ps-create-await-status + ps-set-api-order-status (one time)
catalog     ps-products-list → ps-combinations, ps-option-values, ps-stock, ps-categories, ps-specific-prices, ps-images
chat        (leonardo index) + ps-products-price / ps-products-stock for live data
checkout    ps-customer-find/create → ps-address-create → ps-cart-create / ps-cart-update
            → ps-order-create → ps-order-get (amount to charge)
pay         leonardo payment → ps-order-mark-paid → ps-payment-set-txn (+ ps-order-message)
            failed → ps-order-cancel
after       ps-order-set-tracking → ps-order-mark-shipped → ps-order-mark-delivered;
            ps-order-by-reference / ps-orders-of-customer / ps-order-timeline; ps-orders-changed (poll)
refund      ps-order-credit-slip → ps-order-mark-refunded
```

## Compared with WooCommerce
| | WooCommerce | PrestaShop |
|---|---|---|
| Cart totals before the order | ✅ Store API cart gives subtotal, shipping, tax, discount | ❌ none; total only after `POST orders` |
| Cart → order | `POST /wc/store/v1/checkout` → `on-hold` | `POST orders` → custom "awaiting" status (one-time setup) |
| Stock held while waiting for payment | ✅ at checkout | ✅ at order creation |
| Coupon codes via API | ✅ `cart/apply-coupon` | ❌ needs a module |
| Request body | JSON | **XML** |
| Shipment tracking | order meta + notes | `order_carriers.tracking_number` + "Shipped" status |
| Refund record | `POST …/refunds` | `POST order_slip` + "Refunded" status |
| Webhooks | ✅ `/wc/v3/webhooks` | ❌ poll `orders?filter[date_upd]` |
| Login for guests | not needed | a customer + address must be created |

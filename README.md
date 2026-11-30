# Test stores

Real e-commerce platforms in Docker, for testing leonardo's executor-based agentic commerce. Each folder is a separate store: run only the ones you need.

| Folder | Platform | URL | Containers | First run | Memory |
|---|---|---|---|---|---|
| `woocommerce/` | WooCommerce 11.3.1 on WordPress 7.1.5 | http://localhost:8081 | 2 | ~5 min | ~0.6 GB |
| `prestashop/` | PrestaShop 8.2.9 | http://localhost:8082 | 2 | ~5 min | ~0.7 GB |
| `magento/` | Magento Open Source 2.4.8-p5 | http://localhost:8083 | 3 | 20–30 min | ~3 GB |
| `opencart/` | OpenCart 4.1.0.4 | http://localhost:8084 | 2 | ~5 min | ~0.5 GB |
| `openmage/` | OpenMage LTS 20.19.1 (Magento 1) | http://localhost:8086 | 2 | ~5 min | ~0.5 GB |

Admin logins are `admin` / `Admin12345!` everywhere; PrestaShop uses `admin@example.com`, and OpenMage's password is `Admin12345!Admin` (it needs 14+ characters). These are local test passwords only.

## Use
```bash
cd woocommerce
chmod +x setup.sh
./setup.sh            # install the first time, start afterwards
```
Every folder has the same commands:

| Command | Does |
|---|---|
| `./setup.sh` | install on the first run, start on later runs |
| `./setup.sh status` | show this store's containers |
| `./setup.sh creds` | print this store's API credentials |
| `./setup.sh test` | check the store's API answers |
| `./setup.sh logs` | follow the logs |
| `./setup.sh stop` | stop (data kept) |
| `./setup.sh reset` | delete this store's containers and data (asks first) |

Use `sudo ./setup.sh` if your user isn't in the `docker` group (or run `sudo usermod -aG docker $USER` once, then log in again).

## Requirements
- Docker Engine + the compose plugin (`docker compose version`)
- `curl` and `openssl`
- Internet access on the first run
- RAM: ~5–6 GB for all four together; Magento alone ~3 GB

## Notes
- Containers restart by themselves (`restart: unless-stopped`) until you `./setup.sh stop` them. After a reboot they come back if Docker starts at boot.
- Each store has its own network and volumes, so resetting one never touches another.
- Each folder's `README.md` lists that store's API calls and the problems you might hit.

## Share a store through a tunnel
Every store answers on whatever host a request comes in on, so the same store works at `http://localhost:808x` and through a tunnel at the same time, with no redirect back to localhost:
```bash
cloudflared tunnel --url http://localhost:8081     # prints https://<random>.trycloudflare.com
```
Only the web port needs the tunnel: the database and the backend run inside Docker, and the store's PHP talks to them over the compose network. The tunnel's HTTPS is honoured through `X-Forwarded-Proto` (`tunnel/apache-forwarded-https.conf`), so pages, links and assets are `https://`. A quick tunnel's URL changes on every restart; that is fine for the stores, but update anything you configured with the old URL.

How each store does it (re-run `./setup.sh` in a folder after pulling to apply it to an existing install):

| Store | How it follows the request host |
|---|---|
| WooCommerce | `WP_HOME` / `WP_SITEURL` built from the request in `WORDPRESS_CONFIG_EXTRA` (`docker-compose.yml`) |
| PrestaShop | `override/` (mounted): `Shop`, `ShopUrl` and the main menu use the request host; Smarty cache off |
| Magento | base URL `{{base_url}}`; the cache namespace in `app/etc/env.php` gets one suffix per host, so all caches stay on. `bin/magento cache:enable/disable` and `setup:*` rewrite `env.php`: run `./setup.sh` again after them |
| OpenCart | `HTTP_SERVER` / `HTTP_CATALOG` in both `config.php` files built from the request |
| OpenMage | base URL `{{base_url}}`; `config` and `block_html` caches off, since they keep the first host's URLs |

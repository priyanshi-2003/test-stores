#!/usr/bin/env bash
# OpenMage LTS (Magento 1 fork) test store: http://localhost:8086
#
#   ./setup.sh          install on the first run, just start on later runs
#   ./setup.sh status   show the containers
#   ./setup.sh creds    print the API credentials
#   ./setup.sh logs     follow the container logs (Ctrl+C to leave)
#   ./setup.sh stop     stop the store (data kept)
#   ./setup.sh reset    delete the containers AND all store data (asks first)
#
# Safe to re-run. Podman instead of Docker:  DC="podman compose" ./setup.sh

set -euo pipefail
cd "$(dirname "$0")"

read -ra DC <<< "${DC:-docker compose}"
URL=http://localhost:8086
ADMIN_USER=admin
ADMIN_PASS='Admin12345!Admin'   # OpenMage needs >= 14 characters
ADMIN_EMAIL=admin@example.com
API_USER=leonardo
CREDS=credentials.env
OM_VERSION=20.19.1   # must match OPENMAGE_VERSION in the Dockerfile

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()  { printf '\033[1;32m    ✔ %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }
dc()  { "${DC[@]}" "$@"; }
om()  { dc exec -T -u www-data -w /var/www/html openmage "$@"; }

wait_http() {
  local url=$1 tries=${2:-60} code=""
  printf '    waiting for %s ' "$url"
  for ((i = 1; i <= tries; i++)); do
    code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "$url" || true)
    case $code in 2??|3??|4??) printf '\n'; return 0 ;; esac
    printf '.'; sleep 5
  done
  printf '\n'; die "$url did not answer (last status: ${code:-none}). Check: ${DC[*]} logs openmage"
}

# JSON-RPC call with HTTP basic auth (API user + key), no session: rpc 'resource.method' '[args]'
rpc() {
  # shellcheck disable=SC1090
  source "$CREDS"
  curl -s -m 60 -u "$OPENMAGE_API_USER:$OPENMAGE_API_KEY" -H 'Content-Type: application/json' \
    -d "{\"jsonrpc\":\"2.0\",\"method\":\"call\",\"params\":[null,\"$1\",${2:-[]}],\"id\":1}" "$URL/api.php?type=jsonrpc"
}

follow_host() {
  # The installer stores http://localhost:8086/ as the base URL, and OpenMage redirects every
  # other host there, so a visitor arriving through a tunnel is sent back to localhost.
  # OpenMage's own {{base_url}} placeholder resolves to the request's scheme and host instead,
  # so localhost and any tunnel URL both work. Two caches are turned off because they would
  # keep the first visitor's host: "config" (it stores each store's resolved base URL) and
  # "block_html" (rendered menus and links). Pages stay fast enough for a test store.
  om php -r '
    require "app/Mage.php"; Mage::app("admin");
    $c = Mage::getConfig();
    $c->saveConfig("web/unsecure/base_url", "{{base_url}}");
    $c->saveConfig("web/secure/base_url", "{{base_url}}");
    $use = Mage::app()->useCache();
    $use["config"] = 0;
    $use["block_html"] = 0;
    Mage::app()->saveUseCache($use);
    Mage::app()->getCacheInstance()->flush();'
  ok "the store follows the request host (localhost or a tunnel)"
}

install() {
  command -v curl >/dev/null || die "curl is not installed"
  log "Building the image (first time ~5 min) and starting containers"
  dc up -d --build
  wait_http "$URL/" 60

  local have
  have=$(om php -r 'require "app/Mage.php"; echo Mage::getOpenMageVersion();' 2>/dev/null || true)
  [ "$have" = "$OM_VERSION" ] || die "OpenMage files are '$have', expected $OM_VERSION. Run ./setup.sh reset"

  if ! om php -r 'require "app/Mage.php"; exit(Mage::isInstalled() ? 0 : 1);'; then
    log "Installing OpenMage $have"
    om rm -f app/etc/local.xml   # a leftover from a failed install would block the installer
    om php install.php -- --license_agreement_accepted yes --locale en_US --timezone Europe/Bucharest \
      --default_currency USD --db_host db --db_name openmage --db_user root --db_pass root \
      --url "$URL/" --use_rewrites yes --use_secure no --secure_base_url "$URL/" --use_secure_admin no \
      --skip_url_validation yes --admin_firstname Admin --admin_lastname User \
      --admin_email "$ADMIN_EMAIL" --admin_username "$ADMIN_USER" --admin_password "$ADMIN_PASS"
  fi
  ok "OpenMage $have installed"
  follow_host

  if [ ! -f "$CREDS" ]; then
    log "Creating the API user (role with full access) and a 10% coupon"
    local key
    key=$(openssl rand -hex 16)
    om php -r '
      require "app/Mage.php"; Mage::app("admin");
      [$user, $key] = [$argv[1], $argv[2]];
      $role = Mage::getModel("api/roles")->load("leonardo", "role_name");
      if (!$role->getId()) {
        $role = Mage::getModel("api/roles")->setName("leonardo")->setPid(0)->setRoleType("G")->save();
        Mage::getModel("api/rules")->setRoleId($role->getId())->setResources(["all"])->saveRel();
      }
      $u = Mage::getModel("api/user")->loadByUsername($user);
      $u->addData(["username" => $user, "firstname" => "Leo", "lastname" => "Nardo", "email" => "leonardo@example.com",
                   "api_key" => $key, "api_key_confirmation" => $key, "is_active" => 1])->save();
      $u->setRoleIds([$role->getId()])->setRoleUserId($u->getUserId())->saveRelations();
      $rule = Mage::getModel("salesrule/rule")->load("TEST10", "name");
      if (!$rule->getId()) {
        Mage::getModel("salesrule/rule")->setData(["name" => "TEST10", "is_active" => 1, "website_ids" => [1],
          "customer_group_ids" => [0, 1, 2, 3], "coupon_type" => 2, "coupon_code" => "TEST10",
          "simple_action" => "by_percent", "discount_amount" => 10, "stop_rules_processing" => 0])->save();
      }
      echo "ok";' "$API_USER" "$key" >/dev/null
    cat > "$CREDS" <<EOF
# OpenMage test store: $URL   admin: $URL/admin   login: $ADMIN_USER / $ADMIN_PASS
OPENMAGE_URL=$URL

# API user (System > Web Services > SOAP/XML-RPC Users). JSON-RPC at $URL/api.php?type=jsonrpc
# (the short /api/jsonrpc address is commented out in OpenMage's .htaccess)
# either HTTP basic auth (user:key) with session null, or call "login" [user, key] for a session id.
OPENMAGE_API_USER=$API_USER
OPENMAGE_API_KEY=$key
EOF
    chmod 600 "$CREDS"
    ok "saved to $CREDS"
  fi

  if [ "$(rpc catalog_product.list | python3 -c 'import json,sys; print(len(json.load(sys.stdin).get("result") or []))')" = 0 ]; then
    log "Creating test products through the API"
    local i=0 name price
    while IFS='|' read -r name price; do
      i=$((i + 1))
      rpc catalog_product.create "[\"simple\", 4, \"OM-00$i\", {\"name\":\"$name\",\"price\":$price,\"status\":1,\"visibility\":4,\"weight\":1,\"website_ids\":[1],\"description\":\"Test product: $name.\",\"short_description\":\"$name\",\"tax_class_id\":0,\"stock_data\":{\"qty\":100,\"is_in_stock\":1,\"manage_stock\":1,\"use_config_manage_stock\":0}}]" \
        | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if "result" in d else print(d) or 1)' \
        || die "could not create product OM-00$i"
      ok "OM-00$i  $name  (\$$price)"
    done <<'EOF'
Cotton T-Shirt|25
Running Shoes|89
Leather Wallet|39
Coffee Mug|12
Desk Lamp|45
EOF
  fi

  log "Checking the API"
  rpc catalog_product.list | python3 -c 'import json,sys; d=json.load(sys.stdin); print("    ✔ JSON-RPC catalog_product.list:", len(d["result"]), "products")' \
    || die "JSON-RPC did not answer"
  printf '\n\033[1;32mOpenMage is ready.\033[0m\n  Shop:   %s\n  Admin:  %s/admin   (%s / %s)\n  Keys:   ./%s\n' \
    "$URL" "$URL" "$ADMIN_USER" "$ADMIN_PASS" "$CREDS"
}

case "${1:-}" in
  "")     install ;;
  status) dc ps ;;
  creds)  cat "$CREDS" ;;
  logs)   dc logs -f ;;
  stop)   dc stop ;;
  reset)
    read -rp "Delete the OpenMage containers AND all store data? [y/N] " yn
    [ "$yn" = y ] || exit 0
    dc down -v; rm -f "$CREDS"; ok "reset done" ;;
  *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac

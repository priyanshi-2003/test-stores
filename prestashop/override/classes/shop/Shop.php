<?php
/**
 * Test-store override, mounted into the store by docker-compose.yml. With ShopUrl.php beside
 * it and ../../modules/ps_mainmenu/, it lets the store answer on whatever host the request
 * came in on: localhost:8082, or a tunnel URL (cloudflared, ngrok).
 *
 * PrestaShop looks the request's host up in ps_shop_url and redirects any host it does not
 * know to the stored one (localhost:8082). initialize() lets the core find the shop under its
 * stored domain, and setUrl() then gives every Shop object the request's host, so links,
 * assets, admin redirects and cookies use the host that was actually used.
 *
 * Over an HTTPS tunnel (X-Forwarded-Proto: https, mapped to HTTPS=on by
 * tunnel/apache-forwarded-https.conf) SSL is switched on for that request only, in memory,
 * so links are https:// and PrestaShop does not redirect the page to its http:// address.
 * Nothing is written to the database; CLI runs and plain localhost requests are unchanged.
 */
class Shop extends ShopCore
{
    public static function initialize()
    {
        $host = self::requestHost();
        $stored = $host === null ? null : Db::getInstance()->getValue(
            'SELECT domain FROM ' . _DB_PREFIX_ . 'shop_url WHERE main = 1 AND active = 1
             AND id_shop = ' . (int) Configuration::get('PS_SHOP_DEFAULT')
        );
        if (!$stored || strcasecmp($stored, $host) === 0) {
            $shop = parent::initialize();
            self::useSslForThisRequest();

            return $shop;
        }

        $forwarded = $_SERVER['HTTP_X_FORWARDED_HOST'] ?? null;
        $_SERVER['HTTP_HOST'] = $stored;
        unset($_SERVER['HTTP_X_FORWARDED_HOST']);
        try {
            $shop = parent::initialize();
        } finally {
            $_SERVER['HTTP_HOST'] = $host;
            if ($forwarded !== null) {
                $_SERVER['HTTP_X_FORWARDED_HOST'] = $forwarded;
            }
            // Anything cached while the host was swapped holds the stored domain.
            ShopUrl::resetMainDomainCache();
        }

        $shop->domain = $host;
        $shop->domain_ssl = $host;
        self::useSslForThisRequest();

        return $shop;
    }

    public function setUrl()
    {
        if (!parent::setUrl()) {
            return false;
        }
        $host = self::requestHost();
        if ($host !== null) {
            $this->domain = $host;
            $this->domain_ssl = $host;
        }

        return true;
    }

    /** The host this web request came in on; null for CLI runs. */
    public static function requestHost()
    {
        $host = $_SERVER['HTTP_HOST'] ?? '';

        return $host === '' || Tools::isPHPCLI() ? null : $host;
    }

    private static function useSslForThisRequest()
    {
        if (Tools::usingSecureMode()) {
            Configuration::set('PS_SSL_ENABLED', 1, 0, 0);
            Configuration::set('PS_SSL_ENABLED_EVERYWHERE', 1, 0, 0);
        }
    }
}

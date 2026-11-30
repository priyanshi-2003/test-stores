<?php
/**
 * Test-store override, the other half of Shop.php beside it.
 *
 * Image, theme-asset and upload URLs are built from the shop's "main domain", which
 * PrestaShop reads from ps_shop_url (localhost:8082). For a web request this answers with
 * the host the request came in on instead, so those URLs work through a tunnel too.
 * CLI runs keep the stored domain.
 */
class ShopUrl extends ShopUrlCore
{
    public static function cacheMainDomainForShop($id_shop)
    {
        parent::cacheMainDomainForShop($id_shop);

        $host = Shop::requestHost();
        if ($host !== null && !empty(self::$main_domain[(int) $id_shop])) {
            self::$main_domain[(int) $id_shop] = $host;
            self::$main_domain_ssl[(int) $id_shop] = $host;
        }
    }
}

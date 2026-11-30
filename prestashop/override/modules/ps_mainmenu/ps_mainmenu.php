<?php
/**
 * Test-store override of the main menu module (see override/classes/shop/Shop.php).
 *
 * ps_mainmenu caches the rendered menu, absolute links included, in one JSON file per
 * language and customer group, so the first host to load a page fixed the links for every
 * other host. This gives each request host (and scheme) its own cache folder, so localhost
 * and a tunnel URL each get links of their own.
 */
if (!defined('_PS_VERSION_')) {
    exit;
}

class Ps_MainMenuOverride extends Ps_MainMenu
{
    protected function getCacheDirectory()
    {
        $dir = parent::getCacheDirectory();
        $host = Shop::requestHost();
        if ($host === null) {
            return $dir;
        }
        $dir .= '/' . substr(md5((Tools::usingSecureMode() ? 'https://' : 'http://') . strtolower($host)), 0, 8);
        if (!is_dir($dir)) {
            mkdir($dir, 0775, true);
        }

        return $dir;
    }
}

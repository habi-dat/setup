<?php
/*
 * Rewrites a DokuWiki conf/ directory from LDAP login (authldap, user names =
 * LDAP cn) to habidat-auth SAML login (user names = LDAP uid, lowercased).
 *
 *   php migrate-auth.php <conf-dir> <users.ldif>
 *
 * <users.ldif> is `ldapsearch -LLL -o ldif-wrap=no ... cn uid` over the user
 * tree. Changes:
 *   - acl.auth.php: users mapped cn -> uid, groups lowercased the way the saml
 *     plugin cleans them. @ALL stays as it is.
 *   - local.php: superuser and manager mapped the same way; authtype and all
 *     authldap/authmysql/authpgsql settings removed (authtype now comes from
 *     local.protected.php).
 * Edits in place: the caller works on a copy. Prints a report; names it could not
 * map are listed as WARNING lines and kept, lowercased.
 */

if ($argc !== 3) {
    fwrite(STDERR, "usage: php migrate-auth.php <conf-dir> <users.ldif>\n");
    exit(2);
}
[$_, $confDir, $ldifFile] = $argv;

// --- LDAP users: lowercase cn -> uid ---------------------------------------
$cnToUid = [];
$uids = [];
$entry = [];
$flush = function () use (&$entry, &$cnToUid, &$uids) {
    if (!empty($entry['uid'])) {
        $uid = $entry['uid'][0];
        $uids[mb_strtolower($uid)] = $uid;
        foreach ($entry['cn'] ?? [] as $cn) {
            $key = mb_strtolower($cn);
            if (isset($cnToUid[$key]) && $cnToUid[$key] !== $uid) {
                $cnToUid[$key] = null; // ambiguous: two users share this cn
            } else {
                $cnToUid[$key] = $uid;
            }
        }
    }
    $entry = [];
};
foreach (file($ldifFile, FILE_IGNORE_NEW_LINES) as $line) {
    if (trim($line) === '') { $flush(); continue; }
    if (!preg_match('/^(cn|uid)(::?)\s*(.*)$/i', $line, $m)) continue;
    $value = $m[2] === '::' ? base64_decode($m[3]) : $m[3];
    $entry[strtolower($m[1])][] = $value;
}
$flush();

// --- name mapping -----------------------------------------------------------
$warnings = [];
$changes = [];

// What the saml plugin does to group names (lowercase on, strip , / # ; :).
function clean_group(string $g): string {
    return str_replace([',', '/', '#', ';', ':'], '', mb_strtolower($g));
}

function map_name(string $name, array $cnToUid, array $uids, array &$warnings): string {
    if ($name === '@ALL') return $name;
    if (str_starts_with($name, '@')) return '@' . clean_group(substr($name, 1));
    $key = mb_strtolower($name);
    if (array_key_exists($key, $cnToUid)) {
        if ($cnToUid[$key] !== null) return mb_strtolower($cnToUid[$key]);
        $warnings[] = "user '$name' is the cn of several LDAP users; kept as '$key'";
        return $key;
    }
    if (isset($uids[$key])) return $key;
    $warnings[] = "user '$name' not found in LDAP; kept as '$key'";
    return $key;
}

// DokuWiki's auth_nameencode / auth_namedecode (inc/auth.php).
function name_encode(string $name): string {
    $group = str_starts_with($name, '@');
    $body = $group ? substr($name, 1) : $name;
    $body = preg_replace_callback(
        '/([\x00-\x2f\x3a-\x40\x5b-\x60\x7b-\x7f])/',
        fn($m) => '%' . dechex(ord($m[1])),
        $body
    );
    return ($group ? '@' : '') . $body;
}
function name_decode(string $name): string {
    return preg_replace_callback('/%([0-9a-f]{2})/i', fn($m) => chr(hexdec($m[1])), $name);
}

// --- acl.auth.php -----------------------------------------------------------
$aclFile = "$confDir/acl.auth.php";
if (is_file($aclFile)) {
    $out = [];
    $seen = [];
    foreach (file($aclFile, FILE_IGNORE_NEW_LINES) as $line) {
        $body = preg_replace('/#.*$/', '', $line);
        if (trim($body) === '') { $out[] = $line; continue; }
        $parts = preg_split('/\s+/', trim($body));
        if (count($parts) !== 3) { $out[] = $line; continue; }
        [$scope, $who, $perm] = $parts;
        $old = name_decode($who);
        $new = map_name($old, $cnToUid, $uids, $warnings);
        $key = "$scope\t$new";
        if (isset($seen[$key])) {
            $warnings[] = "ACL $scope: '$old' maps to '$new', which already has a rule there; kept the higher permission";
            $seen[$key]['perm'] = max((int)$perm, $seen[$key]['perm']);
            $out[$seen[$key]['index']] = sprintf("%-30s %-25s %d", $scope, name_encode($new), $seen[$key]['perm']);
            continue;
        }
        if ($new !== $old) $changes[] = "ACL $scope: $old -> $new";
        $seen[$key] = ['index' => count($out), 'perm' => (int)$perm];
        $out[] = sprintf("%-30s %-25s %d", $scope, name_encode($new), $perm);
    }
    file_put_contents($aclFile, implode("\n", $out) . "\n");
}

// --- local.php ------------------------------------------------------------
$localFile = "$confDir/local.php";
if (is_file($localFile)) {
    $conf = [];
    (function () use ($localFile, &$conf) { include $localFile; })();

    $out = [];
    $mapped = [];
    foreach (file($localFile, FILE_IGNORE_NEW_LINES) as $line) {
        if (preg_match('/^\s*\$conf\[\'(superuser|manager)\'\]/', $line, $m)) {
            $list = array_filter(array_map('trim', explode(',', (string)($conf[$m[1]] ?? ''))), 'strlen');
            $new = [];
            foreach ($list as $n) $new[] = map_name($n, $cnToUid, $uids, $warnings);
            $new = array_values(array_unique($new));
            $value = implode(',', $new);
            $changes[] = "$m[1]: " . implode(',', $list) . " -> $value";
            $out[] = "\$conf['$m[1]'] = " . var_export($value, true) . ';';
            continue;
        }
        if (preg_match('/^\s*\$conf\[\'authtype\'\]/', $line)
            || preg_match('/^\s*\$conf\[\'plugin\'\]\[\'(authldap|authmysql|authpgsql)\'\]/', $line)) {
            $changes[] = 'local.php: removed ' . trim(preg_replace('/(bindpw\'\]\s*=\s*).*/', '$1...', $line));
            continue;
        }
        $out[] = $line;
    }
    file_put_contents($localFile, implode("\n", $out) . "\n");
}

foreach ($changes as $c) echo "  $c\n";
foreach (array_unique($warnings) as $w) echo "  WARNING: $w\n";

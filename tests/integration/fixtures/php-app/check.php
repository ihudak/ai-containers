<?php
// Cases 820/825: Composer's autoloader found the path-repository package, and
// pdo_mysql reached the variant's server as root with no password over TCP.
declare(strict_types=1);

require __DIR__ . '/vendor/autoload.php';

use AiContainers\Fixture\Hello;

$pdo = new PDO('mysql:host=127.0.0.1;port=3306', 'root', '', [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]);
echo Hello::ok(), ' ', $pdo->query('SELECT 1')->fetchColumn(), "\n";

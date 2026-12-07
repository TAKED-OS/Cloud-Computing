<?php
// Invoked by the local check against an isolated PostgreSQL instance.
require $argv[1] . '/src/bootstrap.php';

$marker = 'IND-KMS-baseline-synthetic-marker';
$row = capsule_create([
    'user_id' => 1,
    'title' => 'Synthetic baseline capsule',
    'message' => $marker,
    'open_at_utc' => new DateTimeImmutable('+1 hour'),
    'is_public' => false,
    'recipient_email' => '',
    'file_path' => null,
    'file_name' => null,
    'file_mime' => null,
]);
$stored = db_query('SELECT message FROM capsules WHERE id = ?', [$row['id']])->fetchColumn();
$matches = (int) ($stored === $marker);
echo json_encode([
    'environment' => 'isolated local PostgreSQL',
    'sample_size' => 1,
    'rows_with_readable_marker' => $matches,
    'sealed' => $row['opened_at'] === null,
], JSON_THROW_ON_ERROR | JSON_PRETTY_PRINT), PHP_EOL;
exit($matches === 1 && $row['opened_at'] === null ? 0 : 1);

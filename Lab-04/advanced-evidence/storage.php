<?php

use Aws\S3\S3Client;

function storage_s3(): S3Client
{
    static $client = null;
    return $client ??= new S3Client([
        'version' => 'latest',
        'region' => config('AWS_REGION', 'eu-central-1'),
    ]);
}

function storage_save(array $uploadedFile, string $extension): string
{
    $path = $uploadedFile['tmp_name'];
    if (!is_uploaded_file($path)) {
        throw new RuntimeException('Missing uploaded file.');
    }

    $name = bin2hex(random_bytes(16)) . '.' . $extension;
    $mime = (new finfo(FILEINFO_MIME_TYPE))->file($path) ?: 'application/octet-stream';
    storage_s3()->putObject([
        'Bucket' => config('S3_BUCKET'),
        'Key' => 'uploads/' . $name,
        'SourceFile' => $path,
        'ContentType' => $mime,
    ]);
    return $name;
}

function storage_delete(?string $storedName): void
{
    if ($storedName === null || $storedName === '') {
        return;
    }

    storage_s3()->deleteObject([
        'Bucket' => config('S3_BUCKET'),
        'Key' => 'uploads/' . basename($storedName),
    ]);
}

function storage_stream(string $storedName, string $mime, string $downloadName, string $disposition): void
{
    $asciiName = preg_replace('/[^A-Za-z0-9._ -]/', '_', $downloadName);
    $contentDisposition = sprintf(
        "%s; filename=\"%s\"; filename*=UTF-8''%s",
        $disposition,
        $asciiName,
        rawurlencode($downloadName)
    );
    $client = storage_s3();
    $command = $client->getCommand('GetObject', [
        'Bucket' => config('S3_BUCKET'),
        'Key' => 'uploads/' . basename($storedName),
        'ResponseContentType' => $mime,
        'ResponseContentDisposition' => $contentDisposition,
    ]);
    $request = $client->createPresignedRequest($command, '+5 minutes');
    header('Cache-Control: private, no-store');
    header('Location: ' . (string) $request->getUri(), true, 302);
}

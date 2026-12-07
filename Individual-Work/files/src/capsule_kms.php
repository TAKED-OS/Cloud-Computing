<?php
// AWS credentials are resolved by the SDK from the EC2 instance role.

use Aws\Exception\AwsException;
use Aws\Kms\KmsClient;

const CAPSULE_KMS_MAX_MESSAGE_BYTES = 4096;

function capsule_kms_client(): KmsClient
{
    $region = config('AWS_REGION');
    if ($region === null) {
        throw new RuntimeException('AWS_REGION is required for capsule message encryption.');
    }
    return new KmsClient([
        'version' => '2014-11-01',
        'region' => $region,
        'retries' => 1,
        'http' => ['connect_timeout' => 2, 'timeout' => 4],
    ]);
}

function capsule_kms_key(): string
{
    $key = config('CAPSULE_KMS_KEY_ARN');
    if ($key === null) {
        throw new RuntimeException('CAPSULE_KMS_KEY_ARN is required for capsule message encryption.');
    }
    return $key;
}

function capsule_kms_context(int $capsuleId): array
{
    return ['Purpose' => 'timecapsule-message', 'CapsuleId' => (string) $capsuleId];
}

function capsule_kms_encrypt(string $message, int $capsuleId): string
{
    $key = capsule_kms_key();
    $response = capsule_kms_client()->encrypt([
        'KeyId' => $key,
        'Plaintext' => $message,
        'EncryptionContext' => capsule_kms_context($capsuleId),
    ]);
    return base64_encode($response['CiphertextBlob']);
}

function capsule_kms_decrypt(string $ciphertext, int $capsuleId): string
{
    $blob = base64_decode($ciphertext, true);
    if ($blob === false || $blob === '') {
        throw new RuntimeException('Invalid capsule ciphertext.');
    }
    $key = capsule_kms_key();
    $response = capsule_kms_client()->decrypt([
        'KeyId' => $key,
        'CiphertextBlob' => $blob,
        'EncryptionContext' => capsule_kms_context($capsuleId),
    ]);
    return $response['Plaintext'];
}

function capsule_kms_log_failure(string $operation, Throwable $error): void
{
    // The request and exception body can contain data that should stay out of logs.
    $code = $error instanceof AwsException ? $error->getAwsErrorCode() : null;
    error_log(sprintf('TimeCapsule KMS %s failed (%s)', $operation, $code ?? get_class($error)));
}

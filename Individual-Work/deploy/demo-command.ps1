#Requires -Version 7.0
param(
    [Parameter(Mandatory)][string]$RunDirectory,
    [Parameter(Mandatory)]
    [ValidateSet('InspectAndOpen','Failure','Restore')]
    [string]$Stage
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$env:AWS_PAGER = ''
$lab = (Resolve-Path -LiteralPath $RunDirectory).Path
$opts = @('--profile', 'codex-labs', '--region', 'eu-central-1')
$intent = Get-Content "$lab/intent.json" -Raw | ConvertFrom-Json
$account = aws sts get-caller-identity @opts --query Account --output text
if ($LASTEXITCODE -ne 0 -or $account -ne $intent.account -or $intent.region -ne 'eu-central-1') { throw 'Wrong AWS account or region.' }
$receipt = Get-Content "$lab/prepare-change-set.json" -Raw | ConvertFrom-Json
$target = Get-Content "$lab/demo-target.private.json" -Raw | ConvertFrom-Json
$evidence = Get-Content "$lab/demo-http.json" -Raw | ConvertFrom-Json
$instance = $target.InstanceId
$check = aws ec2 describe-instances --instance-ids $instance @opts --query 'Reservations[0].{owner:OwnerId,instance:Instances[0]}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $check.owner -ne $intent.account -or $check.instance.State.Name -ne 'running' -or
    ($check.instance.Tags | Where-Object Key -eq 'OwnershipToken').Value -ne $intent.OwnershipToken -or
    ($check.instance.Tags | Where-Object Key -eq 'aws:autoscaling:groupName').Value -ne $target.GroupName) {
    throw 'Coursework instance ownership or state did not match'
}
$protected = [int]$evidence.protected_id
$ordinary = [int]$evidence.ordinary_id
if ($protected -lt 1 -or $ordinary -lt 1 -or $protected -eq $ordinary) { throw 'Synthetic capsule receipts invalid' }

$commands = @('set -eu')
switch ($Stage) {
    'InspectAndOpen' {
        $commands += @(
            "runuser -u postgres -- psql -d timecapsule -At -v ON_ERROR_STOP=1 -c `"SELECT (message = 'IND-KMS-baseline-synthetic-marker')::int, (message = '')::int, (message_kms_ciphertext IS NOT NULL)::int, (opened_at IS NULL)::int FROM capsules WHERE id = $protected AND title = 'KMS protected capsule';`""
            "runuser -u postgres -- psql -d timecapsule -At -v ON_ERROR_STOP=1 -c `"UPDATE capsules SET open_at = (now() AT TIME ZONE 'UTC') - interval '30 seconds' WHERE (id = $protected AND title = 'KMS protected capsule') OR (id = $ordinary AND title = 'Ordinary capsule');`""
        )
    }
    'Failure' {
        $invalid = "arn:aws:kms:eu-central-1:$($intent.account):key/00000000-0000-0000-0000-000000000000"
        $commands += @(
            'test ! -e /run/timecapsule-demo.env.good'
            'cp -p /etc/timecapsule-demo.env /run/timecapsule-demo.env.good'
            "sed -i 's|^CAPSULE_KMS_KEY_ARN=.*|CAPSULE_KMS_KEY_ARN=$invalid|' /etc/timecapsule-demo.env"
            'systemctl restart timecapsule-demo'
        )
    }
    'Restore' {
        $commands += @(
            'test -f /run/timecapsule-demo.env.good'
            'cp -p /run/timecapsule-demo.env.good /etc/timecapsule-demo.env'
            'systemctl restart timecapsule-demo'
            'rm /run/timecapsule-demo.env.good'
            'journalctl -u timecapsule-demo --no-pager | grep -E "TimeCapsule KMS (Encrypt|Decrypt) failed \([A-Za-z]+\)" | sed -E "s/^.*(TimeCapsule KMS)/\1/"'
            'runuser -u postgres -- psql -d timecapsule -At -v ON_ERROR_STOP=1 -c "SELECT COUNT(*) FROM capsules WHERE title = ''Failure must not write plaintext'';"'
        )
    }
}
$spec = @{DocumentName='AWS-RunShellScript';InstanceIds=@($instance);Comment="KMS coursework $Stage";Parameters=@{commands=$commands}}
$spec | ConvertTo-Json -Depth 6 | Set-Content "$lab/demo-command.private.json" -Encoding utf8
$commandId = aws ssm send-command --cli-input-json "file://$lab/demo-command.private.json" @opts --query Command.CommandId --output text
if ($LASTEXITCODE -ne 0) { throw "Failed to start $Stage" }
aws ssm wait command-executed --instance-id $instance --command-id $commandId @opts
$result = aws ssm get-command-invocation --instance-id $instance --command-id $commandId @opts --query '{status:Status,stdout:StandardOutputContent,stderr:StandardErrorContent}' --output json
if ($LASTEXITCODE -ne 0) { throw "Could not verify $Stage" }
$result | Set-Content "$lab/demo-$Stage.json" -Encoding utf8
if (($result | ConvertFrom-Json).status -ne 'Success') { throw "$Stage did not succeed" }
$result

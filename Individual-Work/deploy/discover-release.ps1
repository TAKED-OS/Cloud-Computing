#Requires -Version 7.0
param([Parameter(Mandatory)][string]$RunDirectory)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$env:AWS_PAGER = ''
$lab = (Resolve-Path -LiteralPath $RunDirectory).Path
$c = Get-Content "$lab/prepare-change-set.json" -Raw | ConvertFrom-Json
$i = Get-Content "$lab/intent.json" -Raw | ConvertFrom-Json
$a = @('--profile','codex-labs','--region','eu-central-1')
$account = aws sts get-caller-identity @a --query Account --output text
if ($LASTEXITCODE -ne 0 -or $account -ne $i.account -or $i.region -ne 'eu-central-1') { throw 'Wrong AWS account or region.' }

$stack = aws cloudformation describe-stacks --stack-name $c.StackId @a --query 'Stacks[0].{status:StackStatus,tags:Tags,outputs:Outputs}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $stack.status -ne 'UPDATE_COMPLETE' -or
    ($stack.tags | Where-Object Key -eq OwnershipToken).Value -ne $i.OwnershipToken) { throw "Release stack not ready: $($stack.status)" }
$groupName = ($stack.outputs | Where-Object OutputKey -eq GroupName).OutputValue
if (!$groupName) { throw 'No release ASG output' }
$group = aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $groupName @a --query 'AutoScalingGroups[0]' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $group.Instances.Count -ne 1 -or $group.Instances[0].LifecycleState -ne 'InService' -or
    ($group.Tags | Where-Object Key -eq OwnershipToken).Value -ne $i.OwnershipToken) { throw 'Expected one in-service coursework instance' }
$instanceId = $group.Instances[0].InstanceId
$image = Get-Content "$lab/ami-details.json" -Raw | ConvertFrom-Json
$hostInfo = aws ec2 describe-instances --instance-ids $instanceId @a --query 'Reservations[0].{owner:OwnerId,instance:Instances[0]}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $hostInfo.owner -ne $i.account -or $hostInfo.instance.ImageId -ne $image.id -or
    $hostInfo.instance.MetadataOptions.HttpTokens -ne 'required' -or
    ($hostInfo.instance.Tags | Where-Object Key -eq OwnershipToken).Value -ne $i.OwnershipToken) { throw 'Released instance did not match AMI and ownership' }
$ip = $hostInfo.instance.PublicIpAddress
if ($ip -notmatch '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$') { throw 'Release demo IP unavailable' }
$endpoint = "http://${ip}:8080"
[pscustomobject]@{GroupName=$groupName;InstanceId=$instanceId;AmiId=$image.id;Url=$endpoint} | ConvertTo-Json | Set-Content "$lab/demo-target.private.json" -Encoding utf8
$pending = $true
for ($attempt = 0; $attempt -lt 12 -and $pending; $attempt++) {
    try {
        $health = Invoke-RestMethod "$endpoint/health" -TimeoutSec 5
        if ($health.status -eq 'ok' -and $health.db -eq 'ok') { $pending = $false }
    } catch {
        Start-Sleep -Seconds 5
    }
}
if ($pending) { throw 'HTTP readiness was not verified' }
[pscustomobject]@{ASG='InService';exactAmi=$true;imdsv2='required';app='ok';database='ok';url=$endpoint} | ConvertTo-Json | Tee-Object -FilePath "$lab/release-proof.json"

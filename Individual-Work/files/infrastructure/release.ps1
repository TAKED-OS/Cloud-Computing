#Requires -Version 7.0
param([Parameter(Mandatory)][string]$RunDirectory)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$env:AWS_PAGER = ''
$lab = (Resolve-Path -LiteralPath $RunDirectory).Path
$intent = Get-Content "$lab/intent.json" -Raw | ConvertFrom-Json
$receipt = Get-Content "$lab/prepare-change-set.json" -Raw | ConvertFrom-Json
$opts = @('--profile', 'codex-labs', '--region', 'eu-central-1')
$account = aws sts get-caller-identity @opts --query Account --output text
if ($LASTEXITCODE -ne 0 -or $account -ne $intent.account -or $intent.region -ne 'eu-central-1') { throw 'Wrong AWS account or region.' }
$stack = aws cloudformation describe-stacks --stack-name $receipt.StackId @opts --query 'Stacks[0].{state:StackStatus,tags:Tags,outputs:Outputs}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $stack.state -ne 'UPDATE_COMPLETE' -or
    ($stack.tags | Where-Object Key -eq 'OwnershipToken').Value -ne $intent.OwnershipToken) {
    throw "Builder stack is not ready or ownership failed: $($stack.state)"
}
$builder = ($stack.outputs | Where-Object OutputKey -eq 'BuilderId').OutputValue
if ($builder -notmatch '^i-[a-f0-9]+$') { throw 'Builder receipt not present' }
if (Test-Path -LiteralPath "$lab/ami-receipt.json") { throw 'An AMI was already requested. Check its receipt before retrying.' }
$builderInfo = aws ec2 describe-instances --instance-ids $builder @opts --query 'Reservations[0].{owner:OwnerId,instance:Instances[0]}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $builderInfo.owner -ne $intent.account -or $builderInfo.instance.State.Name -ne 'running' -or
    ($builderInfo.instance.Tags | Where-Object Key -eq 'OwnershipToken').Value -ne $intent.OwnershipToken) {
    throw 'Builder instance ownership or state could not be confirmed.'
}
$online = $false
for ($attempt = 0; $attempt -lt 12 -and !$online; $attempt++) {
    $ping = aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$builder" @opts --query 'InstanceInformationList[0].PingStatus' --output text
    if ($LASTEXITCODE -ne 0) { throw 'Unable to check Systems Manager connectivity.' }
    $online = $ping -eq 'Online'
    if (!$online) { Start-Sleep -Seconds 5 }
}
if (!$online) { throw 'Builder is not online in Systems Manager yet.' }
$verification = @{
    DocumentName = 'AWS-RunShellScript'
    InstanceIds = @($builder)
    Comment = 'Check coursework image marker and clean PostgreSQL template'
    Parameters = @{
        commands = @(
            'set -eu'
            'for attempt in $(seq 1 12); do test -f /var/lib/timecapsule-image-ready && break; sleep 5; done; test -f /var/lib/timecapsule-image-ready'
            'test -f /opt/timecapsule/vendor/autoload.php'
            'test ! -e /var/lib/pgsql/data/PG_VERSION'
            'php -r ''exit(extension_loaded("pdo_pgsql") && extension_loaded("mbstring") && extension_loaded("simplexml") ? 0 : 1);'''
            'echo READY'
        )
    }
}
$verification | ConvertTo-Json -Depth 6 | Set-Content "$lab/builder-check.json" -Encoding utf8
$command = aws ssm send-command --cli-input-json "file://$lab/builder-check.json" @opts --query Command.CommandId --output text
if ($LASTEXITCODE -ne 0) { throw 'Could not verify the builder' }
aws ssm wait command-executed --command-id $command --instance-id $builder @opts
$ready = aws ssm get-command-invocation --command-id $command --instance-id $builder @opts --query '{status:Status,output:StandardOutputContent}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $ready.status -ne 'Success' -or $ready.output.Trim() -ne 'READY') { throw 'Builder is not ready for imaging' }

$tags = @('image', 'snapshot') | ForEach-Object {
    "ResourceType=$_,Tags=[{Key=Lab,Value=individual},{Key=LabId,Value=$($intent.LabId)},{Key=OwnershipToken,Value=$($intent.OwnershipToken)}]"
}
$dry = aws ec2 create-image --instance-id $builder --name "$($intent.LabId)-ami" --tag-specifications $tags --dry-run @opts 2>&1
if ($LASTEXITCODE -eq 0 -or ($dry -join ' ') -notmatch 'DryRunOperation') { throw "CreateImage authorization failed: $($dry -join ' ')" }
$image = aws ec2 create-image --instance-id $builder --name "$($intent.LabId)-ami" --description 'Isolated TimeCapsule KMS coursework, no database data' --tag-specifications $tags @opts --output json
if ($LASTEXITCODE -ne 0) { throw 'AMI creation failed' }
$image | Set-Content "$lab/ami-receipt.json" -Encoding utf8
$id = ($image | ConvertFrom-Json).ImageId
Write-Output "AMI $id requested after verified builder check."
aws ec2 wait image-available --image-ids $id @opts
if ($LASTEXITCODE -ne 0) { throw 'AMI did not become available' }
$imageDetails = aws ec2 describe-images --owners self --image-ids $id @opts --query 'Images[0].{id:ImageId,owner:OwnerId,state:State,tags:Tags,snapshots:BlockDeviceMappings[].Ebs.SnapshotId}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $imageDetails.owner -ne $intent.account -or $imageDetails.state -ne 'available' -or
    ($imageDetails.tags | Where-Object Key -eq 'OwnershipToken').Value -ne $intent.OwnershipToken) { throw 'AMI ownership check failed' }
$imageDetails | ConvertTo-Json -Depth 8 | Set-Content "$lab/ami-details.json" -Encoding utf8

$params = @('OperatorCidr', 'BaseImage', 'LabId', 'OwnershipToken') |
    ForEach-Object { "ParameterKey=$_,UsePreviousValue=true" }
$params += @('ParameterKey=Stage,ParameterValue=Release', "ParameterKey=ReleaseImage,ParameterValue=$id")
$change = aws cloudformation create-change-set --stack-name $receipt.StackId --change-set-name release --change-set-type UPDATE --use-previous-template --parameters $params --capabilities CAPABILITY_NAMED_IAM @opts --output json
if ($LASTEXITCODE -ne 0) { throw 'Release change set creation failed' }
$change | Set-Content "$lab/release-change-set.json" -Encoding utf8
$changeId = ($change | ConvertFrom-Json).Id
aws cloudformation wait change-set-create-complete --change-set-name $changeId @opts
if ($LASTEXITCODE -ne 0) { throw 'Release change set validation failed' }
$plan = aws cloudformation describe-change-set --change-set-name $changeId @opts --output json | ConvertFrom-Json
$actions = @($plan.Changes | ForEach-Object { "$($_.ResourceChange.LogicalResourceId):$($_.ResourceChange.Action)" } | Sort-Object)
if ($LASTEXITCODE -ne 0 -or $plan.StackId -ne $receipt.StackId -or
    ($actions -join ',') -ne 'Builder:Remove,Launch:Add,ReleaseGroup:Add') { throw "Unexpected release changes: $($actions -join ',')" }
aws cloudformation execute-change-set --change-set-name $changeId @opts
if ($LASTEXITCODE -ne 0) { throw 'Could not execute the release' }
aws cloudformation wait stack-update-complete --stack-name $receipt.StackId @opts
if ($LASTEXITCODE -ne 0) { throw 'Auto Scaling release did not reach UPDATE_COMPLETE.' }
Write-Output 'CloudFormation completed the Auto Scaling release from the verified AMI.'

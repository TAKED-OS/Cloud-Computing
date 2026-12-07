#Requires -Version 7.0
param([Parameter(Mandatory)][string]$RunDirectory)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$env:AWS_PAGER = ''
$lab = (Resolve-Path -LiteralPath $RunDirectory).Path
$i = Get-Content "$lab/intent.json" -Raw | ConvertFrom-Json
$c = Get-Content "$lab/prepare-change-set.json" -Raw | ConvertFrom-Json
$a = @('--profile', 'codex-labs', '--region', 'eu-central-1')
$who = aws sts get-caller-identity @a --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $who.Account -ne $i.account -or $i.region -ne 'eu-central-1' -or
    $who.Arn -notmatch ':iam::[0-9]{12}:user/') { throw 'Wrong AWS account or region.' }

$stack = aws cloudformation describe-stacks --stack-name $c.StackId @a --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $stack.Stacks.Count -ne 1 -or $stack.Stacks[0].StackId -ne $c.StackId -or
    ($stack.Stacks[0].Tags | Where-Object Key -eq OwnershipToken).Value -ne $i.OwnershipToken -or
    ($stack.Stacks[0].Tags | Where-Object Key -eq LabId).Value -ne $i.LabId) { throw 'CloudFormation ownership mismatch' }
$state = $stack.Stacks[0].StackStatus
if ($state -notmatch '^(REVIEW_IN_PROGRESS|CREATE_COMPLETE|UPDATE_COMPLETE|UPDATE_ROLLBACK_COMPLETE|ROLLBACK_COMPLETE|DELETE_FAILED|DELETE_IN_PROGRESS|DELETE_COMPLETE)$') {
    throw "Wait for a stable coursework stack: $state"
}
$resources = aws cloudformation list-stack-resources --stack-name $c.StackId @a --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Could not read exact CloudFormation receipts' }
$resources | ConvertTo-Json -Depth 10 | Set-Content "$lab/final-resource-receipts.private.json" -Encoding utf8
$bucket = ($resources.StackResourceSummaries | Where-Object { $_.LogicalResourceId -eq 'Artifact' -and $_.ResourceStatus -ne 'DELETE_COMPLETE' }).PhysicalResourceId
$keyId = ($resources.StackResourceSummaries | Where-Object LogicalResourceId -eq MessageKey).PhysicalResourceId

if ($state -notin @('DELETE_IN_PROGRESS','DELETE_COMPLETE')) {
    $actions = @('cloudformation:DeleteStack')
    if ($bucket) { $actions += 's3:DeleteObjectVersion' }
    if ($keyId) { $actions += 'kms:ScheduleKeyDeletion' }
    $authorization = aws iam simulate-principal-policy --policy-source-arn $who.Arn --action-names $actions --resource-arns '*' @a --query 'EvaluationResults[].EvalDecision' --output json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or @($authorization).Count -ne $actions.Count -or
        ($authorization | Where-Object { $_ -ne 'allowed' })) { throw 'Cleanup permission check did not pass.' }
    if ($keyId) {
        $tags = aws kms list-resource-tags --key-id $keyId @a --output json | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or ($tags.Tags | Where-Object TagKey -eq OwnershipToken).TagValue -ne $i.OwnershipToken) {
            throw 'KMS key ownership failed'
        }
    }
    if ($bucket) {
        $versions = aws s3api list-object-versions --bucket $bucket --expected-bucket-owner $i.account @a --output json | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or $versions.DeleteMarkers -or @($versions.Versions).Count -gt 1) { throw 'Unknown bucket contents' }
        if ($versions.Versions) {
            $object = Get-Content "$lab/artifact-receipt.json" -Raw | ConvertFrom-Json
            if ($versions.Versions[0].Key -ne 'timecapsule.tgz' -or $versions.Versions[0].VersionId -ne $object.VersionId) {
                throw 'Artifact version ownership failed'
            }
            aws s3api delete-object --bucket $bucket --expected-bucket-owner $i.account --key timecapsule.tgz --version-id $object.VersionId @a | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'Artifact deletion failed' }
        }
    }
    aws cloudformation delete-stack --stack-name $c.StackId @a
    if ($LASTEXITCODE -ne 0) { throw 'Stack delete failed' }
}
if ($state -ne 'DELETE_COMPLETE') {
    aws cloudformation wait stack-delete-complete --stack-name $c.StackId @a
    if ($LASTEXITCODE -ne 0) { throw 'CloudFormation did not confirm cleanup' }
}

$removedImage = $false
$removedSnapshots = @()
if ((Test-Path "$lab/ami-details.json") -or (Test-Path "$lab/ami-receipt.json")) {
    if (Test-Path "$lab/ami-details.json") {
        $image = Get-Content "$lab/ami-details.json" -Raw | ConvertFrom-Json
    } else {
        $image = @{id=(Get-Content "$lab/ami-receipt.json" -Raw | ConvertFrom-Json).ImageId}
    }
    if ($image.id -notmatch '^ami-[a-f0-9]+$') { throw 'Invalid AMI receipt.' }
    $live = aws ec2 describe-images --owners self --filters "Name=image-id,Values=$($image.id)" @a --output json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) { throw 'AMI validation failed' }
    if ($live.Images) {
        if ($live.Images[0].OwnerId -ne $i.account -or
            ($live.Images[0].Tags | Where-Object Key -eq OwnershipToken).Value -ne $i.OwnershipToken) { throw 'AMI ownership failed' }
        if ($live.Images[0].State -ne 'available') { throw 'AMI is still pending or in an unexpected state. Retry cleanup after checking this exact image.' }
        $snapshots = @($live.Images[0].BlockDeviceMappings | ForEach-Object { $_.Ebs.SnapshotId } | Where-Object { $_ })
        if (!$snapshots -or ($image.snapshots -and (Compare-Object $image.snapshots $snapshots))) {
            throw 'The AMI snapshot dependencies could not be confirmed.'
        }
        foreach ($snapshot in $snapshots) {
            $check = aws ec2 describe-snapshots --snapshot-ids $snapshot @a --query 'Snapshots[0]' --output json | ConvertFrom-Json
            if ($LASTEXITCODE -ne 0 -or $check.OwnerId -ne $i.account -or
                ($check.Tags | Where-Object Key -eq OwnershipToken).Value -ne $i.OwnershipToken) { throw 'AMI snapshot ownership failed' }
        }
        $dry = aws ec2 deregister-image --image-id $image.id --delete-associated-snapshots --dry-run @a 2>&1
        if ($LASTEXITCODE -eq 0 -or ($dry -join ' ') -notmatch 'DryRunOperation') { throw 'AMI cleanup authorization failed' }
        $deleted = aws ec2 deregister-image --image-id $image.id --delete-associated-snapshots @a --output json | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0 -or $deleted.Return -ne $true) { throw 'AMI removal not confirmed' }
        $removedImage = $true
        $removedSnapshots = @($deleted.DeleteSnapshotResults | Where-Object ReturnCode -eq success | ForEach-Object SnapshotId)
    }
}
$keyState = 'NotCreated'
if ($keyId) {
    $keyResponse = aws kms describe-key --key-id $keyId @a --query 'KeyMetadata.KeyState' --output text 2>&1
    if ($LASTEXITCODE -eq 0) {
        $keyState = $keyResponse
    } elseif (($keyResponse -join ' ') -match 'NotFoundException') {
        $keyState = 'Deleted'
    } else {
        throw 'Could not verify the final state of the KMS key.'
    }
}
$filter = @("Name=tag:OwnershipToken,Values=$($i.OwnershipToken)", "Name=tag:LabId,Values=$($i.LabId)")
$instances = aws ec2 describe-instances --filters $filter 'Name=instance-state-name,Values=pending,running,shutting-down,stopping,stopped' @a --query 'length(Reservations[].Instances[])' --output text
if ($LASTEXITCODE -ne 0 -or $instances -notmatch '^\d+$') { throw 'Instance check failed.' }
$volumes = aws ec2 describe-volumes --filters $filter @a --query 'length(Volumes)' --output text
if ($LASTEXITCODE -ne 0 -or $volumes -notmatch '^\d+$') { throw 'Volume check failed.' }
$remainingImages = aws ec2 describe-images --owners self --filters $filter @a --query 'length(Images)' --output text
if ($LASTEXITCODE -ne 0 -or $remainingImages -notmatch '^\d+$') { throw 'AMI check failed.' }
$remainingSnapshots = aws ec2 describe-snapshots --owner-ids self --filters $filter @a --query 'length(Snapshots)' --output text
if ($LASTEXITCODE -ne 0 -or $remainingSnapshots -notmatch '^\d+$') { throw 'Snapshot check failed.' }
$status = aws cloudformation describe-stacks --stack-name $c.StackId @a --query 'Stacks[0].StackStatus' --output text
if ($LASTEXITCODE -ne 0) { throw 'Stack status check failed.' }
$result = [ordered]@{stack=$status;key=$keyState;activeInstances=[int]$instances;volumes=[int]$volumes;amis=[int]$remainingImages;snapshots=[int]$remainingSnapshots;removedImage=$removedImage;removedSnapshots=$removedSnapshots}
$result | ConvertTo-Json | Tee-Object -FilePath "$lab/cleanup-result.json"
if ($status -ne 'DELETE_COMPLETE' -or $keyState -notin @('PendingDeletion','Deleted','NotCreated') -or
    $result.activeInstances -ne 0 -or $result.volumes -ne 0 -or $result.amis -ne 0 -or $result.snapshots -ne 0) {
    throw 'Final resource check is incomplete'
}

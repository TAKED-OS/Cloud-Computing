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

$stack = aws cloudformation describe-stacks --stack-name $receipt.StackId @opts --query 'Stacks[0].{state:StackStatus,tags:Tags}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $stack.state -ne 'CREATE_COMPLETE' -or
    ($stack.tags | Where-Object Key -eq 'OwnershipToken').Value -ne $intent.OwnershipToken) {
    throw "Preparation stack is not ready or ownership failed: $($stack.state)"
}
$resources = aws cloudformation list-stack-resources --stack-name $receipt.StackId @opts --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Resource readback failed' }
$resources | ConvertTo-Json -Depth 10 | Set-Content "$lab/prepare-resources.json" -Encoding utf8
$ids = @{}
foreach ($resource in $resources.StackResourceSummaries) {
    $ids[$resource.LogicalResourceId] = $resource.PhysicalResourceId
}
$bucket = $ids.Artifact
$package = Get-Item "$lab/timecapsule.tgz"
if ((Get-FileHash -LiteralPath $package.FullName).Hash -ne $intent.ArtifactSha256) { throw 'Artifact changed since preparation.' }
$versions = aws s3api list-object-versions --bucket $bucket --expected-bucket-owner $intent.account @opts --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $versions.Versions -or $versions.DeleteMarkers) { throw 'Artifact bucket is not confirmed empty' }
$put = aws s3api put-object --bucket $bucket --expected-bucket-owner $intent.account --key timecapsule.tgz --body $package.FullName --content-type application/gzip @opts --output json
if ($LASTEXITCODE -ne 0) { throw 'Artifact upload failed' }
$put | Set-Content "$lab/artifact-receipt.json" -Encoding utf8
$version = ($put | ConvertFrom-Json).VersionId
if (!$version) { throw 'S3 version ID was not returned.' }
$actual = aws s3api head-object --bucket $bucket --expected-bucket-owner $intent.account --key timecapsule.tgz --version-id $version @opts --query ContentLength --output text
if ($LASTEXITCODE -ne 0 -or [long]$actual -ne $package.Length) { throw 'Artifact length not verified' }

$dry = aws ec2 run-instances --image-id $intent.BaseImage --instance-type t3.micro --count 1 --subnet-id $ids.PublicSubnet --security-group-ids $ids.Firewall --iam-instance-profile "Name=$($ids.HostProfile)" --dry-run @opts 2>&1
if ($LASTEXITCODE -eq 0 -or ($dry -join ' ') -notmatch 'DryRunOperation') {
    throw "EC2 authorization failed: $($dry -join ' ')"
}

$params = @('OperatorCidr', 'BaseImage', 'ReleaseImage', 'LabId', 'OwnershipToken') |
    ForEach-Object { "ParameterKey=$_,UsePreviousValue=true" }
$params += 'ParameterKey=Stage,ParameterValue=Build'
$change = aws cloudformation create-change-set --stack-name $receipt.StackId --change-set-name build --change-set-type UPDATE --use-previous-template --parameters $params --capabilities CAPABILITY_NAMED_IAM @opts --output json
if ($LASTEXITCODE -ne 0) { throw 'Builder change set creation failed' }
$change | Set-Content "$lab/build-change-set.json" -Encoding utf8
$changeId = ($change | ConvertFrom-Json).Id
aws cloudformation wait change-set-create-complete --change-set-name $changeId @opts
if ($LASTEXITCODE -ne 0) { throw 'Builder change set validation failed' }
$plan = aws cloudformation describe-change-set --change-set-name $changeId @opts --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $plan.StackId -ne $receipt.StackId -or @($plan.Changes).Count -ne 1 -or
    $plan.Changes[0].ResourceChange.LogicalResourceId -ne 'Builder' -or $plan.Changes[0].ResourceChange.Action -ne 'Add') {
    throw 'Unexpected changes in the builder change set'
}
aws cloudformation execute-change-set --change-set-name $changeId @opts
if ($LASTEXITCODE -ne 0) { throw 'Builder deployment failed' }
aws cloudformation wait stack-update-complete --stack-name $receipt.StackId @opts
if ($LASTEXITCODE -ne 0) { throw 'Builder stack did not reach UPDATE_COMPLETE.' }
Write-Output 'Artifact verified and EC2 returned DryRunOperation. Builder instance created.'

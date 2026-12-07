#Requires -Version 7.0
param(
    [Parameter(Mandatory)][string]$RunDirectory,
    [Parameter(Mandatory)][ValidatePattern('^[0-9]{12}$')][string]$ExpectedAccount,
    [Parameter(Mandatory)][string]$OperatorIPv4
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$env:AWS_PAGER = ''
$lab = (Resolve-Path -LiteralPath $RunDirectory).Path
$package = Get-Item -LiteralPath (Join-Path $lab 'timecapsule.tgz')
foreach ($name in @('intent.json','prepare-change-set.json')) {
    if (Test-Path -LiteralPath (Join-Path $lab $name)) { throw 'Use a new run directory. Preserve the previous receipts.' }
}
$ip = $null
if (![Net.IPAddress]::TryParse($OperatorIPv4, [ref]$ip) -or
    $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
    $ip.ToString() -ne $OperatorIPv4 -or $OperatorIPv4 -eq '0.0.0.0') {
    throw 'Enter the operator public IPv4 address without a CIDR suffix.'
}
$names = @(tar -tzf $package.FullName)
if ($LASTEXITCODE -ne 0 -or !$names -or 'vendor/autoload.php' -notin $names -or
    ($names | Where-Object { $_ -match '(^|/)(\.\.|\.git|\.env[^/]*|\.aws|storage)(/|$)|\.(pem|key|pfx|ppk)$' })) {
    throw 'The archive must contain the selected public app files and vendor, with no local configuration or data.'
}

$a = @('--profile','codex-labs','--region','eu-central-1')
$who = aws sts get-caller-identity @a --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $who.Account -ne $ExpectedAccount -or $who.Arn -notmatch ':iam::[0-9]{12}:user/') {
    throw 'Expected an IAM user in the confirmed coursework account.'
}
$plan = aws freetier get-account-plan-state --profile codex-labs --region us-east-1 --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $plan.accountPlanType -ne 'FREE' -or $plan.accountPlanStatus -ne 'ACTIVE') {
    throw 'An active Free Plan is required.'
}
$budget = aws budgets describe-budget --account-id $ExpectedAccount --budget-name ZeroSpend --profile codex-labs --region us-east-1 --query 'Budget.{name:BudgetName,health:HealthStatus.Status}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $budget.name -ne 'ZeroSpend' -or $budget.health -ne 'HEALTHY') {
    throw 'ZeroSpend could not be confirmed.'
}
$cpu = aws service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A @a --query Quota.Value --output text
if ($LASTEXITCODE -ne 0 -or [double]$cpu -lt 4) { throw 'The regional Standard On-Demand vCPU quota could not cover a two-host overlap.' }
$offer = aws ec2 describe-instance-type-offerings --location-type region --filters Name=instance-type,Values=t3.micro @a --query 'length(InstanceTypeOfferings)' --output text
if ($LASTEXITCODE -ne 0 -or [int]$offer -lt 1) { throw 't3.micro is not offered in the coursework region.' }
$vpcQuota = aws service-quotas list-service-quotas --service-code vpc @a --query "Quotas[?QuotaName=='VPCs per Region'].Value | [0]" --output text
if ($LASTEXITCODE -ne 0 -or $vpcQuota -eq 'None') { throw 'The regional VPC quota could not be verified.' }
$vpcCount = aws ec2 describe-vpcs @a --query 'length(Vpcs)' --output text
if ($LASTEXITCODE -ne 0 -or [int]$vpcCount -ge [int]$vpcQuota) { throw 'No confirmed room for a separate VPC.' }
$kmsQuota = aws service-quotas list-service-quotas --service-code kms @a --query "Quotas[?QuotaName=='Cryptographic operations (symmetric) request rate'].Value | [0]" --output text
if ($LASTEXITCODE -ne 0 -or $kmsQuota -eq 'None' -or [double]$kmsQuota -lt 1) { throw 'The symmetric KMS quota could not be verified.' }
$existing = aws iam list-policies --scope Local @a --query "Policies[?PolicyName=='timecapsule-dev-app-kms'].Arn" --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $existing) { throw 'The coursework policy name is already in use or could not be checked.' }
$actions = @(
    'cloudformation:CreateChangeSet','cloudformation:ExecuteChangeSet','cloudformation:DeleteStack',
    'ec2:RunInstances','ec2:CreateImage','ec2:DeregisterImage','ec2:DeleteSnapshot',
    'ec2:CreateVpc','ec2:CreateSubnet','ec2:CreateRoute','ec2:CreateInternetGateway',
    'ec2:AttachInternetGateway','ec2:CreateRouteTable','ec2:AssociateRouteTable',
    'ec2:CreateSecurityGroup','ec2:CreateLaunchTemplate','ec2:AuthorizeSecurityGroupIngress','ec2:CreateTags',
    'autoscaling:CreateAutoScalingGroup','autoscaling:DeleteAutoScalingGroup',
    'iam:CreateRole','iam:CreatePolicy','iam:CreateInstanceProfile','iam:PassRole',
    'iam:AttachRolePolicy','iam:AddRoleToInstanceProfile','iam:TagRole',
    'kms:CreateKey','kms:TagResource','kms:ScheduleKeyDeletion',
    's3:CreateBucket','s3:PutBucketPolicy','s3:PutBucketVersioning','s3:PutObject','s3:DeleteObjectVersion','ssm:SendCommand'
)
$permissions = aws iam simulate-principal-policy --policy-source-arn $who.Arn --action-names $actions --resource-arns '*' @a --query 'EvaluationResults[].{action:EvalActionName,decision:EvalDecision}' --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or @($permissions).Count -ne $actions.Count -or
    ($permissions | Where-Object decision -ne 'allowed')) { throw 'The preliminary IAM permission check did not pass.' }

$template = Join-Path $PSScriptRoot 'stack.yml'
aws cloudformation validate-template --template-body "file://$template" @a --query Description --output text
if ($LASTEXITCODE -ne 0) { throw 'CloudFormation template validation failed.' }
$ami = aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 @a --query Parameter.Value --output text
if ($LASTEXITCODE -ne 0 -or $ami -notmatch '^ami-[a-f0-9]{17}$') { throw 'Amazon Linux 2023 AMI unavailable.' }

$token = [guid]::NewGuid().ToString('N')
$name = 'timecapsule-dev-individual-' + $token.Substring(0,8)
$cidr = "$OperatorIPv4/32"
[ordered]@{
    account=$ExpectedAccount; region='eu-central-1'; LabId=$name; OwnershipToken=$token
    OperatorCidr=$cidr; BaseImage=$ami; ArtifactSha256=(Get-FileHash -LiteralPath $package.FullName).Hash
} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $lab 'intent.json') -Encoding utf8
$parameters = @(
    "ParameterKey=OperatorCidr,ParameterValue=$cidr", "ParameterKey=BaseImage,ParameterValue=$ami",
    "ParameterKey=ReleaseImage,ParameterValue=$ami", 'ParameterKey=Stage,ParameterValue=Prepare',
    "ParameterKey=LabId,ParameterValue=$name", "ParameterKey=OwnershipToken,ParameterValue=$token"
)
$change = aws cloudformation create-change-set --stack-name $name --change-set-name prepare --change-set-type CREATE --template-body "file://$template" --parameters $parameters --tags Key=Lab,Value=individual "Key=LabId,Value=$name" "Key=OwnershipToken,Value=$token" --capabilities CAPABILITY_NAMED_IAM @a --output json
if ($LASTEXITCODE -ne 0) { throw "Change set creation failed. Keep the intent for $name." }
$change | Set-Content -LiteralPath (Join-Path $lab 'prepare-change-set.json') -Encoding utf8
$receipt = $change | ConvertFrom-Json
aws cloudformation wait change-set-create-complete --change-set-name $receipt.Id @a
if ($LASTEXITCODE -ne 0) { throw 'Prepare change set was not validated.' }
$details = aws cloudformation describe-change-set --change-set-name $receipt.Id @a --output json | ConvertFrom-Json
$expected = @('Attach','Artifact','DefaultRoute','Firewall','Gateway','HostProfile','HostRole','KmsPolicy','MessageKey','Network','PublicSubnet','RouteAssociation','Routes','SecureArtifact')
$actual = @($details.Changes | ForEach-Object { $_.ResourceChange.LogicalResourceId } | Sort-Object)
if ($LASTEXITCODE -ne 0 -or $details.StackId -ne $receipt.StackId -or
    ($actual -join ',') -ne (($expected | Sort-Object) -join ',') -or
    ($details.Changes.ResourceChange | Where-Object Action -ne 'Add') -or
    ($details.Tags | Where-Object Key -eq 'OwnershipToken').Value -ne $token) {
    throw 'Unexpected resource changes in the prepare change set.'
}
aws cloudformation execute-change-set --change-set-name $receipt.Id @a
if ($LASTEXITCODE -ne 0) { throw 'Could not execute the prepare change set.' }
aws cloudformation wait stack-create-complete --stack-name $receipt.StackId @a
if ($LASTEXITCODE -ne 0) { throw 'Could not confirm stack creation. Keep the receipts for cleanup.' }
Write-Output "Prepared $name. No EC2 instance has launched."

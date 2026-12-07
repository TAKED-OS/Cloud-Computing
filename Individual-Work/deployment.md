# Повторный выпуск учебного стенда

Стенд поднимается на время защиты. Схема повторяет выполненный прогон: CloudFormation создаёт отдельные сеть, S3, KMS и IAM, сборочный EC2 готовит AMI, а Auto Scaling запускает из него один рабочий экземпляр с новой PostgreSQL. Исходные TimeCapsule, webserver и лабораторные в этом выпуске не используются. Обновлённые сценарии ниже проверены локально. Новый прогон в AWS для документации не выполнялся.

## До запуска

Понадобятся PowerShell 7, AWS CLI v2, Git, доступ на чтение к приватному репозиторию приложения, PHP 8.3 и Composer, tar, Python 3 и браузер. Команды рассчитаны на Windows. Все рабочие ресурсы запускаются в `eu-central-1` с профилем `codex-labs`. Billing и Budgets читаются через глобальные API в `us-east-1`. Убедитесь, что CLI работает с подтверждённым учебным аккаунтом, Free Plan активен, а текущего лимита EC2 хватает: при смене стадии на короткое время могут работать два t3.micro, по два vCPU каждый.

Запланируйте до двух суммарных экземпляро-часов и завершите работу сразу после показа. Ориентир — до $0,05 до кредитов при таком времени, небольшом архиве и коротком хранении gp3 и снимка. Оценка учитывает EC2, временные IPv4, EBS, хранилище снимка, KMS и S3. ZeroSpend уведомляет о расходах, но сам не выключает стенд. Перед запуском сверяйте актуальный тариф и согласуйте существенные расходы. HTTP доступен только с IPv4 оператора, авторизация в демоприложении отключена, данные используются только синтетические. [EC2](https://aws.amazon.com/ec2/pricing/on-demand/), [EBS](https://aws.amazon.com/ebs/pricing/), [VPC](https://aws.amazon.com/vpc/pricing/), [KMS](https://aws.amazon.com/kms/pricing/)

## Подготовка архива

Откройте PowerShell 7 в папке `Individual-Work` репозитория Cloud Computing. Для каждого запуска создавайте новую локальную папку. В ней хранятся квитанции AWS и адрес стенда. Сохраните её до подтверждения очистки.

```powershell
$deploy = (Resolve-Path ./deploy).Path
$run = Join-Path $env:TEMP ('timecapsule-defense-' + [guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -ItemType Directory -Path $run | Out-Null
$app = Join-Path $run 'app'
gh repo clone TAKED-OS/Individual-Work $app
if ($LASTEXITCODE) { throw 'Приватный репозиторий недоступен' }
git -C $app checkout --detach b7b1011fc8b63db56372add4884c71556368350f
if ($LASTEXITCODE) { throw 'Подтверждённый коммит недоступен' }
composer --working-dir="$app" install --no-dev --no-interaction --prefer-dist --optimize-autoloader
if ($LASTEXITCODE) { throw 'Composer не установил зависимости' }
tar -czf "$run/timecapsule.tgz" -C $app bin database public src views vendor composer.json composer.lock
if ($LASTEXITCODE) { throw 'Архив не создан' }
```

В репозитории приложения `b7b1011` — слитый PR №1. Файлы интеграции KMS и схема БД в нём сверены с артефактом прогона. Архив собирается из перечисленных путей. Файлы окружения, квитанции AWS, прежние загрузки и данные PostgreSQL в него не входят. [PR приложения](https://github.com/TAKED-OS/Individual-Work/pull/1)

## Запуск по стадиям

Перед первой командой подставьте ID учебного аккаунта и свой текущий внешний IPv4 без суффикса `/32`. Эти значения остаются в локальном сеансе. При любой ошибке остановитесь на текущей стадии и перейдите к разделу очистки. Запускайте строки последовательно.

```powershell
$account = Read-Host 'ID учебного AWS-аккаунта'
$operator = Read-Host 'Текущий внешний IPv4'
& "$deploy/prepare.ps1" -RunDirectory $run -ExpectedAccount $account -OperatorIPv4 $operator
& "$deploy/build.ps1" -RunDirectory $run
& "$deploy/release.ps1" -RunDirectory $run
& "$deploy/discover-release.ps1" -RunDirectory $run
```

- `prepare` сверяет аккаунт, Free Plan, ZeroSpend, квоты и права IAM. Затем применяет change set только для отдельной сети, артефакта, ключа и роли. IAM-симуляция и AWS DryRun проверяют разрешения. Доступность на Free Plan подтверждает ответ самого сервиса.
- `build` отправляет проверенный архив одной версией в закрытый S3 и запускает сборочный EC2 после AWS DryRun.
- `release` через Systems Manager проверяет готовность сборочного EC2, создаёт AMI без пользовательских данных и переводит стек на Auto Scaling. Change set добавляет launch template и группу, удаляет сборочный экземпляр.
- `discover-release` сверяет AMI, `InService`, IMDSv2 и ответ приложения с PostgreSQL. При успехе выводит URL.

Для быстрого открытия адреса и проверки используйте тот же терминал.

```powershell
$target = Get-Content "$run/demo-target.private.json" -Raw | ConvertFrom-Json
Invoke-RestMethod "$($target.Url)/health"
Start-Process $target.Url
```

Ожидается HTTP 200 с `status=ok` и `db=ok`. Адрес работает с IPv4, допущенного в security group. Если CloudFormation завершился, а Systems Manager или HTTP ещё не готовы, сверяйте статус именно этого экземпляра и повторяйте только проверку готовности. Стадии с созданием ресурсов повторно не запускайте, пока не сверите квитанции и состояние.

## Остановка и проверка расходов

Закрывайте стенд после показа или при прерывании. Для EC2 в Auto Scaling простой `Stop` не подходит, группа может запустить замену. Этот скрипт проверяет аккаунт, ID и теги стека, удаляет только подтверждённую версию архива S3, удаляет стек и после этого снимает с регистрации AMI с его снимком после AWS DryRun.

```powershell
& "$deploy/cleanup.ps1" -RunDirectory $run
Get-Content "$run/cleanup-result.json"
```

Успех означает `DELETE_COMPLETE`, ноль незавершённых экземпляров, томов, AMI и снимков этого прогона. Для ключа допустимы `PendingDeletion`, `Deleted` либо `NotCreated` при остановке до его создания. Статус `PendingDeletion` означает, что ключ уже недоступен для криптографических операций и плата за него в период ожидания не начисляется. При наличии правил Recycle Bin дополнительно проверьте, что снимок и AMI не удерживаются там. На следующий день сверяйте Billing по времени, сервису и региону. [Удаление AMI и снимков](https://docs.aws.amazon.com/cli/latest/reference/ec2/deregister-image.html), [тарифы AWS KMS](https://aws.amazon.com/kms/pricing/)

Если стек ещё обновляется, дождитесь устойчивого состояния и повторите очистку. При `DELETE_FAILED` смотрите события только по ID стека из квитанции. Если устройство осталось в `Pending` или ответ создания не сохранился, используйте консоль и CloudTrail, чтобы сопоставить запрос, аккаунт и точный ресурс с этим запуском. Не удаляйте ресурс по одному имени или тегу. Если владение или зависимости подтвердить нельзя, зафиксируйте ресурс как оставшийся и проверьте расходы. Состав отчёта для исторического прогона приведён в [verification.md](verification.md).

### Если очистку блокирует бакет или снимок

На устойчивом стеке можно сначала остановить вычисления. Сверьте аккаунт, регион, квитанцию CloudFormation, ID ресурса, `LabId` и `OwnershipToken`. Рабочую группу берите из `GroupName` выхода этого стека, сборочный EC2 — из `BuilderId`. Для группы проверьте право `autoscaling:UpdateAutoScalingGroup` применимой IAM-симуляцией, затем укажите `--min-size 0 --desired-capacity 0` в `aws autoscaling update-auto-scaling-group` и через `describe-auto-scaling-groups` подтвердите, что экземпляров в группе не осталось. Для отдельного сборочного EC2 сначала проверьте `aws ec2 stop-instances --dry-run` по его точному ID. При `DryRunOperation` выполните `stop-instances` без `--dry-run` и подтвердите состояние `stopped` через `describe-instances`. Обе проверки выполняются с профилем `codex-labs` в `eu-central-1`.

Остановка вычислений не завершает очистку. Тома, AMI со снимком, S3 и ключ могут оставаться и потреблять средства. Разберите причину блокировки, повторите очистку с тем же каталогом квитанций и проверьте итоговый JSON.

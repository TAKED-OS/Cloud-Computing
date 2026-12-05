# Лабораторная работа №4. Amazon S3

[Копия в репозитории приложения](https://github.com/cloudstudent-cloud/timecapsule/blob/main/docs/lab4/README.md)

**Студент:** Мартынюк Петр  
**Группа:** IA2404  
**Специальность:** Informatică aplicată  
**Дисциплина:** Cloud Computing  
**Уровень:** Basic, задания 1–6  
**Дата:** 18 ноября 2026 года  
**Регион:** Europe (Frankfurt), `eu-central-1`

На скриншотах скрыты идентификатор аккаунта и служебные элементы личного интерфейса.

## Цель работы

Создать закрытый S3-бакет, освоить работу с объектами через консоль и CLI,
ограничить доступ HTTPS, проверить версии, настроить lifecycle и временный доступ
через подписанные URL. Для работы создан отдельный учебный бакет
`timecapsule-dev-uploads-cloudstudent-basic-20261118`. Ранее существовавшие ресурсы не использовались для опытов.

## Basic

### 1. Бакет и объекты в консоли

Через AWS Console создан бакет General purpose со следующими настройками:

| Настройка | Значение |
|---|---|
| Регион | eu-central-1 |
| Object Ownership | Bucket owner enforced; ACLs disabled |
| Block Public Access | Все четыре ограничения включены |
| Начальное версионирование | Выключено; включено позднее в задании 4 |
| Шифрование | SSE-S3, AES256 |
| Теги | Name=lab4-basic-uploads, Project=CloudComputing, Environment=dev, Owner=cloudstudent, Lab=lab4 |

Кнопкой Create folder созданы `uploads/` и `backups/`. В `uploads/` загружены
`sample-image.png` и `sample-document.pdf`, в `backups/` — `backup.txt`.
Консоль подтвердила успешную загрузку файлов; список объектов дополнительно проверен API.

![Обязательные теги учебного бакета](images/01-bucket-tags.png)

![Успешная загрузка картинки и PDF](images/01-upload.png)

У картинки проверены следующие свойства:

| Свойство | Результат |
|---|---|
| Key | uploads/sample-image.png |
| Content-Type | image/png |
| Размер | 797 байт |
| ETag | 57dd26c1db032c67473440ff27b5012e |
| Object URL | `https://timecapsule-dev-uploads-cloudstudent-basic-20261118.s3.eu-central-1.amazonaws.com/uploads/sample-image.png` |

![Свойства картинки, шифрование и метаданные](images/01-image-properties.png)

Открытие обычного Object URL вернуло **HTTP 403, AccessDenied**.

![Отказ при анонимном открытии обычного URL](images/01-anonymous-denied.png)

#### Контрольные вопросы

**Какой ключ у картинки?** Ключ — `uploads/sample-image.png`. Он полностью идентифицирует объект внутри бакета, включая префикс `uploads/`; имя бакета в ключ не входит.

**Почему Object URL не открывается, хотя я владелец бакета?** Обычное открытие URL не подписывает запрос правами пользователя AWS Console. Бакет закрыт, поэтому анонимный GET не разрешён; для временного доступа в задании 6 используется подписанная ссылка.

**Что создала кнопка Create folder?** Она создала объект нулевого размера с ключом, заканчивающимся `/`. S3 хранит плоское пространство ключей, а папки в интерфейсе являются представлением префиксов.

### 2. Объекты из командной строки

Команды выполнены в AWS CloudShell в регионе `eu-central-1` от пользователя `cloudstudent`.

```bash
BUCKET=timecapsule-dev-uploads-cloudstudent-basic-20261118
mkdir -p lab4/2026/10 && cd lab4
printf 'photo placeholder\n' > photo.txt
printf 'october report\n' > 2026/10/report.txt
printf 'october report 2\n' > 2026/10/report-2.txt
aws s3 cp photo.txt s3://$BUCKET/uploads/photo.txt
aws s3 sync 2026 s3://$BUCKET/uploads/2026

aws s3 ls s3://$BUCKET
aws s3 ls s3://$BUCKET/uploads/
aws s3 ls s3://$BUCKET --recursive
```

Первый список содержит `PRE backups/` и `PRE uploads/`; список `uploads/`
дополнительно содержит `PRE 2026/`. Рекурсивный вывод показывает полные ключи,
включая `uploads/2026/10/report.txt` и `uploads/2026/10/report-2.txt`.

![Три способа просмотра содержимого](images/02-ls.png)

Метаданные прочитаны без скачивания содержимого:

```bash
aws s3api head-object --bucket $BUCKET --key uploads/sample-image.png
aws s3api head-object --bucket $BUCKET --key uploads/2026/10/report.txt
aws s3 cp s3://$BUCKET/uploads/photo.txt downloaded.txt && cat downloaded.txt
aws s3 rm s3://$BUCKET/uploads/2026/10/report-2.txt
```

Для картинки получен `image/png`, для `report.txt` — `text/plain`, размер 15 байт.
Скачанный файл содержит `photo placeholder`. Удалён только учебный `report-2.txt`;
последующий `ListObjectsV2` с его точным префиксом не вернул объектов.

![Метаданные, скачивание и контролируемое удаление](images/02-head-download-delete.png)

#### Контрольные вопросы

**Почему первый ls показывает PRE, а третий — полные ключи?** Без `--recursive` CLI группирует ключи по разделителю `/`, показывая общие префиксы как `PRE`. Рекурсивный список не сворачивает их в папки и выводит каждый полный ключ.

**Какой Content-Type получил report.txt?** API вернул `text/plain`. CLI определил тип по расширению файла при загрузке, хотя параметр `--content-type` явно не задавался.

### 3. Политика бакета: только HTTPS

Для нового учебного бакета сохранена следующая политика. Другие бакеты и IAM-политики не изменялись.

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Sid": "DenyInsecureTransport",
    "Effect": "Deny",
    "Principal": "*",
    "Action": "s3:*",
    "Resource": [
      "arn:aws:s3:::timecapsule-dev-uploads-cloudstudent-basic-20261118",
      "arn:aws:s3:::timecapsule-dev-uploads-cloudstudent-basic-20261118/*"
    ],
    "Condition": {"Bool": {"aws:SecureTransport": "false"}}
  }]
}
```

![Политика и настройки публичного доступа](images/03-https-policy.png)

```bash
aws s3 ls s3://$BUCKET/uploads/
aws s3 ls s3://$BUCKET/uploads/ --endpoint-url http://s3.eu-central-1.amazonaws.com
```

HTTPS-запрос успешно показал список. HTTP-запрос вернул `AccessDenied` для
`ListObjectsV2` с пояснением `explicit deny in a resource-based policy`.

![Результаты HTTPS и HTTP](images/03-https-http.png)

#### Контрольные вопросы

**Почему HTTP получает AccessDenied при административных правах?** Явный Deny в ресурсной политике имеет приоритет над Allow. При HTTP условие `aws:SecureTransport=false` выполняется, поэтому запрос запрещён независимо от разрешающих прав пользователя.

**Почему Block Public Access разрешил Principal="*"?** Эта политика ничего не разрешает публике, а ограничивает небезопасный транспорт для всех. Поэтому она не создаёт публичного доступа и совместима с включённым Block Public Access.

### 4. Версионирование и защита от удаления

Все изменения в этом задании выполнены через S3 Console. После включения
Bucket Versioning ранее загруженные объекты остались с идентификатором `null`.

![Версии объектов после включения versioning](images/04-null-versions.png)

Создан `uploads/notes.txt` с текстом v1, затем под тем же ключом загружен v2.
При выключенном Show versions удалён текущий объект: появился Delete marker,
обе версии сохранились.

![Маркер удаления и две сохранённые версии](images/04-delete-marker.png)

| Этап | VersionId | Результат |
|---|---|---|
| v1 | sshQgkzRfEwPL8ceBORdgtZyFC7dUN5B | Сохранена; итоговая текущая версия |
| v2 | s6cuT6kmWWD5I.qvxkk3PuJbnAvN9Icx | Восстановлена после удаления маркера; затем окончательно удалена для отката |
| Delete marker | aPl89duGfCp_FE.NPkyQ.BeMFdg9WmsQ | Удалён для восстановления объекта |

Удаление маркера восстановило v2. `GetObject` подтвердил текст `v2` и соответствующий VersionId.

![Объект восстановлен, обе версии видны](images/04-restored-v2.png)

Затем окончательно удалена только v2. Консоль потребовала подтверждение
`permanently delete`, отличающееся от обычного `delete`.

![Подтверждение окончательного удаления v2](images/04-permanent-confirm.png)

Повторные `ListObjectVersions` и `GetObject` подтвердили единственную версию v1,
текст `v1`, отсутствие v2 и маркера удаления.

![Откат к единственной версии v1](images/04-rollback-v1.png)

#### Контрольные вопросы

**Чем отличаются два удаления и какое можно отменить?** Удаление без VersionId в бакете с включённым versioning создаёт маркер, скрывающий текущий объект; удаление этого маркера возвращает предыдущую версию. Удаление с конкретным VersionId окончательно уничтожает выбранную версию и средствами versioning не отменяется.

**Как защититься от случайного удаления и что запрещать приложению?** Versioning помогает восстановить объект после обычного удаления, пока нужные версии сохранены. Приложению без необходимости не следует выдавать `s3:DeleteObjectVersion`, иначе оно сможет уничтожать историю окончательно.

### 5. Правило жизненного цикла

Через Management → Create lifecycle rule создано правило `timecapsule-dev-noncurrent`.

| Параметр | Значение, подтверждённое API |
|---|---|
| Статус | Enabled |
| Filter.Prefix | uploads/ |
| NoncurrentVersionTransitions | 30 дней → STANDARD_IA |
| NoncurrentVersionExpiration | 90 дней, NewerNoncurrentVersions=2 |
| AbortIncompleteMultipartUpload | 7 дней после начала |
| TransitionDefaultMinimumObjectSize | all_storage_classes_128K |

Истечение текущих версий и удаление expired delete markers не включены.
Префикс `backups/` не соответствует фильтру и не затрагивается этим правилом.

![Параметры и схема lifecycle перед сохранением](images/05-lifecycle-review.png)

На полном скриншоте поле срока multipart частично перекрыто закреплённой панелью.
Сохранённый ответ `GetBucketLifecycleConfiguration` подтверждает его значение:

```json
"AbortIncompleteMultipartUpload": {"DaysAfterInitiation": 7}
```

![Сохранённое правило](images/05-lifecycle-saved.png)

#### Контрольные вопросы

**Что произойдёт после десяти перезаписей за неделю?** Текущая версия останется текущей, а предыдущие станут неактуальными в моменты последующих записей. Подходящие по размеру неактуальные версии перейдут в Standard-IA после 30 дней неактуальности; старые версии могут быть удалены после 90 дней только с одновременным соблюдением ограничения на сохранение двух последних неактуальных версий. Эти две версии не защищены от перехода в IA, поскольку retain=2 задан только для удаления.

**Почему маленькие файлы не попадут в Standard-IA?** У сохранённой конфигурации действует стандартный порог: объекты меньше 128 KB не переходят между классами по lifecycle. Все учебные файлы меньше этого порога, поэтому при текущих настройках перехода не произойдёт.

**Что такое незавершённая multipart-загрузка и почему она платная?** При multipart upload части загружаются отдельно и становятся итоговым объектом после CompleteMultipartUpload. Пока загрузка не завершена или не отменена, уже сохранённые части занимают оплачиваемое место; правило отменяет такие незавершённые загрузки через 7 дней.

### 6. Подписанные URL

В Object actions → Share with a presigned URL выбраны Minutes и срок 5 минут
для `uploads/sample-image.png`.

![Настройка пятиминутной ссылки в консоли](images/06-console-5min.png)

Ссылка открыта в приватном окне Opera вручную; успешное открытие подтверждено студентом.
На доступной странице изображения дополнительно проверены загрузка и естественный
размер 320×180; сохранён реальный скриншот содержимого без адресной строки.
Этот кадр подтверждает загрузку изображения, но сам по себе не показывает приватный режим окна.

![Изображение, открытое по подписанной ссылке](images/06-console-image-opened.png)

В CloudShell создана отдельная CLI-ссылка на `uploads/photo.txt`:

```bash
LAB4_URL=$(aws s3 presign s3://$BUCKET/uploads/photo.txt --expires-in 120 --region eu-central-1)
```

Ссылка хранится только в переменной сеанса и не выводится. Её GET проверен
HTTP-клиентом Python в CloudShell; результаты показаны в настоящем терминале.
Исходный URL вернул **HTTP 200** и `photo placeholder`. В копии URL заменён
только путь `/uploads/photo.txt` на `/uploads/notes.txt`; ответ —
**HTTP 403, SignatureDoesNotMatch**.

![Успешный GET и отказ после подмены ключа](images/06-cli-valid-tampered.png)

Через **150 секунд** после создания выполнен GET по той же исходной ссылке.
S3 вернул **HTTP 403, AccessDenied**, сообщение **Request has expired**.

![Отказ после истечения 120-секундной ссылки](images/06-cli-expired.png)

#### Контрольные вопросы

В отдельной проверке через AWS CLI подписал ссылку на существующий тестовый объект на 300 секунд. До истечения срока запрос вернул HTTP 200. После истечения срока Edge показал ответ S3 HTTP 403 с сообщением `Request has expired`.

![Ответ S3 после истечения срока подписанной ссылки](images/s3-presigned-expired.png)

**Какие ошибки вернул S3?** При замене ключа получена `SignatureDoesNotMatch` со статусом 403. После истечения срока получена `AccessDenied` со статусом 403 и сообщением `Request has expired`; обе ошибки зафиксированы реальными запросами.

**Почему нельзя изменить ключ и получить другой файл?** В Signature Version 4 подпись привязана к параметрам запроса, включая путь объекта. Изменение ключа меняет подписываемые данные, а прежняя подпись больше не подтверждает такой запрос.

**Обращалась ли aws s3 presign к S3 при создании ссылки?** Подпись URL формируется локально, без проверки существования объекта в S3; проверка доступа происходит при GET. При необходимости CLI может отдельно обращаться к источнику временных credentials для их получения или обновления — это не GET объекта S3.

### Состояние ресурсов и расходы

После проверки содержимого временная папка `~/lab4` удалена вручную в CloudShell
командой `rm -ri ~/lab4` с подтверждением удаления учебных файлов. Отсутствие
папки проверено командой:

```bash
test ! -e ~/lab4 && echo "Lab4 temporary files removed successfully"
```

Получен результат `Lab4 temporary files removed successfully`.
Предоставленный скриншот подтверждает проверку содержимого, удаление и отсутствие папки.
Учебный S3-бакет этой очисткой не затрагивался.

![Подтверждение удаления временной папки CloudShell](images/07-cloudshell-cleanup.png)

Бакет сохранён для проверки отчёта. В нём восемь текущих объектов, включая два
нулевых маркера папок; `notes.txt` содержит v1. `report-2.txt`, учебная v2 и
маркер удаления отсутствуют; незавершённых multipart-загрузок нет.
Никаких EC2, VPC или NAT Gateway для этой работы не создавалось и не изменялось.

По AWS Pricing API S3 Standard в Frankfurt стоит 0.0245 USD/GB-месяц в первом
диапазоне; PUT/COPY/POST/LIST — 0.0054 USD за 1000 запросов, GET и прочие
запросы этой категории — 0.00043 USD за 1000. Восемь сохранённых объектов занимают
1527 байт: расчётная плата за их хранение составляет около 0.000000035 USD за месяц.
Для ориентира 1000 запросов PUT/LIST и 1000 GET по этим ставкам стоят 0.00583 USD
до кредитов и налогов; это пример, а не измеренное количество запросов работы.
Фактический счёт может поступать
с задержкой и зависит от запросов, трафика и применённых кредитов.

Учебный бакет не удалён и сохраняется до проверки и защиты отчёта.

#### Сохранение ресурсов для Basic №5–6

Учебный бакет №4 сохраняется до проверки и защиты отчёта. Он не является
зависимостью Basic №5 (RDS) или №6 (ALB/ASG): эти работы используют сеть №3.
Следует сохранить существующие VPC, подсети, маршруты, Internet Gateway,
Security Groups, bastion, EC2, подключённые EBS и пару ключей.
TimeCapsule, webserver и прежний S3-бакет не относятся к временным файлам этой работы.
Для RDS нужны приватные подсети в двух разных AZ; прежние private-a/private-b
по сохранённой проверке обе находятся в eu-central-1a, поэтому перед №5 требуется
отдельно подготовить подходящую подсеть в eu-central-1b, не удаляя существующие.

Проверка с исходным снимком подтвердила прежние состояния и размещение EC2,
подключения EBS, параметры VPC и отсутствие NAT Gateway. Ключи, размеры и ETag
объектов ранее существовавшего бакета совпадают с исходными.

## Advanced

Для Advanced использовал отдельный приватный бакет с версионированием и обязательным HTTPS. Приложение на EC2 получало временные учётные данные через профиль экземпляра IAM.

| Пункты | Результат |
| --- | --- |
| 7–9 | Все 10 проверок тестовой роли дали ожидаемые разрешения или отказы. `uploads/` был доступен, `backups/` и удаление отдельной версии получили отказ. Запрос по HTTP отклонила политика бакета. |
| 10–11 | Перенёс существующее вложение через `aws s3 sync`. Повторный dry run не показал изменений. Приложение сохраняло файлы через AWS SDK и выдавало подписанный URL на пять минут. |
| 12 | Загрузил PNG и PDF и подтвердил HTTP 200, MIME и исходные имена. Старое вложение загрузилось из S3. Исходная ссылка PNG после пяти минут вернула HTTP 403. Удаление тестового PDF оставило версию и создало delete marker. |
| 13 | Убрал локальную папку `uploads` и разрешение `ListBucket`. Старые файлы скачались, новый PNG сохранился. При обращении к отсутствующему ключу роль EC2 получила 403, оператор получил 404. |
| 14 | Выбрал S3 вместо локального диска. Объекты остаются доступны при замене сервера, а версия и метка удаления позволяют восстановить файл. |

![Капсула с PNG из S3](images/png-capsule.png)

![Капсула с PDF из S3](images/pdf-capsule.png)

```mermaid
flowchart LR
  Browser[Браузер] --> App[PHP и IAM role]
  App -->|PUT и DELETE uploads/| S3[(Приватный S3)]
  App -->|302 с подписанным URL| Browser
  Browser -->|HTTPS GET| S3
```

Учебные EC2 остановлены, временный IPv4 освобождён. Бакет и роль EC2 оставлены для защиты и следующих работ.

### Политика приложения и проверка прав

После проверки убрал `ListBucket`. Ниже итоговая политика приложения, ограниченная объектами в `uploads/`.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Resource": "arn:aws:s3:::timecapsule-lab4-advanced-0da6faa6/uploads/*",
      "Effect": "Allow",
      "Sid": "UseUploadsObjects",
      "Action": [
        "s3:GetObject",
        "s3:PutObject",
        "s3:DeleteObject"
      ]
    }
  ]
}
```

В первоначальной версии политики дополнительно было разрешение `ListBucket`, ограниченное префиксом `uploads/`. Этот блок удалил после проверки работы приложения без локальной папки.

```json
{
  "Condition": {
    "StringLike": {
      "s3:prefix": [
        "uploads/*"
      ]
    }
  },
  "Resource": "arn:aws:s3:::timecapsule-lab4-advanced-0da6faa6",
  "Effect": "Allow",
  "Sid": "ListUploads",
  "Action": "s3:ListBucket"
}
```

Два запроса к одному и тому же отсутствующему ключу дали разные ответы. Роль EC2 получила `403 Forbidden`, а оператор из CloudShell — `404 Not Found`. Эти статусы взяты из сохранённого вывода проверок.

Таблица составлена по сохранённому выводу тестовой роли до удаления `ListBucket`. Ненулевой код в этих проверках сопровождался отказом в доступе.

| Проверка | Ожидание | Код AWS CLI |
| --- | --- | ---: |
| `put-upload` | Разрешение | 0 |
| `list-upload` | Разрешение | 0 |
| `list-root` | Отказ | 254 |
| `get-photo` | Разрешение | 0 |
| `list-backups` | Отказ | 254 |
| `put-backups` | Отказ | 1 |
| `list-versions` | Отказ | 254 |
| `delete-version` | Отказ | 254 |
| `delete-current` | Разрешение | 0 |
| `insecure` | Отказ | 254 |

На ранних снимках капсул в подвале ещё отображается подпись `local disk`. Отдачу через S3 подтверждают сохранённые ответы скачивания и объекты в бакете. Обновлённая подпись `Files: Amazon S3` видна в последующей проверке той же учебной копии. [Снимок приложения с обновлённой подписью](../Lab-06/images/edge-alb-node-1.png)

### Вложения в консоли S3

На повторной проверке в `uploads/` по-прежнему видны перенесённое вложение и два PNG. При включении Show versions консоль показывает прежнюю версию тестового PDF и его текущую метку удаления.

![Сохранённые объекты uploads в учебном бакете](images/s3-uploads-retained.png)

![Версия тестового PDF и метка удаления](images/s3-pdf-delete-marker.png)

### Проверка роли и синхронизация

`aws sts get-caller-identity` вернул ARN временной тестовой роли `arn:aws:sts::[скрыто]:assumed-role/lab4adv-0da6faa6-tester/lab4`. Номер AWS-аккаунта скрыт.

Сохранил строки предварительной проверки и фактической загрузки:

```text
(dryrun) upload: storage/uploads/.gitkeep to s3://timecapsule-lab4-advanced-0da6faa6/uploads/.gitkeep
(dryrun) upload: storage/uploads/lab3-note.txt to s3://timecapsule-lab4-advanced-0da6faa6/uploads/lab3-note.txt
upload: storage/uploads/.gitkeep to s3://timecapsule-lab4-advanced-0da6faa6/uploads/.gitkeep
upload: storage/uploads/lab3-note.txt to s3://timecapsule-lab4-advanced-0da6faa6/uploads/lab3-note.txt
```

Повторный `--dryrun` после загрузки не показал операций.

### Модуль хранения и проверка без локальной папки

Модуль сохраняет файлы через `PutObject`, удаляет через `DeleteObject` и перенаправляет скачивание на подписанный `GetObject` со сроком пять минут. Сохранил исходник отдельным приложением к отчёту. [Исходник PHP](advanced-evidence/storage.php)

После удаления локальной папки проверка вернула `local_uploads_directory_absent`. Скачивание через приложение вернуло `200 image/png 68`: HTTP 200, тип `image/png`, размер 68 байт.

[ADR-0003](advanced-evidence/ADR-0003.md)

## Вывод

Проверены закрытый доступ к объектам, запрет HTTP, восстановление через маркер
удаления и откат версии. Lifecycle ограничен префиксом, а временный доступ по
подписи прекращается после истечения срока; изменение ключа нарушает подпись. В Advanced подтвердил, что приложение загружает старые и новые вложения из S3 после удаления локальной папки.

## Источники
- [Оригинальное задание Moodle](https://elearning.usm.md/mod/assign/view.php?id=342402)
- [Тарифы Amazon S3](https://aws.amazon.com/s3/pricing/)
- [Версионирование S3](https://docs.aws.amazon.com/AmazonS3/latest/userguide/Versioning.html)
- [Примеры lifecycle](https://docs.aws.amazon.com/AmazonS3/latest/userguide/lifecycle-configuration-examples.html)
- [Подписанные URL](https://docs.aws.amazon.com/AmazonS3/latest/userguide/using-presigned-url.html)

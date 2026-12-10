# Лабораторная работа №7. Бессерверные вычисления и события

**Студент:** Мартынюк Петр  
**Группа:** IA2404  
**Специальность:** Informatică aplicată  
**Дисциплина:** Cloud Computing  
**Уровень:** Basic и Advanced\
**Дата:** 19 ноября 2026 года  
**Регион:** Europe (Frankfurt), `eu-central-1`

## Цель

Настроить приём отзывов через Amazon SNS, обработку через SQS и Lambda и отправку менеджеру писем с низкими оценками.

`Издатель → SNS lab7-reviews → SQS lab7-reviews-queue → Lambda lab7-review-worker → CloudWatch Logs`

SNS также отправляет подходящие отзывы на почту. Неудачные сообщения из основной очереди переходят в `lab7-reviews-dlq`.

Снимки SQS и CloudWatch показывают сохранённые ответы AWS API, открытые в браузере.

[Basic](#basic) · [Advanced](#advanced) · [Сверка с Moodle](#сверка-с-moodle) · [Архитектура](#архитектура) · [События](#события-приложения) · [ADR](#архитектурное-решение) · [Код и результаты](#реализация-и-результаты)

## Basic

### 1. Тема и очередь отзывов

Созданы стандартная тема и две стандартные очереди. Публикация и опрос выполнялись через AWS API с компьютера. Политика основной очереди разрешает SNS отправлять сообщения только из учебной темы. Фактический ответ SQS на опрос до включения Lambda содержал тело `{"id":"r-1","rating":5,"text":"Fast delivery, good packaging"}` и отдельный атрибут `rating` типа Number со значением 5.

![Фактический ответ SQS с параметрами основной очереди](images/01-queue.png)

*Фактический ответ SQS с параметрами основной очереди.*

Задал тайм-аут видимости очереди 30 секунд. Это в шесть раз больше пятисекундного тайм-аута Lambda, как рекомендует AWS. Сообщения в основной очереди хранятся 1 день, а в DLQ 4 дня, чтобы оставалось время изучить сбой и вернуть отзыв. Порог в пять получений позволяет пережить временные ошибки, но ограничивает повторы для сообщения с постоянной ошибкой.

При Raw message delivery тело сообщения SQS — исходный JSON отзыва. Без него SNS добавляет обёртку с метаданными, а отзыв находится в поле `Message` в виде строки. После получения сообщение скрывается на время visibility timeout и снова становится видимым, если потребитель его не удалил. Это произошло с `r-1`, который Lambda затем получила со счётчиком 2.

### 2. Обработчик отзывов

Использовал Python 3.12, 128 МБ памяти и отдельную IAM-роль с доступом к основной очереди и потокам журнала функции. Таймаута 5 секунд достаточно для разбора JSON и записи строки, а размер пачки до 10 позволяет обрабатывать несколько отзывов за вызов при наличии сообщений. В логе для каждого отзыва видны его ID, оценка и первые 20 символов текста.

Для `r-2-1`, `r-2-2` и `r-2-3` понадобилось **три вызова**. У них разные Request ID, а исходный `r-1` обработался отдельно. Число вызовов зависит от того, сколько сообщений потребитель получил одновременно, а также от размера пачки, окна накопления и возможных повторов.

### 3. Ошибочный отзыв и DLQ

В первой версии обязательное поле `text` вызвало `KeyError`. CloudWatch зафиксировал пять получений `r-4` со счётчиками от 1 до 5. SQS переносит сообщение в DLQ после исчерпания `maxReceiveCount`. Между попытками сообщение скрывается на время видимости, поэтому перенос не происходит сразу.

![Повторные вызовы по журналу CloudWatch Logs](images/03-retries.png)

*Повторные вызовы по журналу CloudWatch Logs.*

![Отзыв r-4 в DLQ по ответу SQS](images/03-dlq.png)

*Отзыв r-4 в DLQ по ответу SQS.*

После исправления отсутствующий текст заменяется пустой строкой. Запустил SQS redrive в исходную очередь и получил в CloudWatch строку `r-4: 4/5`.

При ошибке одного сообщения Lambda по умолчанию считает неуспешной всю пачку. Остальные девять сообщений тоже могут прийти повторно после таймаута видимости, даже если функция успела записать часть из них в журнал. Стабильный ID отзыва помогает различать повторы при анализе лога.

### 4. Отзывы с низкой оценкой по почте

Email-подписка использует фильтр `{"rating":[1,2]}` по атрибутам сообщения. У подписки SQS фильтра нет.

| Отзыв | Почта | Журнал Lambda |
|---|---|---|
| `r-7-1`, оценка 1 | Да, письмо получено | Да |
| `r-7-3`, оценка 3 | По фильтру исключён | Да |
| `r-7-5`, оценка 5 | По фильтру исключён | Да |
| `r-7-no-attr`, без атрибута `rating` | По фильтру исключён | Да |

AWS API подтвердил активную подписку и её политику. Все четыре записи найдены в CloudWatch Logs. За минуту публикации серии SNS зафиксировал 4 публикации и 5 доставок: 4 в очередь и 1 на почту. Ещё 2 уведомления исключены из-за значения атрибута и 1 из-за его отсутствия. Полученное письмо SNS содержит отзыв `r-7-1` с оценкой 1 и текстом `Basic lab review`. Скриншот письма подтверждает доставку вместе с метриками SNS. Во время ранней проверки первого отзыва SNS зафиксировал две доставки на одну публикацию. Это согласуется с тем, что фильтр ещё распространялся. Результаты таблицы относятся только к отдельной серии из четырёх сообщений.

![Полученное письмо SNS с отзывом r-7-1 и оценкой 1](images/04-email.png)

*Полученное письмо SNS с отзывом r-7-1 и оценкой 1.*

Без атрибута SNS не может сопоставить событие с правилом подписки по атрибутам. Оценка в теле при этом остаётся доступна Lambda. При прямой отправке в очереди издателю пришлось бы добавить адрес новой очереди и собственную логику рассылки, а с SNS новый получатель оформляется отдельной подпиской.

### Завершение

Удалены привязка SQS к Lambda, функция, группа журналов, обе очереди, тема SNS и учебная IAM-роль с её политикой. При завершении Basic AWS API не показал действующих подписок или временных ресурсов этого этапа. Для снятой подписки на почту SNS ещё возвращал статус `Deleted`.

## Advanced

Репозитории функций: [timecapsule-mailer](https://github.com/cloudstudent-cloud/timecapsule-mailer) и [timecapsule-opener](https://github.com/cloudstudent-cloud/timecapsule-opener).

### Запечатывание и уведомление

PHP публиковал `capsule.sealed` в SNS. Подписанная очередь SQS передавала сообщение Lambda. Lambda подключалась по TLS к изолированной PostgreSQL на EC2 и создавала уведомление. Один и тот же идентификатор события обработан дважды, в базе осталось одно уведомление.

Браузерный POST `Seal capsule` занял 3258 мс при синхронной отправке и 634 и 258 мс при публикации в SNS. Это три наблюдения в одном учебном прогоне.

В первом прогоне сохранил путь запроса, HTTP-статус и время из сетевых событий браузера. Снимки Network относятся к повторному прогону и приведены ниже. [Замеры запросов](#реализация-и-результаты)

![Капсула, запечатанная через событийную схему](images/sealed-capsule.png)

*Вид капсулы после запечатывания. Запись уведомления проверил по SQL. Снимка страницы Notifications нет.*

### Открытие по расписанию

Отдельная Lambda открыла капсулу №5 по вызову EventBridge Scheduler. Назначение успешного вызова отправило результат в SNS. Подписанная SQS получила ID капсулы. SQL подтвердил, что она открыта и имеет два разных уведомления. Результат открытия проверил через SQS, email не отправлял.

![Одноразовое расписание открытия](images/opener-scheduler.png)

*Одноразовое расписание открытия.*

### Повторная проверка минутного расписания и письма

После подтверждения подписки настроил EventBridge Scheduler с выражением `rate(1 minute)`. AWS API и событие `CreateSchedule` в CloudTrail подтвердили эту настройку. Функция открыла учебную капсулу №11 без веб-запроса. Назначение `OnSuccess` передало ответ в SNS. Проверил тот же результат `"opened": [11]` в SQS и в полученном письме Gmail. Номер аккаунта и ссылка управления подпиской на снимке скрыты. Отдельного снимка настройки `OnSuccess` в консоли Lambda в архиве нет.

![Письмо AWS SNS об открытии капсулы №11](images/sns-opening-email.png)

*Письмо AWS SNS об открытии капсулы №11.*

![Событие создания минутного Scheduler в CloudTrail](images/minute-create-schedule-cloudtrail.png)

*Событие создания минутного Scheduler в CloudTrail.*

Для сравнения записал два реальных запроса `POST /capsules` в Edge через SSH-туннель. Оба вернули HTTP 302. Вкладка Network Playwright Trace Viewer показывает около 3,1 с до включения SNS и 457 мс после. Это два отдельных замера учебного прогона.

![Network до публикации через SNS](images/network-before-sns.png)

*Повторный прогон до переключения на SNS. `POST /capsules`, HTTP 302, около 3,1 с.*

![Network после переключения на SNS](images/network-after-sns.png)

*Повторный прогон после переключения на SNS. `POST /capsules`, HTTP 302, 457 мс.*

### Отказ, DLQ и восстановление

Для проверки задал неправильный пароль БД в Lambda и запечатал две капсулы. Обе операции приложения завершились успешно, но сообщения после двух попыток попали в DLQ. В базе было по нулю уведомлений. Исправил подключение и запустил SQS redrive. AWS вернул `COMPLETED`, у каждой капсулы появилось ровно по одному уведомлению.

CloudWatch сохранил минутные точки обеих очередей. Ниже график `NumberOfMessagesReceived` (Sum), полученный напрямую от AWS за окно сбоя и восстановления. Метрика считает операции получения, включая повторы. Она может быть выше числа уникальных сообщений.

![Исторические метрики основной очереди и DLQ из CloudWatch](images/cloudwatch-queue-dlq.png)

*Исторические метрики основной очереди и DLQ из CloudWatch.*

![Одна из капсул, созданных при недоступности обработчика](images/redrive-capsule.png)

*Одна из капсул, созданных при недоступности обработчика.*

После сохранения доказательств удалил временную функцию и её очереди, вернул исходную конфигурацию изолированного приложения и остановил EC2. При итоговой проверке AWS всё ещё показывал сетевой интерфейс Lambda в состоянии `in-use`. Удаление связанной группы безопасности и роли отложил до освобождения интерфейса. Проверка всех доступных версий Lambda не нашла функции, которая использует эту группу. При повторной проверке 4 декабря AWS уже освободил интерфейс. После проверки зависимостей удалил временную группу и роль с её встроенной политикой. AWS API подтвердил отсутствие всех трёх ресурсов.

### Контрольные вопросы

- PHP публикует событие после запечатывания капсулы. SNS доставляет его в SQS, а Lambda читает очередь и записывает уведомление. Очередь позволяет пережить временный сбой, а DLQ сохраняет сообщения после исчерпания попыток. Если публикация не удалась и приложение не сохранило событие для повторной отправки, запись уведомления не появится.
- SNS раздаёт событие подписчикам. SQS удерживает сообщение до обработки и позволяет повторить доставку. Проверку дублей выполняет обработчик с помощью идентификатора события.
- Служба Lambda опрашивает SQS через привязку источника событий. Служба также отправляет результат асинхронного вызова в настроенное назначение SNS. Для этих действий коду внутри VPC не нужен выход в интернет. Самому обработчику нужен сетевой доступ к PostgreSQL.
- В ЛР2 приложение выполняло работу на EC2. Здесь AWS управляет доставкой и запуском обработчиков. Код приложения по-прежнему отвечает за публикацию события, обработку дублей, запись в БД и восстановление после ошибок.

[Форматы событий](#события-приложения)

[Журнал до исправления](#реализация-и-результаты) · [Журнал после исправления](#реализация-и-результаты) · [Архитектура](#архитектура) · [ADR-0006](#архитектурное-решение) · [Код издателя](#реализация-и-результаты) · [Mailer](#реализация-и-результаты) · [Opener](#реализация-и-результаты)

## Вывод

Проверил доставку отзывов и фильтрацию уведомлений, затем связал приложение с Lambda и PostgreSQL. После исправления ошибки подключения оба сообщения вернулись из DLQ и обработались без дублей.

## Сверка с Moodle

| Пункты | Доказательства и ограничения |
| --- | --- |
| Basic 1–4 | Есть параметры очереди, повторные вызовы, сообщение в DLQ, письмо, таблица и обоснования настроек. |
| Запечатывание | Есть снимки Network и капсулы. Запись уведомления подтверждена SQL. Снимка страницы Notifications нет. |
| Открытие | Есть доказательства расписания, результат доставки в SQS и письмо SNS. Снимка настройки OnSuccess Lambda нет. |
| Сбой и redrive | Есть график основной очереди и DLQ, журналы до и после redrive, схема, контракт событий, ссылки на репозитории и ADR-0006. |

## Архитектура

```mermaid
flowchart LR
  User[Учебный пользователь] --> App[PHP TimeCapsule]
  App -->|capsule.sealed| Topic[SNS events]
  Topic --> Queue[SQS mail]
  Queue -.->|Необработанные записи| DLQ[SQS DLQ]
  Queue --> Mailer[Lambda mailer]
  Mailer -->|TLS и дедупликация| DB[(Учебная PostgreSQL)]
  Scheduler[EventBridge Scheduler] --> Opener[Lambda opener]
  Opener -->|TLS и обновление opened_at| DB
  Opener -->|OnSuccess| Open[SNS opened]
  Open --> Proof[SQS для проверки назначения]
  Mailer --> CW[CloudWatch Logs]
  Opener --> CW
```

Lambda запускались в приватных подсетях учебной VPC. Для сквозного прогона PostgreSQL работала на EC2. Успешное назначение проверено через SQS, подписанную на SNS. В отдельном повторном прогоне также получено письмо SNS.

[Исходный файл схемы](materials/architecture.md)

## События приложения

### Запечатывание капсулы

[PHP-издатель](materials/publish.php) передаёт в SNS JSON со следующими полями. Пример использует условный идентификатор.

```json
{
  "type": "capsule.sealed",
  "version": 1,
  "event_id": "capsule.sealed:42",
  "occurred_at": "2026-11-25T20:00:00Z",
  "capsule_id": 42
}
```

`event_id` строится из типа события и номера капсулы. [Обработчик](materials/mailer.py) использует его для проверки повторной доставки. Время события приводится в UTC.

### Открытие капсул

[Функция открытия](materials/opener.py) возвращает список номеров открытых капсул. Если в текущем запуске подходящих капсул нет, список пуст.

```json
{"opened": [42]}
```

В учебной проверке назначение Lambda при успешном вызове отправляло запись о вызове в SNS. Результат функции находится в поле `responsePayload` этой записи. Доставку подтвердил подписанной очередью SQS. В первом прогоне использовал одноразовый вызов и SQS. В повторной проверке минутный Scheduler открыл капсулу №11, а результат `responsePayload.opened` пришёл также в письме SNS.

[Файл событий](materials/events.md) · [docs/events.md в репозитории](https://github.com/TAKED-OS/Cloud-Computing/blob/main/Lab-07/docs/events.md)

## Архитектурное решение

<details>
<summary>ADR-0006. Фоновые задачи TimeCapsule</summary>

В синхронной версии запрос Seal capsule ждёт имитацию отправки письма. При открытии по HTTP просроченные капсулы зависят от первого визита пользователя.

Принято вынести уведомление о запечатывании в SNS, очередь SQS и Lambda; открытие по времени запускает EventBridge Scheduler. Обработчик публикует результат открытия через успешное асинхронное назначение Lambda. PostgreSQL хранит идентификатор события и запись уведомления в одной транзакции. Повторная доставка не добавляет второе уведомление.

| Вариант | Последствия |
|---|---|
| Синхронное выполнение на веб-сервере | Меньше компонентов, но запрос ждёт обработчик. Без посещений открытие может задерживаться |
| Фоновый worker на EC2 | Можно контролировать длительно живущий процесс. Нужны отдельный сервис, мониторинг и обслуживание |
| Lambda, SNS, SQS и Scheduler | Буферизация, повторные попытки и независимый запуск по времени. Нужны ограничение параллельных подключений к БД и обработка повторов |

В эксперименте использована изолированная PostgreSQL на EC2 с TLS. Успешное назначение подтверждено подписанной SQS-очередью. Фактическая доставка email в этом прогоне не проверялась.

</details>

[Файл ADR-0006.md](materials/ADR-0006.md)

## Реализация и результаты

<details>
<summary>PHP-публикация в SNS</summary>

```php
<?php

function publish_capsule_sealed(array $capsule): void
{
    $topic = config('CAPSULE_EVENTS_TOPIC_ARN');
    if ($topic === null) {
        throw new RuntimeException('CAPSULE_EVENTS_TOPIC_ARN is required.');
    }

    $id = (int) $capsule['id'];
    $client = new Aws\Sns\SnsClient(['region' => config('AWS_REGION', 'eu-central-1')]);
    $client->publish([
        'TopicArn' => $topic,
        'Message' => json_encode([
            'type' => 'capsule.sealed',
            'version' => 1,
            'event_id' => 'capsule.sealed:' . $id,
            'occurred_at' => gmdate('Y-m-d\TH:i:s\Z'),
            'capsule_id' => $id,
        ], JSON_THROW_ON_ERROR),
    ]);
}
```

</details>

[Файл publish.php](materials/publish.php)

<details>
<summary>Lambda обработки уведомлений</summary>

```python
"""Process capsule.sealed messages delivered directly by SNS to SQS."""
import json
import logging
import os
import time

import psycopg

LOGGER = logging.getLogger(__name__)
SQL = """
WITH event AS (
    INSERT INTO notification_events (event_id)
    VALUES (%s) ON CONFLICT DO NOTHING
    RETURNING event_id
)
INSERT INTO notifications (capsule_id, user_id, recipient, message)
SELECT c.id, c.user_id, COALESCE(c.recipient_email, u.email),
       concat('Capsule "', c.title, '" was sealed.')
FROM event
JOIN capsules c ON c.id = %s
JOIN users u ON u.id = c.user_id
"""


def handle(event, _context):
    failures = []
    for record in event["Records"]:
        try:
            message = json.loads(record["body"])
            capsule_id = message["capsule_id"]
            if (
                message["type"] != "capsule.sealed"
                or message["version"] != 1
                or type(capsule_id) is not int
                or capsule_id < 1
                or message["event_id"] != f"capsule.sealed:{capsule_id}"
            ):
                raise ValueError("Invalid capsule.sealed event")
            with psycopg.connect(
                os.environ["DATABASE_URL"], sslmode="require", connect_timeout=5
            ) as connection:
                # A missing record must leave the event eligible for retry.
                row = connection.execute(
                    "SELECT id FROM capsules WHERE id = %s FOR KEY SHARE", (capsule_id,)
                ).fetchone()
                if row is None:
                    raise ValueError("Capsule does not exist")
                time.sleep(float(os.environ.get("MAIL_DELAY_SECONDS", "3")))
                connection.execute(SQL, (message["event_id"], capsule_id))
        except (psycopg.Error, KeyError, TypeError, ValueError):
            LOGGER.warning("Failed to process SQS message %s", record["messageId"])
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}
```

</details>

[Файл mailer.py](materials/mailer.py)

<details>
<summary>Lambda открытия капсул</summary>

```python
"""Open due capsules and record in-app notices in one PostgreSQL transaction."""
import os

import psycopg

SQL = """
WITH opened AS (
    UPDATE capsules
    SET opened_at = (CURRENT_TIMESTAMP AT TIME ZONE 'UTC')
    WHERE opened_at IS NULL AND open_at <= (CURRENT_TIMESTAMP AT TIME ZONE 'UTC')
    RETURNING id, user_id, title, recipient_email
)
INSERT INTO notifications (capsule_id, user_id, recipient, message)
SELECT opened.id, opened.user_id, COALESCE(opened.recipient_email, users.email),
       concat('Capsule "', opened.title, '" is open.')
FROM opened JOIN users ON users.id = opened.user_id
RETURNING capsule_id
"""


def handle(_event, _context):
    with psycopg.connect(
        os.environ["DATABASE_URL"], sslmode="require", connect_timeout=5
    ) as connection:
        capsule_ids = [row[0] for row in connection.execute(SQL)]
    return {"opened": capsule_ids}
```

</details>

[Файл opener.py](materials/opener.py)

<details>
<summary>Сырые замеры запросов</summary>

```json
[
  {
    "mode": "Синхронная обработка",
    "status": 302,
    "path": "/capsules/7",
    "elapsedMilliseconds": 3258
  },
  {
    "mode": "Публикация в SNS",
    "status": 302,
    "path": "/capsules/8",
    "elapsedMilliseconds": 634
  },
  {
    "mode": "Публикация в SNS",
    "status": 302,
    "path": "/capsules/9",
    "elapsedMilliseconds": 258
  }
]
```

</details>

[Файл seal-request-timings.json](materials/seal-request-timings.json)

<details>
<summary>Журнал CloudWatch до redrive</summary>

```text
INIT_START Runtime Version: python:3.12.mainlinev2.v86	Runtime Version ARN: arn:aws:lambda:eu-central-1::runtime:9d15a516fef11563a8c452bd8d3fe5a5a120b73013e74783e925235557467534
START RequestId: ecf42412-d61b-5328-a834-47938e7c48c8 Version: $LATEST
INIT_START Runtime Version: python:3.12.mainlinev2.v86	Runtime Version ARN: arn:aws:lambda:eu-central-1::runtime:9d15a516fef11563a8c452bd8d3fe5a5a120b73013e74783e925235557467534
START RequestId: 8b9e99e4-2611-5ab5-ac5a-fa657e76fca8 Version: $LATEST
[WARNING]	2026-11-25T21:42:10.787Z	ecf42412-d61b-5328-a834-47938e7c48c8	Failed to process SQS message 7b688002-dc65-45b5-be88-0e1e0ec4630a
END RequestId: ecf42412-d61b-5328-a834-47938e7c48c8
REPORT RequestId: ecf42412-d61b-5328-a834-47938e7c48c8	Duration: 769.67 ms	Billed Duration: 1165 ms	Memory Size: 128 MB	Max Memory Used: 69 MB	Init Duration: 395.07 ms
[WARNING]	2026-11-25T21:42:11.361Z	8b9e99e4-2611-5ab5-ac5a-fa657e76fca8	Failed to process SQS message 026df5af-0dbd-46b4-9abb-c1dbff5b8669
END RequestId: 8b9e99e4-2611-5ab5-ac5a-fa657e76fca8
REPORT RequestId: 8b9e99e4-2611-5ab5-ac5a-fa657e76fca8	Duration: 649.00 ms	Billed Duration: 1129 ms	Memory Size: 128 MB	Max Memory Used: 69 MB	Init Duration: 479.05 ms
START RequestId: de588486-3b73-588a-b2bc-e70763c4aeab Version: $LATEST
[WARNING]	2026-11-25T21:43:21.620Z	de588486-3b73-588a-b2bc-e70763c4aeab	Failed to process SQS message 7b688002-dc65-45b5-be88-0e1e0ec4630a
END RequestId: de588486-3b73-588a-b2bc-e70763c4aeab
REPORT RequestId: de588486-3b73-588a-b2bc-e70763c4aeab	Duration: 153.43 ms	Billed Duration: 154 ms	Memory Size: 128 MB	Max Memory Used: 69 MB
START RequestId: 9e411069-defd-55a4-b9bd-73e8864a6d7e Version: $LATEST
[WARNING]	2026-11-25T21:43:22.200Z	9e411069-defd-55a4-b9bd-73e8864a6d7e	Failed to process SQS message 026df5af-0dbd-46b4-9abb-c1dbff5b8669
END RequestId: 9e411069-defd-55a4-b9bd-73e8864a6d7e
REPORT RequestId: 9e411069-defd-55a4-b9bd-73e8864a6d7e	Duration: 134.84 ms	Billed Duration: 135 ms	Memory Size: 128 MB	Max Memory Used: 69 MB
```

</details>

[Файл cloudwatch-before-redrive.log](materials/cloudwatch-before-redrive.log)

<details>
<summary>Журнал CloudWatch после redrive</summary>

```text
INIT_START Runtime Version: python:3.12.mainlinev2.v86	Runtime Version ARN: arn:aws:lambda:eu-central-1::runtime:9d15a516fef11563a8c452bd8d3fe5a5a120b73013e74783e925235557467534
START RequestId: ecf42412-d61b-5328-a834-47938e7c48c8 Version: $LATEST
INIT_START Runtime Version: python:3.12.mainlinev2.v86	Runtime Version ARN: arn:aws:lambda:eu-central-1::runtime:9d15a516fef11563a8c452bd8d3fe5a5a120b73013e74783e925235557467534
START RequestId: 8b9e99e4-2611-5ab5-ac5a-fa657e76fca8 Version: $LATEST
[WARNING]	2026-11-25T21:42:10.787Z	ecf42412-d61b-5328-a834-47938e7c48c8	Failed to process SQS message 7b688002-dc65-45b5-be88-0e1e0ec4630a
END RequestId: ecf42412-d61b-5328-a834-47938e7c48c8
REPORT RequestId: ecf42412-d61b-5328-a834-47938e7c48c8	Duration: 769.67 ms	Billed Duration: 1165 ms	Memory Size: 128 MB	Max Memory Used: 69 MB	Init Duration: 395.07 ms
[WARNING]	2026-11-25T21:42:11.361Z	8b9e99e4-2611-5ab5-ac5a-fa657e76fca8	Failed to process SQS message 026df5af-0dbd-46b4-9abb-c1dbff5b8669
END RequestId: 8b9e99e4-2611-5ab5-ac5a-fa657e76fca8
REPORT RequestId: 8b9e99e4-2611-5ab5-ac5a-fa657e76fca8	Duration: 649.00 ms	Billed Duration: 1129 ms	Memory Size: 128 MB	Max Memory Used: 69 MB	Init Duration: 479.05 ms
START RequestId: de588486-3b73-588a-b2bc-e70763c4aeab Version: $LATEST
[WARNING]	2026-11-25T21:43:21.620Z	de588486-3b73-588a-b2bc-e70763c4aeab	Failed to process SQS message 7b688002-dc65-45b5-be88-0e1e0ec4630a
END RequestId: de588486-3b73-588a-b2bc-e70763c4aeab
REPORT RequestId: de588486-3b73-588a-b2bc-e70763c4aeab	Duration: 153.43 ms	Billed Duration: 154 ms	Memory Size: 128 MB	Max Memory Used: 69 MB
START RequestId: 9e411069-defd-55a4-b9bd-73e8864a6d7e Version: $LATEST
[WARNING]	2026-11-25T21:43:22.200Z	9e411069-defd-55a4-b9bd-73e8864a6d7e	Failed to process SQS message 026df5af-0dbd-46b4-9abb-c1dbff5b8669
END RequestId: 9e411069-defd-55a4-b9bd-73e8864a6d7e
REPORT RequestId: 9e411069-defd-55a4-b9bd-73e8864a6d7e	Duration: 134.84 ms	Billed Duration: 135 ms	Memory Size: 128 MB	Max Memory Used: 69 MB
INIT_START Runtime Version: python:3.12.mainlinev2.v86	Runtime Version ARN: arn:aws:lambda:eu-central-1::runtime:9d15a516fef11563a8c452bd8d3fe5a5a120b73013e74783e925235557467534
INIT_START Runtime Version: python:3.12.mainlinev2.v86	Runtime Version ARN: arn:aws:lambda:eu-central-1::runtime:9d15a516fef11563a8c452bd8d3fe5a5a120b73013e74783e925235557467534
START RequestId: c3066d64-89ed-51da-a289-0ee5d0e7f900 Version: $LATEST
START RequestId: 26dfc02a-1911-5f99-a193-a3ab4011b984 Version: $LATEST
END RequestId: 26dfc02a-1911-5f99-a193-a3ab4011b984
REPORT RequestId: 26dfc02a-1911-5f99-a193-a3ab4011b984	Duration: 3686.56 ms	Billed Duration: 4204 ms	Memory Size: 128 MB	Max Memory Used: 69 MB	Init Duration: 516.91 ms
```

</details>

[Файл cloudwatch-after-redrive.log](materials/cloudwatch-after-redrive.log)

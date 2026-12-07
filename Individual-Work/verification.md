# Команды и результаты проверки

Команды приведены по выполненному прогону 7 декабря 2026 года. Идентификаторы облачных ресурсов заменены переменными.

## Выпуск и настройки AWS

```bash
aws ec2 describe-images --image-ids "$AMI_ID" --region eu-central-1
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" --region eu-central-1
aws ec2 describe-instances --instance-ids "$INSTANCE_ID" --region eu-central-1
aws iam get-policy-version --policy-arn "$POLICY_ARN" --version-id "$POLICY_VERSION"
aws kms describe-key --key-id "$KEY_ID" --region eu-central-1
aws kms list-resource-tags --key-id "$KEY_ID" --region eu-central-1
```

Экземпляр в Auto Scaling достиг `InService` и использовал нужный AMI. IMDSv2 был обязательным. Ключ имел тип `SYMMETRIC_DEFAULT` и состояние `Enabled`, а к роли EC2 была прикреплена политика `timecapsule-dev-app-kms`.

## PostgreSQL

В исходной версии запрос `SELECT message FROM capsules WHERE id = ?` вернул синтетический маркер. На стенде с KMS я выполнил следующий запрос к тестовой записи.

```sql
SELECT (message = 'IND-KMS-baseline-synthetic-marker')::int,
       (message = '')::int,
       (message_kms_ciphertext IS NOT NULL)::int,
       (opened_at IS NULL)::int
FROM capsules
WHERE id = 1 AND title = 'KMS protected capsule';
```

Результат `0|1|1|1` означает, что маркер в `message` отсутствовал, поле было пустым, шифротекст присутствовал, капсула оставалась запечатанной. После имитации отказа запрос `SELECT COUNT(*) FROM capsules WHERE title = 'Failure must not write plaintext';` вернул `0`.

## HTTP и ошибки KMS

| Действие | Сохранённый результат |
| --- | --- |
| Создание защищённой капсулы, `POST /capsules` | HTTP 302, 337 мс |
| Просмотр до открытия | Статус запечатанной капсулы, без маркера |
| Чтение после открытия, `GET /capsules/1` | HTTP 200, 195 мс, точное совпадение текста |
| Чтение и запись защищённой капсулы с неверным ARN | HTTP 503 в обоих случаях |
| Обычная капсула, `GET /wall` и `GET /health` во время отказа | HTTP 200 |
| Чтение после восстановления ARN | HTTP 200, 198 мс, точное совпадение текста |

Журнал приложения зафиксировал `IncorrectKeyException` для `Decrypt` и `NotFoundException` для `Encrypt`. Для отдельной проверки контекста я вызвал KMS из AWS CLI с синтетическим текстом.

```bash
aws kms encrypt --key-id "$KEY_ID" --plaintext "fileb://$INPUT_FILE" \
  --encryption-context Purpose=timecapsule-message,CapsuleId=890001 \
  --query CiphertextBlob --output text --region eu-central-1
aws kms decrypt --key-id "$KEY_ID" --ciphertext-blob "fileb://$CIPHERTEXT_FILE" \
  --encryption-context Purpose=timecapsule-message,CapsuleId=890001 \
  --query Plaintext --output text --region eu-central-1
```

После декодирования ответа `Encrypt` получилось 185 байт шифротекста. В `CIPHERTEXT_FILE` передал эти байты. `Decrypt` вернул точный исходный текст. Смена ID в контексте на `890002` вызвала `InvalidCiphertextException`.

## Проверка после удаления

```bash
aws cloudformation describe-stacks --stack-name "$STACK_ID" --region eu-central-1
aws kms describe-key --key-id "$KEY_ID" --region eu-central-1
```

Стек перешёл в `DELETE_COMPLETE`, ключ — в `PendingDeletion`. Запросы `ec2 describe-instances`, `ec2 describe-volumes`, `ec2 describe-images` и `ec2 describe-snapshots` подтвердили отсутствие оставшихся экземпляров, томов, AMI и снимков этой работы.

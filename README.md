# Решение кейса №23 от команды "Торвальдс"

### Terraform: тестовое окружение

Из каталога `terraform/`:

```bash
terraform init
terraform workspace select test
terraform plan -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
terraform apply -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
```

При первом запуске вместо `terraform workspace select test` выполните
`terraform workspace new test`. Workspace хранит отдельный state, но не
выбирает `.tfvars` автоматически.

Новый workspace имеет пустой state. Если ресурсы уже существуют, перед
применением потребуется миграция state и адресов модулей; иначе Terraform
может предложить создать ресурсы повторно.

Публичные SSH-ключи можно положить в `keys/` с расширением `.pub`.
Каталог игнорируется Git; при отсутствии ключей список будет пустым и в cloud init они не запишутся.

### Проверка стенда (smoke-тесты) /tests/check.sh

Скрипт проверяет публикацию веб-сервисов через шлюз `ugw`, закрытие административных портов снаружи и доступ к внутренним узлам через бастион.

#### Что проверяется

- Доступность панели `Linux-dash` по `http://<UGW_PUBLIC_IP>/` (HTTP `200`).
- Работу `whoami` на порту `8081` и передачу клиентских заголовков (`RemoteAddr` / `X-Forwarded-For`).
- Закрытие портов `22` и `8001` (консоль `ugw`) на внешнем интерфейсе.
- SSH-доступ к хосту `bastion` по DNAT (порт `BASTION_PORT`, по умолчанию `2222`).
- Доступ к `app1` (`10.10.20.11`) и статус контейнера `whoami` (`10.10.20.12`) через `ProxyJump`.

#### Требования

- Установлены `bash`, `curl`, `ssh` и `timeout`.
- Настроен доступ по SSH-ключу для пользователя `ops` к бастиону и внутренним узлам.

#### Запуск

```bash
chmod +x check.sh
UGW_PUBLIC_IP=203.0.113.10 BASTION_PORT=22022 ./check.sh
```
Переменная BASTION_PORT необязательна, по умолчанию порт 2222.

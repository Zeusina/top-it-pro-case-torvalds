# Решение кейса №23 от команды "Торвальдс"

### Terraform: тестовое окружение

Перед первым запуском подготовьте локальные секреты (они добавлены в `terraform/.gitignore` и не попадают в Git):

1. Авторизация в Selectel: положите `clouds.yml` в `terraform/clouds.yml` или `~/.config/openstack/clouds.yml`.
2. Пароль администратора UserGate NGFW (`Admin`): скопируйте шаблон и впишите свой пароль:
   ```bash
   cp terraform/secrets.auto.tfvars.example terraform/secrets.auto.tfvars
   ```
   *(Альтернативно можно передать пароль через переменную окружения `TF_VAR_ugw_admin_password` или ввести вручную по запросу Terraform.)*

Из каталога `terraform/`:

```bash
terraform init
terraform workspace select test
terraform plan -var-file=environments/test.tfvars
terraform apply -var-file=environments/test.tfvars
```

При первом запуске вместо `terraform workspace select test` выполните
`terraform workspace new test`. Workspace хранит отдельный state, но не
выбирает `.tfvars` автоматически.

Новый workspace имеет пустой state. Если ресурсы уже существуют, перед
применением потребуется миграция state и адресов модулей; иначе Terraform
может предложить создать ресурсы повторно.

### Проверка стенда (smoke-тесты) /tests/check.sh

Скрипт проверяет публикацию веб-сервисов через шлюз `ugw`, закрытие административных портов снаружи и доступ к внутренним узлам через бастион.

#### Что проверяется

- Доступность панели `Linux-dash` по `http://<UGW_PUBLIC_IP>/` (HTTP `200`).
- Работу `whoami` на порту `8081` и передачу клиентских заголовков (`RemoteAddr` / `X-Forwarded-For`).
- Закрытие портов `22` и `8001` (консоль `ugw`) на внешнем интерфейсе.
- SSH-доступ к хосту `bastion` по DNAT (порт `BASTION_PORT`, по умолчанию `2222`).
- Доступ к `app1` и статус контейнера `whoami` на `app2` через `ProxyJump`.
- Наличие собственных тестовых запросов (`trace=<id>`) в JSON-логе Nginx на `app1` (`/var/log/nginx/lab_access.json`, поля `remote`, `xff`, `status`, `rt`) и в логах контейнера `whoami` на `app2` (`docker logs whoami`).

#### Требования

- Установлены `bash`, `curl`, `ssh` и `timeout`.
- Настроен доступ по SSH-ключу для пользователя `ops` к бастиону и внутренним узлам.

#### Запуск

```bash
chmod +x tests/check.sh
UGW_PUBLIC_IP=203.0.113.10 BASTION_PORT=22022 ./tests/check.sh
```
Необязательные переменные окружения:
- `BASTION_PORT` — порт DNAT для SSH до бастиона (по умолчанию `2222`).
- `APP1_IP` — внутренний IP `app1` (по умолчанию `10.10.20.11`).
- `APP2_IP` — внутренний IP `app2` (по умолчанию `10.10.20.12`).

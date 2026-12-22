# Решение кейса №23 от команды "Торвальдс"

### Terraform: тестовое окружение

Перед первым запуском подготовьте локальные секреты (они добавлены в корневой `.gitignore` и не попадают в Git):

1. Авторизация в Selectel: положите `clouds.yml` в `terraform/clouds.yml` или `~/.config/openstack/clouds.yml`.
2. Пароль администратора UserGate NGFW (`Admin`): скопируйте шаблон и впишите свой пароль:
   ```bash
   cp terraform/secrets.auto.tfvars.example terraform/secrets.auto.tfvars
   ```
   Заполните все поля `ugw_init` и список `admin_ips`.

Оба state хранятся в S3 Selectel; настройте учётные данные S3 для Terraform и
доступ к бакету до `terraform init`. Сначала создайте публичный порт в
отдельном state. Для локального
`terraform/clouds.yml` переменная ниже нужна также провайдеру OpenStack;
если используется файл в домашнем каталоге, её можно не задавать:

```bash
cd terraform/public-ip
export OS_CLIENT_CONFIG_FILE=../clouds.yml
terraform init
terraform workspace new test
terraform apply -var-file=test.tfvars
unset OS_CLIENT_CONFIG_FILE
cd ..
```

Для уже существующего порта **не выполняйте первый apply до импорта**.
Остановите другие запуски Terraform для обоих state и сделайте их резервные
копии в защищённом месте: state может содержать секреты. Если прежний state
ещё локальный, сначала перенесите его в S3 с помощью `terraform init`.
Выберите workspace `test` в обоих каталогах. Из `terraform/` узнайте ID порта:

```bash
terraform state show selectel_vpc_public_port_v1.router_wan
```

Из `terraform/public-ip/` импортируйте этот ID в новый state. Для импорта
также задайте переменные `INFRA_PROJECT_ID` и `INFRA_REGION` из `clouds.yml`:

```bash
terraform import -var-file=test.tfvars selectel_vpc_public_port_v1.router_wan <ID_ПОРТА>
terraform plan -var-file=test.tfvars
terraform apply -var-file=test.tfvars
```

План не должен предлагать замену порта. Apply запишет outputs нового state.
Затем из `terraform/` удалите только прежнюю запись из state (не сам порт):

```bash
terraform state rm selectel_vpc_public_port_v1.router_wan
terraform plan -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
```

Проверьте, что план не создаёт и не заменяет публичный порт, прежде чем
продолжить. До `state rm` порт временно числится в обоих state: не запускайте
другие применения в этот промежуток. Если `clouds.yml` лежит в `terraform/`,
перед командами из `terraform/public-ip/` задайте
`OS_CLIENT_CONFIG_FILE=../clouds.yml`, а при возвращении в `terraform/`
снимите переменную.

После этого из каталога `terraform/`:

```bash
terraform init
terraform workspace select test
terraform plan -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
terraform apply -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
```

При первом запуске вместо `terraform workspace select test` выполните
`terraform workspace new test`. Workspace хранит отдельный state, но не
выбирает `.tfvars` автоматически.

Имена workspace в обоих каталогах должны совпадать. Обычные изменения и
`terraform destroy` основного стенда не удаляют публичный порт; его отдельный
state необходимо сохранять. `prevent_destroy` защищает порт от случайного
удаления или замены в его конфигурации. Изменения `wan` вносите в
`terraform/public-ip/test.tfvars` и применяйте отдельно.

Новый workspace имеет пустой state. Если ресурсы уже существуют, перед
применением потребуется миграция state и адресов модулей; иначе Terraform
может предложить создать ресурсы повторно.

Публичные SSH-ключи нужно положить в `keys/` с расширением `.pub`.
Каталог игнорируется Git. Все ключи из него автоматически передаются как
`ssh_public_keys` в шаблоны cloud-init; `app1`, `app2`, `bastion` и `monitoring` добавляют их пользователю `ops`.
Приватные ключи класть туда не нужно.
Если каталог пуст, у `ops` не будет ключей для входа; заранее
проверьте их наличие. Прежние ключи, прописанные в шаблоне, больше не
используются — добавьте нужные публичные ключи в `keys/`.

#### Cloud-init

Для каждой VM можно задать `user_data` непосредственно в `.tfvars` или
указать шаблон и строковые переменные. В `environments/test/compute.tfvars`
уже настроены примеры для `app1` и `app2`:

```hcl
vms = {
  app1 = {
    image_name = "Ubuntu 26.04 LTS 64-bit"
    zone       = "ru-3b"
    flavor     = "PRC20.2-2048"
    networks   = { dmz = { fixed_ip = "10.10.20.11" } }
    user_data_template = {
      path = "../cloud-init/app1.yaml.tftpl" # относительно каталога запуска Terraform
      vars = { hostname = "app1" }
    }
  }
}
```

Шаблоны находятся в корневом каталоге `cloud-init/`: `app1.yaml.tftpl`,
`app2.yaml.tftpl`, `bastion.yaml.tftpl`, `monitoring.yaml.tftpl` и `ugw.yaml.tftpl` содержат настройки соответствующих VM.
Например, начало `cloud-init/app1.yaml.tftpl`:

```yaml
#cloud-config
hostname: ${jsonencode(hostname)}
# ...остальные настройки app1
```

Используйте только один из параметров `user_data` и `user_data_template`.
Файл шаблона должен существовать до запуска Terraform. Образ VM должен
поддерживать cloud-init. Изменение user-data может привести к пересозданию VM;
не помещайте в него секреты, поскольку данные могут попасть в Terraform state.
Тип `vars` сейчас — `map(string)`, поэтому значения шаблона должны быть строками.
Для bastion список `app_ips` задаётся отдельно в `user_data_template` в
`environments/test/compute.tfvars` (включая `app1`, `app2` и `monitoring`); при изменении адресов обновляйте его вручную.

#### Секреты

`.tfvars`, игнорируемый Git, защищает только от случайного коммита: если
передать секрет в `user_data` или `user_data_template.vars`, он может
оказаться в state, планах и метаданных VM. `sensitive = true` скрывает вывод,
но не исключает значение из state. Файлы `*.secret.tfvars` добавлены в
`.gitignore` как дополнительная защита от случайного коммита, а не как
безопасный способ передачи секретов в cloud-init.

Для секретов приложения используйте внешнее хранилище: VM или приложение
должно получать их после запуска напрямую из хранилища, а Terraform —
передавать только несекретный адрес и идентификатор секрета. Для этого нужны
доступ VM к хранилищу и отдельный способ аутентификации без долгоживущего
секрета в `user_data` (например, поддерживаемая хранилищем идентичность VM).
В этом проекте такое хранилище и аутентификация пока не настроены.

Шаблон `cloud-init/ugw.yaml.tftpl` подключён к UGW. Заполните все поля объекта
`ugw_init` в `terraform/secrets.auto.tfvars` до запуска Terraform. Все три
интерфейса первоначально назначаются в зону Trusted. MGMT и DMZ получают адреса
по DHCP; WAN получает статический адрес и шлюз публичного порта Selectel,
где включён XML-RPC через HTTPS (TCP 4443, UserGate NGFW 7.3.3+).
DHCP на MGMT и DMZ может добавить внутренний шлюз по умолчанию; после запуска
проверьте, что маршрут по умолчанию указывает на WAN.
Terraform запускает `scripts/ugw-bootstrap.py` после создания UGW и ожидает
его успешного завершения перед созданием остальных VM. Скрипт настраивает
зоны, NAT, правила межсетевого экрана и reverse proxy через API UserGate 7.4.3.
Правила и их порядок задаются в `scripts/ugw-rules.json`; ссылки вида `$wan`,
`$app1_addr` и `$ssh` подставляются скриптом во время запуска. Список доступных
ссылок находится в `RULE_REFS` в `scripts/ugw-bootstrap.py`. Изменение JSON
повторно запускает bootstrap при следующем `terraform apply`. Удалённые из
конфигурации включённые правила автоматически не удаляются: их необходимо
отключить или удалить вручную перед повторным запуском.
Порядок существующих правил проверяется, но автоматически не меняется;
при перестановке или вставке правил может потребоваться изменить порядок в UserGate.
Для NAT включена запись событий, включая начало сессии.
Список `admin_ips` задаётся в `terraform/secrets.auto.tfvars`; временное
значение `0.0.0.0/0` не ограничивает доступ к bastion, Linux-dash и Grafana.
Адрес SIEM задаётся переменной `monitoring_ip` (по умолчанию `10.10.30.12`).
Правила межсетевого экрана разрешают `UDP 514` (syslog) из DMZ на SIEM, `TCP 9100` (`prometheus-node-exporter`) с SIEM на `app1`/`app2` и `TCP 9113` (`prometheus-nginx-exporter`) с SIEM на `app1`.
Общий домен сервисов задаётся через `domain`. При наличии
`certs/fullchain.pem` и `certs/privkey.pem` bootstrap импортирует сертификат
для домена в UserGate. Если оба файла отсутствуют, используется прежний
самоподписанный сертификат для публичного IP; при отсутствии одного из двух
файлов bootstrap завершится с ошибкой. HTTP перенаправляется на HTTPS через nginx
на app1 (порт 8082); корень домена перенаправляется на `/whoami`.
Последнее HTTPS-правило использует тот же внутренний порт 8082 и
перенаправляет только корень, остальные неизвестные пути возвращают 404.

На внешнем домене UserGate публикует `/whoami` для всех, `/dash/` и
`/grafana/` — только для `admin_ips`. Linux-dash дополнительно защищён Basic
Auth; задайте `dash_username` и `dash_password` в `terraform/secrets.auto.tfvars`.
Прямой DNAT на порт 8081 удаляется скриптом после проверки его параметров.
Пароль Basic Auth передаётся в cloud-init в кодировке base64 и хранится в
Terraform state и метаданных VM: ограничьте доступ к ним. На app1 хранится
только хеш пароля. Изменение user-data может пересоздать VM.

Сертификат Let's Encrypt для `topit-torvalds.dynv6.net` выпущен на SIEM.
Автоматическое продление пока не настроено: стандартный таймер Certbot не
сможет пройти HTTP-01 без маршрута проверки через UserGate. Перед окончанием
срока действия нужно повторно обеспечить HTTP-01, продлить сертификат,
скопировать оба PEM-файла в `certs/` и запустить bootstrap через Terraform.
`CLOSE_WAN_API` в `scripts/ugw-bootstrap.py` по умолчанию выключен: перед его
включением обеспечьте возможность последующих запусков скрипта через MGMT.
MAC-адреса MGMT и DMZ фиксированы; перед запуском проверьте, что MAC WAN больше
обоих. Изменение MAC пересоздаёт сетевые порты.
Для транзитного трафика на маршрутизирующих портах UGW в MGMT и DMZ разрешены
исходные адреса `0.0.0.0/0` через allowed address pairs; port security и
security groups остаются включены.
Доступ через внешние security groups должен быть разрешён отдельно; открытие
API на WAN увеличивает риск атак, поэтому ограничьте доступ доверенными IP.
Файл игнорируется Git и автоматически
загружается из каталога `terraform/`; на другой рабочей машине создайте его
по образцу `terraform/secrets.auto.tfvars.example`.
Значения должны быть непустыми однострочными строками.

**Пароль и лицензионные данные UGW будут храниться в Terraform state и
передаваться в user-data VM.** Ограничьте доступ к state, его резервным копиям,
планам, метаданным VM и файлу секретов. Изменение этих данных может привести
к пересозданию UGW.

Для небольшого ручного стенда секрет можно доставить после создания VM по
защищённому каналу, например SSH, не пропуская его через Terraform. При этом
нужно отдельно обеспечить права на файл, ограничить доступ и организовать
ротацию. Если секрет уже попадал в Git или state, его следует заменить и
проверить копии state и историю Git.

### Мониторинг и сбор логов (`monitoring`)

ВМ `monitoring` (hostname `monitoring`, IP `10.10.30.12`, сеть `MGMT`) настраивается шаблоном `cloud-init/monitoring.yaml.tftpl` и разворачивает стек наблюдаемости. Grafana доступна также на MGMT-адресе; остальные веб-порты привязаны к `127.0.0.1`:

| Компонент | Версия / пакет | Порт | Назначение |
|---|---|---|---|
| **VictoriaMetrics** | `victoriametrics/victoria-metrics:v1.157.0` | `127.0.0.1:8428` | Хранение и сбор Prometheus-метрик (`-promscrape.config`), ретеншен 14 дней, лимит кэша `256MB` |
| **Loki** | `grafana/loki:3.7.11` | `127.0.0.1:3100` | Хранение логов (TSDB `v13`, локальная ФС), ретеншен 7 дней |
| **Grafana Alloy** | `grafana/alloy:v1.22.0` | `127.0.0.1:12345` | Чтение `/var/log/remote/*.log` и отправка в Loki (`job="syslog"`) |
| **Grafana** | `grafana/grafana:13.3.2` | `127.0.0.1:3000`, `10.10.30.12:3000` | Источники `VictoriaMetrics` и `Loki`, дашборды `Lab Overview` и `Node Exporter Full` |
| **rsyslog** | системный пакет | `UDP 514` | Приём удалённых syslog-сообщений в `/var/log/remote/<IP>.log` (ротация 7 дней) |
| **node-exporter** | `prometheus-node-exporter` | `TCP 9100` | Метрики самого хоста `monitoring` |

Для стабильной работы на тарифе `PRC20.2-2048` (2 ГБ RAM) `cloud-init` создаёт `/swapfile` на 1 ГБ и задаёт `mem_limit` для контейнеров.

#### Источники метрик и логов

- **`app1` (`10.10.20.11`)**: `prometheus-node-exporter` (`9100`), `prometheus-nginx-exporter` (`9113`), `rsyslog` → `10.10.30.12:514/udp` (`/var/log/nginx/lab_access.json`, `/var/log/nginx/lab_error.log`, системные логи).
- **`app2` (`10.10.20.12`)**: `prometheus-node-exporter` (`9100`), `rsyslog` → `10.10.30.12:514/udp` (системные логи).
- **`monitoring` (`10.10.30.12`)**: `prometheus-node-exporter` (`host.docker.internal:9100`) и самомониторинг VictoriaMetrics (`127.0.0.1:8428`).
- **`ugw`**: SNMPv3 (SHA/AES) опрашивается с SIEM через `snmp-exporter`;
  CPU, RAM и заполнение диска журналов выводятся в `Lab Overview`. Адрес UGW
  берётся из шлюза подсети `mgmt`. Bootstrap настраивает экспорт журналов
  событий, трафика и веб-доступа по UDP syslog на SIEM; Loki читает файл
  `/var/log/remote/<адрес UGW>.log`.

Задайте `ugw_snmp_auth_password` и `ugw_snmp_priv_password` в локальном
`terraform/secrets.auto.tfvars`. Bootstrap включает SNMP только в зоне Management
и ограничивает доступ IP-адресом SIEM; при применении список разрешённых
SNMP-адресов этой зоны будет заменён. Учётные данные SNMP окажутся в state,
планах, user-data и файле `snmp.yml` на SIEM: ограничьте доступ к ним. Syslog
через UDP не шифруется и может терять сообщения. Для существующего стенда
проверьте план: изменение cloud-init может пересоздать monitoring VM.
После применения проверьте `up{job="ugw"}` и появление журнала UGW в Loki;
совместимость SNMP и API экспорта с конкретной версией UGW нужно проверить на стенде.

#### Доступ к Grafana

Grafana доступна на внешнем домене по пути `/grafana/` с адресов из `admin_ips`
и требует входа в саму Grafana. Для локального доступа можно открыть SSH-туннель:

```bash
ssh -J ops@<UGW_PUBLIC_IP>:2222 -L 3000:127.0.0.1:3000 ops@10.10.30.12
```

Логин — `admin`, начальный пароль задаётся переменной `grafana_admin_password` в
`terraform/secrets.auto.tfvars`. Он попадёт в Terraform state и VM user-data
(base64 не шифрует секрет); ограничьте доступ к state, планам и метаданным VM.
Значение действует только при первом создании администратора Grafana: существующий
`/opt/monitoring/.env` и пароль в базе Grafana автоматически не перезаписываются.
Для существующего стенда сохраните текущий пароль в переменной или отдельно
смените его в Grafana; одно изменение переменной пароль в базе не меняет.
Ранее созданный пароль можно посмотреть на `monitoring`:

```bash
sudo cat /opt/monitoring/.env
```

При первоначальной настройке cloud-init скачивает актуальный JSON дашборда
[Node Exporter Full (ID 1860)](https://grafana.com/grafana/dashboards/1860-node-exporter-full/)
с Grafana.com и подключает его к источнику VictoriaMetrics. Для этого SIEM
нужен исходящий HTTPS-доступ; обновление дашборда не происходит автоматически.

Конфиги и данные стека расположены в `/opt/monitoring/` (`compose.yaml`, `victoriametrics/`, `loki/`, `alloy/`, `grafana/`, `data/`), принятые syslog-файлы — в `/var/log/remote/`.

### Проверка стенда (smoke-тесты) /tests/check.sh

Скрипт проверяет публикацию веб-сервисов через шлюз `ugw`, закрытие административных портов снаружи, доступ к внутренним узлам через бастион и работу машины мониторинга `monitoring`.

#### Что проверяется

- Доступность панели `Linux-dash` по `https://<DOMAIN>/dash/` с Basic Auth.
- Работу `whoami` по `https://<DOMAIN>/whoami` (`RemoteAddr` / `X-Forwarded-For`).
- Закрытие портов `22`, `8001` (консоль `ugw`) и `8081` на внешнем интерфейсе.
- SSH-доступ к хосту `bastion` по DNAT (порт `BASTION_PORT`, по умолчанию `2222`).
- Доступ к `app1` и статус контейнера `whoami` на `app2` через `ProxyJump`.
- Наличие собственных тестовых запросов (`trace=<id>`) в JSON-логе Nginx на `app1` (`/var/log/nginx/lab_access.json`, поля `remote`, `xff`, `status`, `rt`) и в логах контейнера `whoami` на `app2` (`docker logs whoami`).
- На `monitoring` (при `CHECK_MONITORING=1`): запуск контейнеров `victoriametrics`, `loki`, `alloy`, `grafana`, готовность `rsyslog` (UDP `514`), `prometheus-node-exporter` (`9100`), HTTP health-эндпоинтов всех сервисов, наличие активных таргетов `up == 1` в VictoriaMetrics (`monitoring`, `app1` node+nginx, `app2` node) и доставку `trace=<id>` в `/var/log/remote/<APP1_IP>.log` и Loki (`{job="syslog"}`).

#### Требования

- Установлены `bash`, `curl`, `ssh` и `timeout`.
- Настроен доступ по SSH-ключу для пользователя `ops` к бастиону и внутренним узлам.

#### Запуск

```bash
chmod +x tests/check.sh
UGW_PUBLIC_IP=203.0.113.10 DOMAIN=example.com DASH_USERNAME=admin DASH_PASSWORD='<пароль>' ./tests/check.sh
```
Необязательные переменные окружения:
- `BASTION_PORT` — порт DNAT для SSH до бастиона (по умолчанию `2222`).
- `APP1_IP` — внутренний IP `app1` (по умолчанию `10.10.20.11`).
- `APP2_IP` — внутренний IP `app2` (по умолчанию `10.10.20.12`).
- `MONITORING_IP` — внутренний IP `monitoring` (по умолчанию `10.10.30.12`).
- `CHECK_MONITORING` — выполнять ли проверки `monitoring` (`1` по умолчанию; задайте `0`, чтобы пропустить).

### CI/CD (GitHub Actions)

В репозитории настроены три workflow:

- **Terraform CI** (`.github/workflows/validate-terraform.yaml`) — запускается на `push` в `main` и на `pull_request` при изменениях в `terraform/`, `cloud-init/`, `scripts/`, `tests/test_ugw_bootstrap.py` или самих workflow:
  - `validate`: на `push` в `main` и `pull_request` запускает `terraform fmt -check`, `terraform validate`, `terraform test` (для `terraform/` и `terraform/public-ip/`) и `python3 tests/test_ugw_bootstrap.py`.
  - `plan`: только на `pull_request` (кроме форков) подключается к S3 backend (workspace `test`) и запускает `terraform plan` со статусом в Job Summary.
- **CD Deploy Stand** (`.github/workflows/cd-deploy.yaml`) — ручной запуск по кнопке (`Actions → CD Deploy Stand → Run workflow`): выполняет `terraform plan -out=tfplan` и `terraform apply` для выбранного окружения (`test`).
- **CD Destroy Stand** (`.github/workflows/cd-destroy.yaml`) — ручное удаление стенда по кнопке (`Actions → CD Destroy Stand → Run workflow`): требует ввести `destroy` в поле подтверждения и выполняет `terraform destroy`. Отдельный state публичного IP (`terraform/public-ip`) при этом не затрагивается.

#### Необходимые GitHub Actions Secrets

Добавьте секреты в `Settings → Secrets and variables → Actions → Repository secrets` (чтобы они были доступны и для CI `plan`, и для CD `deploy`/`destroy`; при желании для CD можно дополнительно настроить правила одобрения в `Settings → Environments → test`):

| Секрет | Обязателен | Назначение |
|---|---|---|
| `AWS_ACCESS_KEY_ID` | Да | Ключ доступа к S3 Selectel (state backend) |
| `AWS_SECRET_ACCESS_KEY` | Да | Секретный ключ к S3 Selectel (state backend) |
| `CLOUDS_YAML` | Да | Содержимое файла `terraform/clouds.yml` |
| `TF_SECRETS_TFVARS` | Да | Содержимое файла `terraform/secrets.auto.tfvars` |
| `SSH_PUBLIC_KEYS` | Для Deploy (рекомендуется для CI Plan) | Публичные SSH-ключи (по одному в строке), записываются в `keys/*.pub` |
| `TLS_FULLCHAIN_PEM` | Опционально (в паре с `TLS_PRIVKEY_PEM`) | Содержимое `certs/fullchain.pem` |
| `TLS_PRIVKEY_PEM` | Опционально (в паре с `TLS_FULLCHAIN_PEM`) | Содержимое `certs/privkey.pem` |

# Решение кейса №23 от команды "Торвальдс"

### Terraform: тестовое окружение

Перед первым запуском подготовьте локальные секреты (оба файла добавлены в корневой `.gitignore` и в Git не попадают):

1. Авторизация в Selectel: положите `clouds.yml` в `terraform/clouds.yml` или `~/.config/openstack/clouds.yml`.
2. Пароль администратора UserGate NGFW (`Admin`): скопируйте шаблон `terraform/secrets.auto.tfvars.example` в `terraform/secrets.auto.tfvars`, заполните все поля `ugw_init` и список `admin_ips`.

```bash
cp terraform/secrets.auto.tfvars.example terraform/secrets.auto.tfvars
```

Оба state лежат в S3 Selectel, поэтому до `terraform init` настройте учётные данные S3 для Terraform и доступ к бакету. Сначала создаётся публичный порт в отдельном state. Если `clouds.yml` лежит локально в `terraform/`, передайте путь через `OS_CLIENT_CONFIG_FILE` (для файла в домашнем каталоге переменная не нужна):

```bash
cd terraform/public-ip
export OS_CLIENT_CONFIG_FILE=../clouds.yml
terraform init
terraform workspace new test
terraform apply -var-file=test.tfvars
unset OS_CLIENT_CONFIG_FILE
cd ..
```

Если порт уже существует, **не делайте первый `apply` до импорта**. Остановите другие запуски Terraform по обоим state и снимите резервные копии в защищённое место (в state могут быть секреты). Старый локальный state сначала перенесите в S3 через `terraform init`. Выберите workspace `test` в обоих каталогах и узнайте ID порта из `terraform/`:

```bash
terraform state show selectel_vpc_public_port_v1.router_wan
```

Перейдите в `terraform/public-ip/`, задайте переменные `INFRA_PROJECT_ID` и `INFRA_REGION` из `clouds.yml` и импортируйте порт в новый state:

```bash
terraform import -var-file=test.tfvars selectel_vpc_public_port_v1.router_wan <ID_ПОРТА>
terraform plan -var-file=test.tfvars
terraform apply -var-file=test.tfvars
```

План не должен предлагать замену порта; `apply` запишет outputs нового state. Затем вернитесь в `terraform/` и уберите только старую запись из state (сам порт останется на месте):

```bash
terraform state rm selectel_vpc_public_port_v1.router_wan
terraform plan -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
```

Убедитесь, что план не создаёт и не заменяет публичный порт. До `state rm` порт временно числится в обоих state, так что не запускайте в этот промежуток другие применения. (Если `clouds.yml` лежит в `terraform/`, на время работы в `terraform/public-ip/` ставьте `OS_CLIENT_CONFIG_FILE=../clouds.yml`, а при возврате в `terraform/` снимайте переменную.)

После этого из каталога `terraform/`:

```bash
terraform init
terraform workspace select test
terraform plan -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
terraform apply -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
```

При первом запуске вместо `terraform workspace select test` используйте `terraform workspace new test`. Учтите, что workspace изолирует state, но `.tfvars` сам не выбирает.

Имена workspace в обоих каталогах должны совпадать. Обычные правки и `terraform destroy` основного стенда не трогают публичный порт; его state нужно хранить отдельно, а от случайного удаления или замены защищает `prevent_destroy`. Менять `wan` нужно в `terraform/public-ip/test.tfvars` и применять отдельно.

В новом workspace state пустой. Если ресурсы уже существуют, сначала мигрируйте state и адреса модулей, иначе Terraform попытается создать всё заново.

Публичные SSH-ключи кладите в `keys/` с расширением `.pub` (каталог в `.gitignore`). Приватные ключи туда добавлять не надо. Все ключи из каталога автоматически передаются как `ssh_public_keys` в cloud-init, и `app1`, `app2`, `bastion` и `monitoring` прописывают их пользователю `ops`. Если каталог пуст, войти под `ops` по ключу не получится. Старые ключи, зашитые в шаблон, больше не используются.

#### Cloud-init

Для каждой VM можно задать `user_data` прямо в `.tfvars` или указать шаблон со строковыми переменными. В `environments/test/compute.tfvars` уже есть примеры для `app1` и `app2`:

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

Шаблоны лежат в `cloud-init/`: `app1.yaml.tftpl`, `app2.yaml.tftpl`, `bastion.yaml.tftpl`, `monitoring.yaml.tftpl` и `ugw.yaml.tftpl`. Начало `cloud-init/app1.yaml.tftpl`:

```yaml
#cloud-config
hostname: ${jsonencode(hostname)}
# ...остальные настройки app1
```

Указывайте либо `user_data`, либо `user_data_template`. Файл шаблона должен существовать до запуска Terraform, а образ VM должен поддерживать cloud-init. Правки user-data могут пересоздать VM, и секреты туда класть не стоит (они попадают в Terraform state). Тип `vars` сейчас `map(string)`, так что значения передавайте строками. Для `bastion` список `app_ips` задаётся отдельно в `user_data_template` в `environments/test/compute.tfvars` (включая `app1`, `app2` и `monitoring`), при смене адресов обновляйте его вручную.

#### Секреты

Файлы `.tfvars` в `.gitignore` спасают только от случайного коммита. Если передать секрет в `user_data` или `user_data_template.vars`, он осядет в state, планах и метаданных VM. `sensitive = true` прячет значение в выводе, но из state не убирает. Маска `*.secret.tfvars` в `.gitignore` добавлена по той же причине, а не как безопасный канал для cloud-init.

Правильная схема для секретов приложения: внешнее хранилище, откуда VM забирает их после старта по собственной идентичности, а Terraform передаёт только адрес и ID секрета. В этом проекте такое хранилище пока не настроено.

Шаблон `cloud-init/ugw.yaml.tftpl` подключён к UGW. До запуска Terraform заполните все поля `ugw_init` в `terraform/secrets.auto.tfvars` (непустыми однострочными строками; на другой машине создайте файл из `terraform/secrets.auto.tfvars.example`). Изначально все три интерфейса попадают в зону Trusted: MGMT и DMZ получают адреса по DHCP, а WAN получает статический адрес и шлюз публичного порта Selectel, где включён XML-RPC через HTTPS (TCP 4443, UserGate NGFW 7.3.3+). DHCP на MGMT и DMZ иногда добавляет внутренний шлюз по умолчанию, поэтому после старта проверьте, что маршрут по умолчанию смотрит в WAN.

После создания UGW Terraform запускает `scripts/ugw-bootstrap.py` и ждёт его успеха перед созданием остальных VM. Скрипт через API UserGate 7.4.3 настраивает зоны, NAT, правила межсетевого экрана и reverse proxy. Правила и их порядок описаны в `scripts/ugw-rules.json`, а ссылки вроде `$wan`, `$app1_addr` и `$ssh` подставляются из `RULE_REFS` в `scripts/ugw-bootstrap.py`. Правка JSON перезапускает bootstrap при следующем `terraform apply`. Включённые правила, удалённые из конфига, сами не удаляются: их нужно выключить или убрать вручную до повторного запуска. Порядок существующих правил скрипт проверяет, но не меняет, поэтому при перестановке или вставке может потребоваться поправить его в самом UserGate.

Для NAT включено логирование событий, включая старт сессии. Список `admin_ips` задаётся в `terraform/secrets.auto.tfvars`; временное значение `0.0.0.0/0` фактически ничего не ограничивает (бастион, Linux-dash и Grafana будут открыты всем). Адрес SIEM задаётся переменной `monitoring_ip` (по умолчанию `10.10.30.12`). Межсетевой экран разрешает `UDP 514` (syslog) из DMZ на SIEM, `TCP 9100` (`prometheus-node-exporter`) с SIEM на `app1`/`app2` и `TCP 9113` (`prometheus-nginx-exporter`) с SIEM на `app1`.

Общий домен сервисов задаётся через `domain`. Если есть оба файла `certs/fullchain.pem` и `certs/privkey.pem`, bootstrap импортирует сертификат в UserGate. Если обоих нет, берётся старый самоподписанный сертификат на публичный IP; если отсутствует только один, bootstrap упадёт с ошибкой. HTTP перенаправляется на HTTPS через nginx на `app1` (порт `8082`). Последнее HTTPS-правило на том же порту `8082` редиректит только корень `/` на `/whoami`, остальные неизвестные пути отдают `404`.

На внешнем домене UserGate публикует `/whoami` для всех, а `/dash/` и `/grafana/` только для `admin_ips`. Linux-dash дополнительно закрыт Basic Auth (`dash_username` и `dash_password` в `terraform/secrets.auto.tfvars`). Прямой DNAT на порт `8081` скрипт удаляет после проверки его параметров. Пароль Basic Auth передаётся в cloud-init в base64 и хранится в state и метаданных VM, поэтому ограничьте доступ к ним. На `app1` лежит только хеш пароля.

Сертификат Let's Encrypt для `topit-torvalds.dynv6.net` выпущен на SIEM. Автопродления пока нет: стандартный таймер Certbot не пройдёт HTTP-01 без маршрута через UserGate. Перед истечением срока нужно заново открыть HTTP-01, продлить сертификат, положить оба PEM-файла в `certs/` и прогнать bootstrap через Terraform.

Параметр `CLOSE_WAN_API` в `scripts/ugw-bootstrap.py` по умолчанию выключен. Прежде чем включать его, проверьте, что сможете запускать скрипт через MGMT. MAC-адреса MGMT и DMZ фиксированы: до запуска убедитесь, что MAC WAN больше обоих (смена MAC пересоздаёт сетевые порты). Для транзитного трафика на маршрутизирующих портах UGW в MGMT и DMZ разрешены исходные адреса `0.0.0.0/0` через allowed address pairs; port security и security groups остаются включены. Внешние security groups настраиваются отдельно. Помните, что открытый API на WAN повышает риск атак, поэтому ограничивайте доступ доверенными IP.

**Пароль и лицензионные данные UGW попадают в Terraform state и user-data VM.** Ограничьте доступ к state, его бэкапам, планам, метаданным VM и файлу секретов. Изменение этих полей может пересоздать UGW.

На небольшом ручном стенде секрет можно доставить уже после создания VM, например по SSH в обход Terraform (но права на файл, доступ и ротацию придётся настроить вручную). Если секрет когда-либо попал в Git или state, замените его и проверьте историю Git и копии state.

### Мониторинг и сбор логов (`monitoring`)

VM `monitoring` (hostname `monitoring`, IP `10.10.30.12`, сеть `MGMT`) настраивается шаблоном `cloud-init/monitoring.yaml.tftpl` и поднимает стек наблюдаемости. Grafana слушает и на MGMT-адресе, остальные веб-порты привязаны к `127.0.0.1`:

| Компонент | Версия / пакет | Порт | Назначение |
|---|---|---|---|
| **VictoriaMetrics** | `victoriametrics/victoria-metrics:v1.157.0` | `127.0.0.1:8428` | Хранение и сбор Prometheus-метрик (`-promscrape.config`), ретеншен 14 дней, лимит кэша `256MB` |
| **Loki** | `grafana/loki:3.7.11` | `127.0.0.1:3100` | Хранение логов (TSDB `v13`, локальная ФС), ретеншен 7 дней |
| **Grafana Alloy** | `grafana/alloy:v1.22.0` | `127.0.0.1:12345` | Чтение `/var/log/remote/*.log` и отправка в Loki (`job="syslog"`) |
| **Grafana** | `grafana/grafana:13.3.2` | `127.0.0.1:3000`, `10.10.30.12:3000` | Источники `VictoriaMetrics` и `Loki`, дашборды `Lab Overview` и `Node Exporter Full` |
| **rsyslog** | системный пакет | `UDP 514` | Приём удалённых syslog-сообщений в `/var/log/remote/<IP>.log` (ротация 7 дней) |
| **node-exporter** | `prometheus-node-exporter` | `TCP 9100` | Метрики самого хоста `monitoring` |

Чтобы стек стабильно жил на тарифе `PRC20.2-2048` (2 ГБ RAM), `cloud-init` создаёт `/swapfile` на 1 ГБ и задаёт `mem_limit` для контейнеров.

#### Источники метрик и логов

- **`app1` (`10.10.20.11`)**: `prometheus-node-exporter` (`9100`), `prometheus-nginx-exporter` (`9113`), `rsyslog` → `10.10.30.12:514/udp` (`/var/log/nginx/lab_access.json`, `/var/log/nginx/lab_error.log`, системные логи).
- **`app2` (`10.10.20.12`)**: `prometheus-node-exporter` (`9100`), `rsyslog` → `10.10.30.12:514/udp` (системные логи).
- **`monitoring` (`10.10.30.12`)**: `prometheus-node-exporter` (`host.docker.internal:9100`) и самомониторинг VictoriaMetrics (`127.0.0.1:8428`).
- **`ugw`**: SNMPv3 (SHA/AES) опрашивается с SIEM через `snmp-exporter`; CPU, RAM и заполнение диска журналов выводятся в `Lab Overview`. Адрес UGW берётся из шлюза подсети `mgmt`. Bootstrap настраивает экспорт журналов событий, трафика и веб-доступа по UDP syslog на SIEM; Loki читает `/var/log/remote/<адрес UGW>.log`.

Задайте `ugw_snmp_auth_password` и `ugw_snmp_priv_password` в `terraform/secrets.auto.tfvars`. Bootstrap включает SNMP только в зоне Management и ограничивает доступ адресом SIEM (текущий список разрешённых SNMP-адресов этой зоны будет перезаписан). Учтите, что SNMP-креды попадут в state, планы, user-data и файл `snmp.yml` на SIEM. Syslog поверх UDP не шифруется и может терять сообщения. На существующем стенде сначала проверьте план (правка cloud-init может пересоздать `monitoring`), а после применения проверьте `up{job="ugw"}` и появление журнала UGW в Loki. Совместимость SNMP и API экспорта с конкретной версией UGW стоит перепроверить на стенде.

#### Доступ к Grafana

На внешнем домене Grafana открывается по `/grafana/` только с адресов из `admin_ips` и просит собственный логин. Для локального доступа можно пробросить SSH-туннель:

```bash
ssh -J ops@<UGW_PUBLIC_IP>:2222 -L 3000:127.0.0.1:3000 ops@10.10.30.12
```

Логин: `admin`. Начальный пароль задаётся в `grafana_admin_password` в `terraform/secrets.auto.tfvars` (попадёт в state и user-data, base64 от чтения не защищает). Значение применяется только при первом создании администратора Grafana; существующий `/opt/monitoring/.env` и пароль в базе не перезаписываются. На уже поднятом стенде либо храните в переменной текущий пароль, либо меняйте его прямо в Grafana. Посмотреть ранее созданный пароль можно на `monitoring`:

```bash
sudo cat /opt/monitoring/.env
```

При первой настройке cloud-init скачивает актуальный JSON дашборда [Node Exporter Full (ID 1860)](https://grafana.com/grafana/dashboards/1860-node-exporter-full/) с Grafana.com и привязывает его к VictoriaMetrics. Для этого SIEM нужен исходящий HTTPS; дальше дашборд сам не обновляется.

Конфиги и данные стека лежат в `/opt/monitoring/` (`compose.yaml`, `victoriametrics/`, `loki/`, `alloy/`, `grafana/`, `data/`), принятые syslog-файлы в `/var/log/remote/`.

### Проверка стенда: `tests/check.sh`

Скрипт `tests/check.sh` запускает smoke-проверки стенда (публикация через `ugw`, закрытые порты, SSH через бастион, логи и мониторинг). Подробное описание проверок, требований и пример вывода находятся в [docs/check.sh.md](docs/check.sh.md).

```bash
chmod +x tests/check.sh
UGW_PUBLIC_IP=203.0.113.10 DOMAIN=example.com DASH_USERNAME=admin DASH_PASSWORD='<пароль>' ./tests/check.sh
```

Необязательные переменные: `BASTION_PORT` (`2222`), `APP1_IP` (`10.10.20.11`), `APP2_IP` (`10.10.20.12`), `MONITORING_IP` (`10.10.30.12`), `CHECK_MONITORING` (`1`).

### CI/CD (GitHub Actions)

В репозитории настроены три workflow:

- **Terraform CI** (`.github/workflows/validate-terraform.yaml`): срабатывает на `push` в `main` и на `pull_request` при изменениях в `terraform/`, `cloud-init/`, `scripts/`, `tests/test_ugw_bootstrap.py` или самих workflow:
  - `validate`: на `push` в `main` и `pull_request` гоняет `terraform fmt -check`, `terraform validate`, `terraform test` (для `terraform/` и `terraform/public-ip/`) и `python3 tests/test_ugw_bootstrap.py`.
  - `plan`: только на `pull_request` (кроме форков) подключается к S3 backend (workspace `test`) и запускает `terraform plan`, выводя статус в Job Summary.
- **CD Deploy Stand** (`.github/workflows/cd-deploy.yaml`): ручной запуск (`Actions → CD Deploy Stand → Run workflow`). Делает `terraform plan -out=tfplan` и `terraform apply` для выбранного окружения (`test`).
- **CD Destroy Stand** (`.github/workflows/cd-destroy.yaml`): ручное удаление стенда (`Actions → CD Destroy Stand → Run workflow`). Просит ввести `destroy` для подтверждения и запускает `terraform destroy`, не трогая отдельный state публичного IP (`terraform/public-ip`).

#### Необходимые GitHub Actions Secrets

Добавьте их в `Settings → Secrets and variables → Actions → Repository secrets`, чтобы секреты были доступны и для CI `plan`, и для CD `deploy`/`destroy` (правила одобрения для CD при желании настраиваются в `Settings → Environments → test`):

| Секрет | Обязателен | Назначение |
|---|---|---|
| `AWS_ACCESS_KEY_ID` | Да | Ключ доступа к S3 Selectel (state backend) |
| `AWS_SECRET_ACCESS_KEY` | Да | Секретный ключ к S3 Selectel (state backend) |
| `CLOUDS_YAML` | Да | Содержимое файла `terraform/clouds.yml` |
| `TF_SECRETS_TFVARS` | Да | Содержимое файла `terraform/secrets.auto.tfvars` |
| `SSH_PUBLIC_KEYS` | Для Deploy (рекомендуется для CI Plan) | Публичные SSH-ключи (по одному в строке), записываются в `keys/*.pub` |
| `TLS_FULLCHAIN_PEM` | Опционально (в паре с `TLS_PRIVKEY_PEM`) | Содержимое `certs/fullchain.pem` |
| `TLS_PRIVKEY_PEM` | Опционально (в паре с `TLS_FULLCHAIN_PEM`) | Содержимое `certs/privkey.pem` |

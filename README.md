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
`ssh_public_keys` в шаблоны cloud-init; `app1`, `app2` и `bastion` добавляют их пользователю `ops`.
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
`app2.yaml.tftpl` и `bastion.yaml.tftpl` содержат настройки соответствующих VM.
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
`environments/test/compute.tfvars`; при изменении DMZ-адресов приложений
обновляйте его вручную.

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
значение `0.0.0.0/0` не ограничивает доступ к bastion и Linux-dash.
Адрес SIEM задаётся переменной `siem_ip` (по умолчанию `10.10.30.12`).
Правило разрешает UDP 514 из DMZ в SIEM; экспорт журналов не настраивается.
Для Linux-dash включён HTTPS с самоподписанным сертификатом для публичного IP;
HTTP перенаправляется на HTTPS через nginx на app1 (порт 8082). Проверка TLS-сертификата API отключена.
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

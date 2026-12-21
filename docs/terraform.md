# Terraform: инфраструктура кейса №23 (команда «Торвальдс»)

## 1. Назначение

Terraform разворачивает тестовый стенд в облаке Selectel: две приватные сети, пять виртуальных машин, диски, сетевые порты и публичный IP. После создания шлюза он запускает его первичную настройку.

## 2. Архитектура

```mermaid
flowchart TB
    Internet((Интернет)) --- WAN[Публичный порт Selectel]
    WAN --- UGW[ugw: UserGate NGFW]
    UGW --- MGMT
    UGW --- DMZ
    subgraph MGMT[mgmt 10.10.30.0/24]
        bastion[bastion .11]
        monitoring[monitoring .12]
    end
    subgraph DMZ[dmz 10.10.20.0/24]
        app1[app1 .11]
        app2[app2 .12]
    end
```

| VM | Образ | Flavor | Сеть и адрес | Cloud-init              |
|---|---|---|---|-------------------------|
| `ugw` | `ngfw-sys` (shared) | `PRC20.4-8192` | mgmt и dmz (адрес шлюза подсети), wan | `ugw.yaml.tftpl`        |
| `app1` | Ubuntu 26.04 LTS | `PRC20.2-2048` | dmz `10.10.20.11` | `app1.yaml.tftpl`       |
| `app2` | Ubuntu 26.04 LTS | `PRC20.2-2048` | dmz `10.10.20.12` | `app2.yaml.tftpl`       |
| `bastion` | Ubuntu 26.04 LTS | `PRC20.2-2048` | mgmt `10.10.30.11` | `bastion.yaml.tftpl`    |
| `monitoring` | Ubuntu 26.04 LTS | `PRC20.2-2048` | mgmt `10.10.30.12` | `monitoring.yaml.tftpl` |


## 3. Структура

```text
terraform/
├── main.tf                  # сборка стенда и bootstrap UGW
├── variables.tf             # входные переменные и их проверки
├── providers.tf             # провайдеры openstack и selectel
├── terraform.tf             # версии провайдеров
├── backend.tf               # хранение state в S3
├── secrets.auto.tfvars.example
├── environments/test/       # networks.tfvars, compute.tfvars
├── modules/network/         # сеть и подсеть
├── modules/compute/         # диск, порты, VM
├── public-ip/               # отдельная конфигурация публичного IP
└── tests/                   # terraform test
```

Шаблоны cloud-init лежат в `../cloud-init/`, скрипт настройки шлюза и правила в `../scripts/`, публичные SSH-ключи в `../keys/`.

## 4. Провайдеры и state

| Провайдер | Версия | Для чего |
|---|---|---|
| `terraform-provider-openstack/openstack` | `3.4.0` | сети, порты, диски, VM |
| `selectel/selectel` | `~> 8.6.0` | публичный порт |

Нужен Terraform **1.10.0 или новее** (этого требует блокировка state через `use_lockfile`).

Учётные данные берутся из `clouds.yml` (секция `clouds.selectel`): сначала из каталога запуска, затем из `~/.config/openstack/clouds.yml`.

State хранится в S3 Selectel, бакет `torvalds-teraform-state`:

| Конфигурация | Ключ |
|---|---|
| `terraform/` | `case/terraform.tfstate` |
| `terraform/public-ip/` | `case/public-ip/terraform.tfstate` |

Основная конфигурация читает данные публичного IP через `terraform_remote_state`. Имена workspace в обоих каталогах должны совпадать.

Публичный IP вынесен отдельно, чтобы `terraform destroy` стенда его не удалял. Дополнительно стоит `prevent_destroy = true`.

## 5. Модули

### `modules/network`

Создаёт сеть и IPv4-подсеть с DHCP. Вход: `name`, `cidr`. Выходы: `network_id`, `subnet_id`, `subnet_cidr`, `subnet_gateway_ip`.

### `modules/compute`

Создаёт загрузочный диск, порты и VM. Выходы: `server_id`, `port_ids`, `private_ips`.

Особенности:

- Диск является отдельным ресурсом и не удаляется вместе с VM (`delete_on_termination = false`). При `terraform destroy` он удаляется как ресурс Terraform.
- Выход новой версии образа не пересоздаёт диск (`ignore_changes = [image_id]`).
- Порт типа `managed` создаётся модулем, порт типа `existing` (WAN) подключается по ID.
- `network_order` задаёт порядок интерфейсов. У `ugw` это `mgmt`, `dmz`, `wan`.

## 6. Логика `main.tf`

Порядок создания:

1. Сети `mgmt` и `dmz`.
2. VM `ugw` (`module.ugw`).
3. Настройка шлюза (`terraform_data.ugw_bootstrap`, запускает `ugw-bootstrap.py`).
4. Остальные VM (`module.compute`), они зависят от шага 3.

На шлюзе для портов `mgmt` и `dmz` разрешены любые адреса источника (`allowed_address_pairs = 0.0.0.0/0`), иначе транзитный трафик отбрасывался бы.

Bootstrap запускается повторно, если изменились: сама VM `ugw`, публичный IP, скрипт или правила, домен, сертификат, адреса `app1`, `app2`, `bastion` и SIEM, MAC-адреса шлюза, пароль администратора или список `admin_ips`.

Блок `moved` переносит ранее созданный шлюз из `module.compute` в `module.ugw` без пересоздания.

## 7. Переменные

| Переменная               | Описание                    | Ограничение |
|--------------------------|-----------------------------|---|
| `networks`               | сети и их CIDR              | |
| `vms`                    | описание VM                 | только `user_data` или `user_data_template`; `fixed_ip` нельзя вместе с `gateway = true` |
| `domain`                 | доменное имя сервисов       | корректный hostname |
| `dash_username`          | логин Linux-dash            | 1–64 символа: латиница, цифры, `.`, `_`, `-` |
| `dash_password`          | пароль Linux-dash           | от 16 символов, одна строка |
| `grafana_admin_password` | пароль Grafana              | 16–128 символов: латиница, цифры, `_`, `-` |
| `ugw_init`               | пароль и лицензия UGW       | все поля заполнены, в одну строку |
| `admin_ips`              | кому доступны админ-сервисы | минимум один IPv4 или CIDR |
| `monitoring_ip`          | адрес monitoring            | по умолчанию `10.10.30.12` |

## 8. Развёртывание

Что нужно заранее:

- Terraform и `python3` (его вызывает bootstrap);
- `clouds.yml` и учётные данные S3;
- `secrets.auto.tfvars`, созданный по образцу `secrets.auto.tfvars.example`;
- хотя бы один ключ `*.pub` в `keys/`.

**Шаг 1. Публичный IP** (один раз):

```bash
cd terraform/public-ip
export OS_CLIENT_CONFIG_FILE=../clouds.yml   # если clouds.yml лежит в terraform/
terraform init
terraform workspace new test
terraform apply -var-file=test.tfvars
unset OS_CLIENT_CONFIG_FILE
```

**Шаг 2. Стенд:**

```bash
cd ..
terraform init
terraform workspace new test     # в следующие разы: workspace select test
terraform plan  -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
terraform apply -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
```

**Удаление стенда** (публичный IP остаётся):

```bash
terraform destroy -var-file=environments/test/networks.tfvars -var-file=environments/test/compute.tfvars
```

Те же команды есть в `mise.toml` (`mise run terraform-plan-test` и другие).

## 9. Проверки

Тесты используют mock-провайдеры и не создают ресурсы в облаке:

```bash
cd terraform && terraform test
cd public-ip && terraform test
```

Они проверяют рендер cloud-init, состав сетей и VM, статические IP, порядок интерфейсов, валидацию переменных и повторное использование публичного порта.

Кроме того, при любых изменениях в папке `terraform/` GitHub Actions автоматически проверяет форматирование кода (`fmt -check`), инициализирует проект без подключения к state (`init -backend=false`) и проверяет конфигурацию на ошибки (`validate`). 

## 10. Безопасность и ограничения

- Пароли и лицензия UGW попадают в state и в user-data VM. `sensitive = true` только скрывает их в выводе. Доступ к бакету нужно ограничить.
- В образце `admin_ips = ["0.0.0.0/0"]` открывает админ-сервисы всем. На рабочем стенде укажите свои адреса.
- Изменение cloud-init может привести к пересозданию VM. Проверяйте `plan` перед `apply`.
- MAC-адреса `mgmt` и `dmz` зафиксированы. MAC порта WAN должен быть больше обоих.

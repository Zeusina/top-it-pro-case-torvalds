# Виртуальная машина `bastion`

## Назначение

`bastion` стоит в сети `mgmt` (`10.10.30.11`) и работает как единственная точка SSH-входа в инфраструктуру. Прямого внешнего IP у машины нет. Администраторы подключаются к ней снаружи через DNAT на шлюзе `ugw` (порт `2222` перенаправляется на `22`), а дальше попадают на `app1`, `app2` и `monitoring` по `ProxyJump`.

## Параметры ВМ

Конфигурация задана в [compute.tfvars](../terraform/environments/test/compute.tfvars), значения по умолчанию хранятся в [variables.tf](../terraform/modules/compute/variables.tf).

| Параметр | Значение |
|---|---|
| Hostname / имя ВМ | `bastion` |
| Образ | `Ubuntu 26.04 LTS 64-bit` (`public`) |
| Зона доступности | `ru-3b` |
| Flavor | `PRC20.2-2048` (2 vCPU, 2 ГБ RAM) |
| Загрузочный диск | `bastion-boot`, 20 ГБ (`delete_on_termination = false`) |
| Сеть и IP | `mgmt` (`10.10.30.0/24`), статический IP `10.10.30.11` |
| Шаблон cloud-init | `cloud-init/bastion.yaml.tftpl` |
| Переменные шаблона | `hostname = "bastion"`, `ssh_public_keys` (из `keys/*.pub`), `app_ips = ["10.10.20.11", "10.10.20.12", "10.10.30.12"]` |

В [main.tf](../terraform/main.tf) для `module.compute` задан `wait_for` на завершение `terraform_data.ugw_bootstrap`. Это сделано для ускорения запуска, потому что диски и сетевые порты создаются еще во время инициализации шлюза.
Правила на `ugw` описаны в [ugw-rules.json](../scripts/ugw-rules.json):

| Правило | Тип | Откуда | Куда | Порт | Назначение |
|---|---|---|---|---|---|
| `iac-dnat-bastion` | DNAT | `admin_addresses` (`wan`) | `public_addr` -> `bastion` | `2222` -> `22/tcp` | Вход администраторов снаружи |
| `iac-inbound-ssh` | Firewall | `admin_addresses` (`wan`) | `bastion` (`mgmt`) | `ssh` | Разрешает прохождение SSH после DNAT |
| `iac-bastion-ssh` | Firewall | `bastion` (`mgmt`) | `app1`, `app2` (`dmz`) | `ssh` | Переход с бастиона на серверы приложений |
| `iac-web-egress` + `iac-snat` | Firewall + SNAT | `mgmt` | `wan` | `http`, `https` | Исходящий доступ в интернет |
| `iac-dns-egress` | Firewall | `mgmt` | `wan` | `dns`, `dns_tcp` | Разрешение доменных имён |


## Настройка через cloud-init

Шаблон [bastion.yaml.tftpl](../cloud-init/bastion.yaml.tftpl) минимален и настраивает только учётную запись и SSH-демон.

Создаётся пользователь `ops` с оболочкой `/bin/bash`, заблокированным паролем (`lock_passwd: true`) и беспарольным `sudo` (`ALL=(ALL) NOPASSWD:ALL`). Публичные ключи подставляются из локального каталога `keys/*.pub`. На уровне cloud-init отключены вход по паролю (`ssh_pwauth: false`) и вход под `root` (`disable_root: true`).

Дальше записывается `/etc/ssh/sshd_config.d/00-lab.conf` (`root:root`, права `0644`):

- Вход разрешён только пользователю `ops` и только по ключам (`PubkeyAuthentication yes`, `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin no`, `PermitEmptyPasswords no`).
- Из всех видов проброса включён только локальный TCP-форвардинг (`AllowTcpForwarding local`). Агентский форвардинг, X11, туннели и `GatewayPorts` выключены.
- Директива `PermitOpen` ограничивает цели проброса списком `app_ips` с портом `22`. На тестовом стенде это `10.10.20.11:22`, `10.10.20.12:22` и `10.10.30.12:22`.
- Установлены `MaxAuthTries 3`, `LoginGraceTime 30` и `LogLevel VERBOSE`.

В `runcmd` выполняются две команды: `sshd -t` проверяет синтаксис конфигурации, после чего `systemctl restart ssh` применяет настройки.

Дополнительных пакетов, `rsyslog`-пересылки и `node_exporter` на бастионе нет, то есть логи с него мы не собираем


### SSH-доступ к внутренним VM через `bastion`

Администратор подключается к `app1`, `app2` или `monitoring` только через бастион. Ключ проверяется на бастионе и ещё раз на самой VM, вход по паролю отключён везде.

```mermaid
sequenceDiagram
    autonumber
    actor A as Администратор
    participant NAT as ugw: NAT
    participant FW as ugw: межсетевой экран
    participant B as bastion: sshd
    participant H as app1 или app2: sshd

    A->>NAT: ssh -J ops@PUBLIC_IP:2222 ops@10.10.20.11
    Note over NAT: DNAT iac-dnat-bastion: источник из admin_ips,<br/>порт 2222 на публичном адресе превращается в bastion:22
    NAT->>FW: соединение к 10.10.30.11:22, из WAN в MGMT
    Note over FW: Правило iac-inbound-ssh: источник из admin_ips,<br/>цель только bastion
    FW->>B: TCP 22
    B-->>A: проверка ключа пользователя ops
    A->>B: запрос туннеля direct-tcpip на 10.10.20.11:22
    Note over B: AllowTcpForwarding local.<br/>PermitOpen разрешает только app1:22, app2:22, monitoring:22
    B->>FW: соединение к app1:22, из MGMT в DMZ
    Note over FW: Правило iac-bastion-ssh: источник только bastion,<br/>цели app1 и app2, порт 22
    FW->>H: TCP 22
    H-->>A: проверка ключа ops, сквозной сеанс через бастион
```

## Подключение и проверка

Вход на сам бастион:

```bash
ssh -p 2222 ops@<UGW_PUBLIC_IP>
```

Переход к внутренним хостам через `ProxyJump`:

```bash
ssh -J ops@<UGW_PUBLIC_IP>:2222 ops@10.10.20.11   # app1
ssh -J ops@<UGW_PUBLIC_IP>:2222 ops@10.10.20.12   # app2
ssh -J ops@<UGW_PUBLIC_IP>:2222 ops@10.10.30.12   # monitoring
```

### Что проверяется автоматически

- В [test_environment.tftest.hcl](../terraform/tests/test_environment.tftest.hcl) тест `test_environment` рендерит шаблон бастиона и проверяет наличие строки `PermitOpen 10.10.20.11:22 10.10.20.12:22 10.10.30.12:22`.
- В [check.sh](../tests/check.sh) есть три проверки, завязанные на бастион:
  - `check_port_closed 22` убеждается, что стандартный порт `22` снаружи недоступен;
  - `check_bastion_ssh` заходит на `ops@<UGW_PUBLIC_IP>` по порту `2222` и проверяет `hostname`;
  - `check_app1_proxycommand` и остальные проверки внутренних машин ходят через `ProxyCommand` (`ssh -W %h:%p`) через бастион.



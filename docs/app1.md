# Виртуальная машина `app1` (Linux-dash)

## 1. Назначение

`app1` работает в сети `dmz` без публичного IP. На ней установлена панель состояния хоста Linux-dash. Go-сервер доступен только локально на `127.0.0.1:8080`; nginx публикует его по пути `/dash/` с HTTP Basic Auth. Снаружи панель открывается через UserGate по адресу `https://<DOMAIN>/dash/` только для адресов из `admin_ips`.

Эта же ВМ обслуживает перенаправления: HTTP-запросы переводятся на HTTPS, а корень сайта `/` ведёт на общедоступный `/whoami`, который работает на `app2`.

## 2. Параметры и сеть

Конфигурация задана в `terraform/environments/test/compute.tfvars` и `cloud-init/app1.yaml.tftpl`.

| Параметр | Значение |
|---|---|
| Имя, образ | `app1`, `Ubuntu 26.04 LTS 64-bit` |
| Зона, ресурсы | `ru-3b`, `PRC20.2-2048` (2 vCPU, 2 ГБ RAM) |
| Диск | `app1-boot`, 20 ГБ; при удалении ВМ том сохраняется |
| Адрес | `10.10.20.11` в `dmz` (`10.10.20.0/24`) |
| Доступ по SSH | Пользователь `ops`, ключи из `keys/*.pub`, подключение через бастион |

`terraform/main.tf` создаёт ВМ после завершения `ugw_bootstrap`, чтобы к первому запуску работали NAT и правила выхода в интернет.

```mermaid
flowchart LR
    Admin[Администратор] -->|HTTPS 443 /dash/| UGW[ugw]
    Client[Клиент] -->|HTTP 80 или HTTPS 443 /| UGW
    UGW -->|HTTP 80 /dash/| Nginx[app1: nginx]
    UGW -->|HTTP 8082: редирект| Nginx
    Nginx -->|127.0.0.1:8080| Dash[Linux-dash]
    Admin -->|SSH 2222| UGW
    UGW -->|DNAT SSH 22| Bastion[bastion]
    Bastion -->|SSH 22| App1[app1]
    Mon[monitoring] -->|TCP 9100, 9113| Exporters[app1: экспортеры]
    Nginx -->|UDP 514: syslog| Mon
```

Основные маршруты:

| Запрос | Путь |
|---|---|
| `https://<DOMAIN>/dash/` | `ugw:443` → `app1:80` → Basic Auth в nginx → Linux-dash `127.0.0.1:8080` |
| `http://<DOMAIN>/` и `https://<DOMAIN>/` | `ugw` → `app1:8082` → перенаправление на `https://<DOMAIN>/whoami` |
| SSH к `app1` | `ugw:2222` → бастион `10.10.30.11` → `app1:22` |

Публикация `/dash/` ограничена `admin_ips` в правилах UserGate `iac-linuxdash-https` и `iac-inbound-linuxdash`. Прямого публичного доступа к порту `8080` нет. Для мониторинга разрешены `TCP 9100` и `9113` от `monitoring`; `app1` отправляет журналы туда по `UDP 514`.

### 2.2. Запрос администратора к Linux-dash

Сервис доступен только с адресов из `admin_ips` и дополнительно защищён Basic Auth на `nginx`.

```mermaid
sequenceDiagram
    autonumber
    actor A as Администратор
    participant RP as ugw: reverse proxy
    participant FW as ugw: межсетевой экран
    participant NG as app1: nginx, порт 80
    participant LD as app1: Linux-dash, 127.0.0.1:8080
    participant M as monitoring

    A->>RP: GET https://DOMAIN/dash/, TCP 443
    alt адрес источника не входит в admin_ips
        Note over RP: Правило iac-linuxdash-https не подходит.<br/>Доступ к /dash/ не предоставляется,<br/>неизвестные пути получают 404
        RP-->>A: отказ
    else адрес входит в admin_ips
        Note over RP: Завершение TLS.<br/>Путь /dash переписывается на app1/dash
        RP->>FW: HTTP к 10.10.20.11:80
        Note over FW: Правило iac-inbound-linuxdash: источник из admin_ips,<br/>цель app1, порт 80
        FW->>NG: GET /dash/
        alt нет учётных данных
            NG-->>A: 401 Unauthorized, запрос логина и пароля
            A->>NG: повторный GET /dash/ с Authorization, тот же путь через ugw
        end
        Note over NG: Проверка Basic Auth по /etc/nginx/.dash-htpasswd
        NG->>LD: proxy_pass на http://127.0.0.1:8080/
        LD-->>NG: данные о системе app1
        NG-->>FW: 200 OK
        FW-->>RP: ответ
        RP-->>A: 200 OK по HTTPS
    end
    NG--)M: JSON-лог доступа, rsyslog UDP 514
```

## 3. Что настраивает cloud-init

Шаблон `cloud-init/app1.yaml.tftpl`:

1. Создаёт пользователя `ops`, добавляет SSH-ключи и отключает вход по паролю.
2. Устанавливает nginx, Git, Go и инструменты сборки, `rsyslog`, `prometheus-node-exporter` и `prometheus-nginx-exporter`.
3. Клонирует `tariqbuilds/linux-dash`, переключается на коммит `186a802ea76e8bfcab7e8e7ebc533b74f80306fc`, собирает Go-сервер и запускает его как службу `linuxdash`.
4. Настраивает nginx: Basic Auth для `/dash/`, проксирование на локальный Linux-dash и сервер перенаправлений на порту `8082`.
5. Включает экспортеры метрик и пересылку системных журналов и логов nginx на `monitoring` (`10.10.30.12`).

Логин и пароль панели задаются переменными Terraform `dash_username` и `dash_password`. На ВМ nginx использует файл `/etc/nginx/.dash-htpasswd` с хешем пароля.

## 4. Логи, метрики и проверка

Запросы nginx записываются в `/var/log/nginx/lab_access.json`. В записи есть адрес клиента, `X-Forwarded-For`, URI, статус и время ответа. Ошибки пишутся в `/var/log/nginx/lab_error.log`; состояние Linux-dash можно смотреть через `journalctl -u linuxdash`. `rsyslog` пересылает эти записи на `monitoring`, где они попадают в `/var/log/remote/10.10.20.11.log` и затем в Loki.

`prometheus-node-exporter` отдаёт метрики ОС на `9100`, `prometheus-nginx-exporter` отдаёт метрики nginx на `9113`. VictoriaMetrics опрашивает оба сервиса раз в 15 секунд; графики nginx доступны в Grafana.

В `terraform/tests/test_environment.tftest.hcl` проверяется шаблон cloud-init, включая Basic Auth и перенаправления. `tests/check.sh` проверяет ответ `/dash/` с авторизацией, закрытый публичный порт `8080`, SSH через бастион, запись тестового запроса в логе nginx и, при `CHECK_MONITORING=1`, метрики и логи на `monitoring`.

Запуск проверки из корня репозитория:

```bash
UGW_PUBLIC_IP='<IP_UGW>' DOMAIN='<DOMAIN>' DASH_USERNAME='<USER>' DASH_PASSWORD='<PASSWORD>' ./tests/check.sh
```

Ручная проверка после входа через бастион:

```bash
ssh -J 'ops@<IP_UGW>:2222' ops@10.10.20.11
systemctl status linuxdash nginx prometheus-node-exporter prometheus-nginx-exporter rsyslog
curl -I http://127.0.0.1/dash/   # без пароля ожидается 401
sudo tail -f /var/log/nginx/lab_access.json
```

## 5. Что учитывать

- `0.0.0.0/0` в `admin_ips` не ограничивает доступ к `/dash/` по адресу источника; в этом случае остаётся Basic Auth.
- Пароль передаётся в cloud-init через base64. Его значение присутствует в Terraform state и user-data ВМ; base64 не является шифрованием.
- Изменения `user_data` могут привести к пересозданию ВМ. Перед `terraform apply` проверяйте план.
- Пакеты устанавливаются до цикла ожидания доступности GitHub. Если NAT не работал при первом запуске, смотрите `/var/log/cloud-init-output.log`.

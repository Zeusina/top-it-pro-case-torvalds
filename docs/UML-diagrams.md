
### 3.5. SSH-доступ к внутренним VM через `bastion`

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


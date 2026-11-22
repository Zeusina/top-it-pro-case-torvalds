# Схема сети для уровня 1
В данной схеме не указываются ip адреса сетей, но были выбраны следующие значения:

`DMZ`: 10.32.1.0/24

`MGMT`: 10.32.0.0/24

`WAN` выбирается случайно на стороне selectel

```mermaid

flowchart TB
    UGW["UGW"]

    subgraph WAN["WAN"]
        direction TB
        WAN_IF["WAN Interface"]
    end

    subgraph MGMT["MGMT"]
        direction TB
        MGMT_IF["MGMT Interface"]
        Bastion["bastion"]
    end

    subgraph DMZ["DMZ"]
        direction LR
        DMZ_IF["DMZ Interface"]
        app1["app1"]
        app2["app2"]
    end

    UGW --- WAN_IF
    UGW --- MGMT_IF
    UGW --- DMZ_IF

    MGMT_IF --- Bastion
    DMZ_IF --- app1
    DMZ_IF --- app2

```
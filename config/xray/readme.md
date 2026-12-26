# Xray 节点安装

`xray-install.sh` 提供 VLESS Encryption 和 SS2022 两种落地节点。

安装器适用于使用 APT 和 systemd 的 Debian / Ubuntu，请以 root 运行。两种协议共用同一个 Xray 服务，首次安装默认使用 **v26.12.22**。

## 安装与使用

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/volcano242/volcano/refs/heads/main/config/xray/xray-install.sh)
```

进入菜单后，直接回车即可部署 VLESS Encryption。

| 选项 | 功能 |
| --- | --- |
| 1. 部署 VLESS Encryption | 使用 ML-KEM-768、RAW TCP 与 Vision。服务端采用 `xorpub.600s`，客户端采用 `xorpub.0rtt`。 |
| 2. 部署 SS2022 | 使用 `2022-blake3-aes-256-gcm`，支持 TCP 和 UDP。安装器自动生成 32 字节随机密钥。 |
| 3. 部署 VLESS Encryption 和 SS2022 | 在同一服务下部署两个协议，各用一个端口。若已有其中一个，只补装另一个。 |
| 4. 查看节点信息 | 读取当前 `config.json`，重新生成并输出全部节点。 |
| 5. 更新 Xray 版本 | 显示当前版本和 GitHub 最近 10 个稳定版本，按从新到旧编号。回车选第 1 项，也可选用较早的版本。 |

安装器自动生成新节点的凭据。补装协议时，将新入站加入现有 `config.json`，原节点的端口、UUID 和密钥继续有效。新配置通过预检后，Xray 会重启以加载配置，现有连接可能短暂中断。

### 端口

新端口须为 **1–9999** 的整数，两个协议各用不同端口。安装器会检查端口是否已被占用。VLESS Encryption 检查 TCP，SS2022 同时检查 TCP 和 UDP。

安装器禁用端口 `21`、`22`、`23`、`25`、`53`、`110`、`135–139`、`445`、`465`、`587`、`3306`、`3389`。请在云服务器安全组中放行 VLESS Encryption 的 TCP 端口，以及 SS2022 的 TCP 和 UDP 端口。

## 更换核心版本

运行安装器并选第 5 项，再按编号选择目标版本。若目标与当前版本相同，安装器会直接退出。

更换版本前，安装器校验官方发行包的 SHA-256，并用新核心预检现有配置。预检通过后，备份旧核心，再替换二进制文件并重启服务。若启动失败，安装器会尝试回滚。升级与降级均沿用现有配置、节点凭据和 GeoData。

## GeoData

安装器从 [MetaCubeX meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat/releases/latest) 获取 `geoip.dat` 和 `geosite.dat`，验证 SHA-256 后写入资源目录。

此后由 Xray 根据 `config.json` 中的 `geodata` 配置，于进程本地时间每日 04:00 下载并热加载两份文件。安装器创建的服务采用新加坡时间。此功能要求 Xray v26.4.25 或更新版本。



## 服务与文件

| 路径或单元 | 用途 |
| --- | --- |
| `xray.service` | Xray 主服务。由安装器创建的服务以 root 运行，进程时区为 `Asia/Singapore`（UTC+8）。 |
| `/usr/local/bin/xray` | Xray 核心程序。 |
| `/usr/local/etc/xray/config.json` | 服务端配置和密钥。 |
| `/usr/local/etc/xray/nodes.json` | 全部节点的客户端配置，文件权限为 `0600`。 |
| `/usr/local/share/xray/` | GeoData 资源目录。 |
| `/usr/local/lib/xray-backup/` | 部署和更换核心时的备份目录。 |

首次生成的 Xray 配置关闭日志，内置 DNS 按顺序查询 `1.1.1.1` 和 `8.8.8.8`。目标流量由 `freedom` 直连。域名拨号采用 `UseIP` 和 IPv4 优先的 Happy Eyeballs，连接尝试间隔为 250 毫秒，并发上限为 4。

## 客户端和服务端配置示例

以下两份配置相互对应，使用公开的演示凭据和示例地址 `203.0.113.10`。部署时请采用安装器生成的配置和凭据。

### 服务端 `config.json`

配置文件位于 `/usr/local/etc/xray/config.json`。示例在同一服务中启用 VLESS Encryption 和 SS2022。

```json
{
  "log": {
    "loglevel": "none"
  },
  "dns": {
    "servers": [
      {
        "address": "1.1.1.1"
      },
      {
        "address": "8.8.8.8"
      }
    ],
    "enableParallelQuery": false
  },
  "inbounds": [
    {
      "tag": "vless-enc-in",
      "listen": "::",
      "port": 8399,
      "protocol": "vless",
      "settings": {
        "users": [
          {
            "id": "2ee9ab71-d064-4bc2-af60-b6c8f7d67dd4",
            "flow": "xtls-rprx-vision"
          }
        ],
        "decryption": "mlkem768x25519plus.xorpub.600s.Itbc5pTbNIk3fy7VRoRJTtYwfuRW3Q5eGHpPhS0qWu_oDu4wAcnWwNODk68KeHx9uhfqwVQQPAT8YRD8Wpk1LQ"
      },
      "streamSettings": {
        "network": "raw",
        "security": "none"
      }
    },
    {
      "tag": "ss-in",
      "listen": "::",
      "port": 8388,
      "protocol": "shadowsocks",
      "settings": {
        "method": "2022-blake3-aes-256-gcm",
        "password": "5JLzInDHnWyLS6gWozo5l7uX/0xMsKJ7EXiFmuvG4u4=",
        "network": "tcp,udp"
      }
    }
  ],
  "outbounds": [
    {
      "tag": "direct",
      "protocol": "freedom",
      "settings": {},
      "streamSettings": {
        "sockopt": {
          "domainStrategy": "UseIP",
          "happyEyeballs": {
            "tryDelayMs": 250,
            "prioritizeIPv6": false,
            "interleave": 1,
            "maxConcurrentTry": 4
          }
        }
      }
    }
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {
        "network": "tcp,udp",
        "outboundTag": "direct"
      }
    ]
  },
  "geodata": {
    "cron": "0 4 * * *",
    "assets": [
      {
        "file": "geoip.dat",
        "url": "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.dat"
      },
      {
        "file": "geosite.dat",
        "url": "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.dat"
      }
    ]
  }
}
```

### 客户端 `nodes.json`

安装完成后，终端会输出全部节点，并写入 `/usr/local/etc/xray/nodes.json`。菜单第 4 项每次从 `config.json` 重新生成并输出该文件，无需重启 Xray。

输出采用 JSON Lines 格式，每行一个紧凑的 JSON 对象，没有外层数组、标题或空行；没有节点时输出为空。将所需的节点对象添加到客户端配置的 `proxies` 列表中。

```jsonl
{"type":"vless","udp":true,"server":"203.0.113.10","port":8399,"uuid":"2ee9ab71-d064-4bc2-af60-b6c8f7d67dd4","flow":"xtls-rprx-vision","network":"tcp","encryption":"mlkem768x25519plus.xorpub.0rtt.ZbKB4sAAcwMX0rRaakGmCXcep2VAUZqcUrd0jyOz5uFrZ8ZbPYh2Aue82gR-kePO3fKqDZtK_zbBe9uPcgFeIMnLWsJZS-GOb0WlonFLl0I91Vq_60ZCDnsCNruX-8Sbg1PBEtiRFxVomMKLnxA89WMwoRa5sYXOJQBmzxZSDFA6deKS3Kp8Z1oYgExd1fp7dYJAaYlYh7FqU9uHRGZfqXVjOygjGYlt-HgAb1xuXHFH3lct10BjAsyHRSKNQ9EOnTNGciXODwIc1kSpHPLAHZBve7qg84V3hAYy-RFhV_BESeucq8xEgLARXHBTvawJjuJ53xpkeOcJkNRGaJI9xqq_01gUlhZbkauwMlHFOva6OQYpbsC5HTEzuNVvCGMiQFChUKdj2mV724dAxtiKRRvCd1MUnITArRuAvsTFmPSxn0tWrPW6NFRT_xs9szqHVnI544QBnnYrh8hDnqE5QJO1trQlWBLKFqCfC7tAX3yoy8seb8IOszS0NzR9MNwAnEJgE3yPRjBOToKAHLcVIdc_pBGJYHA3A1J_sCaGltd51Zhn3adapfOceggHwOphP0GXZqTA4FJdQZdYz-F9_RiAbFlSTXmdhVCHjgtwW-Sl13wMsagbeuO5N-YM1TkKIAIAPsEowIau_ZJ6iDiJ5too0kwpHNxtlvgjNEufl6xl4NB2UZOUEtYlG8hwbDlH7YlwdQxvrNpZb0PETjCazpWId5srTQOoL_ciqmAw22yr9VOkDWg0DmQoUNZY9QXQbjE6mhQM6DpEkEkHPhoc5oUgGnVVeYsv3LxXwcCyjPNK8cods3FqWZESTYS0j7CpBJPPvqxTcTNemuOS34wd89RAsZhiRreugdmaitrFx9qIMPtrgrhEKJylswkkVZc8TCK2e6tgzWkkb0RmQTulIQF8z1WJuJsKlbuKQJd1ewMQjRkkBsCw_ICEFQp3q4hH2DCLF7yfCiRMxHjLkDQr9jXBgjrKWVRuVsdHj1o2yWsKAZCN_OEjlQElA3YhDxtK84uVAxdmC0ZpBaOP34GJMalRObc-RhyDI6wJ-HkNAndnUcBshheW3Fk5vNnCfltraQabjdWLbNIvRlRo5oZbbJC1XpqXvFrFmBwUDMHHBgi0Nqlz08B5cENRGPkuEvbHU5Ag11Q8G4cKAJWNITJLq1gvgoGZ_lKcuhIVV6MDbPViRCbFdhNmsKm3k0aof6K567dOKvxx8eSqfuCaiMdxfdBfQKlX5Ei8K9SQ3KUzD2Vv10JwCrxrFiQr7Fcj0KIwGMFVwrFEUfOH_1QCW3oEEomLEkwlEUBeZjxgm9gfXxt7DCN4sFh7ursCzPQv7Wuq3kezobJOU5Ut6noQt9Rw2aaDpUGHDxUsYiGiTCFTX3dEM_ttdcJgX4mFPgK4RJEHSJOLVZVgqiVzA7d0avGjPDmbinYURoaVs4o2FkO0Wpsd_RYh06KGQXjBUOdhKPpLCiF6dbrHosmsmiRB-iIddtDM11F_TxaTuhRn4lKcV9V_sMLCG4E-JGV8nndWLDyV3Xq-kacqNAT01Sss8n2W5zMMYk8eFjXdHWZM6WIU59A","packet-encoding":"xudp","tls":false,"name":"🇺🇸 AT&T VLESS-ENC"}
{"type":"ss","udp":true,"server":"203.0.113.10","port":8388,"cipher":"2022-blake3-aes-256-gcm","password":"5JLzInDHnWyLS6gWozo5l7uX/0xMsKJ7EXiFmuvG4u4=","name":"🇺🇸 AT&T SS2022"}
```

## 常用命令

请以 root 运行。

```bash
# 查看核心版本
xray version

# 预检配置
XRAY_LOCATION_ASSET=/usr/local/share/xray xray run -test -config /usr/local/etc/xray/config.json

# 查看服务状态
systemctl status xray.service --no-pager

# 手动重启服务
systemctl restart xray.service
```

# sing-box 节点安装

`sing-box-install.sh` 在同一台 VPS 上部署 AnyTLS 和 Hysteria 2。两个节点共用一个 sing-box 服务和一张自签证书，无需自有域名、Caddy 或 HAProxy。

适用于使用 APT 和 systemd 247 及以上版本的 Debian / Ubuntu，支持 x86_64 和 arm64。请以 root 运行。安装器固定使用 [sing-box v1.14.12](https://github.com/SagerNet/sing-box/releases/tag/v1.14.12)。

## 安装与使用

在 VPS 上以 root 身份运行以下命令。

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/volcano242/volcano/main/config/singbox/sing-box-install.sh)
```

本脚本用于首次部署。进入菜单后直接回车即可同时部署两个节点。检测到已部署时，选项 1 只显示提示，保留已有文件和服务运行状态。

| 选项 | 功能 |
| --- | --- |
| 1. 部署 AnyTLS 和 Hysteria 2 | 为两个节点分别生成随机密码，创建共用证书并启用开机自启。 |
| 2. 查看节点信息 | 读取当前配置和证书，重新计算指纹并输出两行 Mihomo JSON。 |
| 0. 退出 | 结束安装器。 |

### 端口与证书

| 节点名称示例 | 协议 | 监听端口 |
| --- | --- | --- |
| `DMIT-SG-Anytls` | AnyTLS | TCP 443 |
| `DMIT-SG-Hy2` | Hysteria 2 | UDP 443 |

安装器检查两个端口，发现其他程序占用时退出。部署时会尝试在已启用的 UFW 或 firewalld 中放行两个端口。云服务器安全组也需放行 **TCP 443 和 UDP 443**。

自签证书有效期为 100 年，CN、DNS SAN 和两个节点的 SNI 均为 `www.bing.com`。客户端连接 VPS 的 IP，使用 `fingerprint` 校验证书的 SHA-256 指纹，保留 `skip-cert-verify: false`。更换证书后，请重新导入两个节点。

## 出站与 DNS

两个入站均通过 `direct` 从 VPS 直连目标。收到域名时，sing-box 先解析再连接，优先 IPv4，保留 IPv6 回退。客户端直接传入 IP 时，按该 IP 连接。脚本不修改系统 DNS。

| 顺序 | DNS 上游 | 查询方式 | 超时 |
| --- | --- | --- | --- |
| 主用 | `1.1.1.1` | UDP 53 | 1 秒 |
| 备用 | `8.8.8.8` | UDP 53 | 2 秒 |

对同一条未命中缓存的查询，先向主上游发起请求。收到 `NOERROR` 即采用该响应，包括无对应记录的空应答。超时、查询失败或返回其他响应码时，再查询备用上游。A 和 AAAA 属于两条独立查询，可以同时进行。每条查询都按上述顺序选择上游。

## 安装检查

安装器检查 TCP 和 UDP 443 的监听情况，下载固定版本的官方发行包并核对 SHA-256。证书和配置通过检查后，安装器创建服务并确认开机自启及本机 TCP、UDP 监听。脚本不测试节点连通性。

启动或监听检查失败时，安装器会尝试清理本次创建的服务和安装目录。若安装前已有同名目录或服务且无法确认由本脚本部署，安装器会退出并保留原文件。

## 服务与文件

| 路径或单元 | 用途 |
| --- | --- |
| `sing-box-443.service` | 开机自启，以 systemd 动态用户运行。关闭 sing-box 日志，丢弃服务标准输出和错误输出。 |
| `/etc/systemd/system/sing-box-443.service` | systemd 单元文件。 |
| `/usr/local/lib/sing-box-443/sing-box` | 核心程序。 |
| `/usr/local/lib/sing-box-443/config.json` | 服务端配置，包含两个节点的密码。 |
| `/usr/local/lib/sing-box-443/site.crt` | 两个节点共用的自签证书。 |
| `/usr/local/lib/sing-box-443/site.key` | 证书私钥，请勿公开。 |
| `/usr/local/lib/sing-box-443/server` | 导出节点时使用的 VPS IP。 |

## 客户端和服务端配置示例

以下示例使用文档地址和演示凭据。实际使用时，请复制安装器输出的节点。

### 服务端 `config.json`

证书和私钥通过 systemd 的 `LoadCredential` 加载。配置中的相对路径以服务运行时的凭据目录为基准。

```json
{
  "log": {
    "disabled": true
  },
  "inbounds": [
    {
      "type": "anytls",
      "tag": "anytls",
      "listen": "::",
      "listen_port": 443,
      "users": [
        {
          "name": "user",
          "password": "example-anytls-password"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "www.bing.com",
        "certificate_path": "site.crt",
        "key_path": "site.key"
      }
    },
    {
      "type": "hysteria2",
      "tag": "hysteria2",
      "listen": "::",
      "listen_port": 443,
      "users": [
        {
          "name": "user",
          "password": "example-hysteria2-password"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "www.bing.com",
        "certificate_path": "site.crt",
        "key_path": "site.key"
      }
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "dns": {
    "servers": [
      {
        "type": "udp",
        "tag": "cloudflare",
        "server": "1.1.1.1",
        "server_port": 53
      },
      {
        "type": "udp",
        "tag": "google",
        "server": "8.8.8.8",
        "server_port": 53
      }
    ],
    "rules": [
      {
        "action": "evaluate",
        "server": "cloudflare",
        "timeout": "1s",
        "speculative": false
      },
      {
        "match_response": true,
        "response_rcode": "NOERROR",
        "action": "respond"
      },
      {
        "action": "route",
        "server": "google",
        "timeout": "2s",
        "speculative": false
      }
    ],
    "final": "google",
    "strategy": "prefer_ipv4"
  },
  "route": {
    "default_domain_resolver": {
      "server": "cloudflare",
      "strategy": "prefer_ipv4"
    },
    "rules": [
      {
        "action": "resolve",
        "strategy": "prefer_ipv4"
      }
    ],
    "final": "direct"
  }
}
```

### 客户端 Mihomo / Sub-Store

复制菜单第 2 项输出的两行 JSON 到 Sub-Store，每行一个节点，无外层数组。导入后请确认两个节点均保留 `fingerprint` 和 `skip-cert-verify`。

```jsonl
{"name":"DMIT-SG-Anytls","type":"anytls","server":"203.0.113.10","port":443,"password":"example-anytls-password","sni":"www.bing.com","fingerprint":"d42549e68e986ebffbe9e28f30bc529220570437e5ad33d4af05f74333526af0","skip-cert-verify":false,"udp":true}
{"name":"DMIT-SG-Hy2","type":"hysteria2","server":"203.0.113.10","port":443,"password":"example-hysteria2-password","sni":"www.bing.com","fingerprint":"d42549e68e986ebffbe9e28f30bc529220570437e5ad33d4af05f74333526af0","skip-cert-verify":false,"udp":true}
```

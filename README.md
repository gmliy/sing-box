# sing-box 全协议高性能一键部署套件 (Ubuntu / Debian x86_64)

基于官方 [SagerNet/sing-box](https://github.com/SagerNet/sing-box)（`>= 1.14`）打造的生产级全协议一键部署与订阅管理系统。**不占用 80 / 443 端口**（可与本机 Nginx / Docker / 现有网站完美零冲突共存），内置 Linux 内核网络栈深度调优、**服务器地理位置自动中文命名**、**IPv4 + IPv6 双栈自动竞速择优**以及**全套国内外视频 / 网页 / AI / 流媒体精准分流规则**。

---

## ✨ 核心特性

- **主力协议全家桶**：同时部署 `VLESS-Reality (XTLS-Vision)` + `Hysteria2` + `AnyTLS (连接池复用)` + `TUIC v5 (0-RTT)` + 可选 `Telegram SOCKS5`。
- **交互式零门槛证书申请**：支持 **Cloudflare DNS API 自动申请与续期**（推荐，无需 80/443 端口）、**HTTP 80 端口自动申请**（兼容 Nginx 共存或空闲 80 端口，支持阿里云/腾讯云/Namecheap 等任意域名商）、**复用/指定本机已有证书**，或**免证书仅运行 Reality**。
- **自动中文地区命名 & 双栈切网防卡顿**：自动识别服务器所在国家与城市生成中文节点名（如 `澳大利亚-悉尼-VLESS-Reality`）；若服务器存在 IPv6，自动生成 `-IPv6` 节点并隔离至独立 `ipv6` / `IPv6` 分组（不进入默认自动测速组，避免 5G 与纯 IPv4 Wi-Fi 切换卡顿）；通用 Base64 订阅默认仅导出 IPv4 主力节点，可用 `dcx ipv6 on/off` 一键开关。
- **速度快、不卡顿、SSH 不掉线、协议分工明确**：
  - 自动配置内核 `BBR` + 多队列硬件网卡 `fq` 调度 + `tcp_base_mss=1300`（防止晚高峰丢包误砍包长）+ `8 MiB` QUIC 缓冲；
  - 客户端所有 TCP 出站默认启用 `30s / 15s` 短周期 TCP Keepalive 穿透运营商 NAT，并新增独立 `ssh` / `SSH` 策略组（固定 IPv4 `VLESS-Reality` 节点，匹配 TCP 22 及可选 `SBX_SSH_PORTS`），彻底消灭 SSH 假死与掉线；
  - 自动测速组 `auto-tcp` / `auto` / `auto-udp` 采用 `5m` 间隔、`150ms` 容差且**不断存量连接（`interrupt_exist_connections: false`）**；日常网页与 AI 走 `auto-tcp`，流媒体（`media` / `Media`）优先走 `auto-udp`（Hysteria2 / TUIC）；
  - 默认拦截国外网站 QUIC（`UDP 443`），强制网页与 Cloudflare 无感回退 HTTP/2 并触发 `Vision` 零拷贝加速。
- **开箱即用三端 HTTPS 订阅服务**：内置轻量双栈只读 HTTPS 订阅服务，一键导入 `sing-box`、`Clash / Mihomo`、`Shadowrocket / v2rayN`。

---

## 🚀 一键拉取并自动安装（最简方式）

在全新或已有网站的 **Ubuntu / Debian (`x86_64`)** 服务器上，以 `root`（或具备 `sudo` 权限的用户）直接运行以下**一行命令**：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/gmliy/sing-box/main/bootstrap.sh)
```

> 也可以手动克隆仓库安装：
> ```bash
> git clone https://github.com/gmliy/sing-box.git /root/sing-box && cd /root/sing-box && sudo bash install.sh
> ```

### 交互式安装仅需 3 步（全程中文提示）
1. **输入域名**：脚本会自动显示本机公网 IPv4 / IPv6，输入您已解析到本机的域名（若用 Cloudflare 请关闭橙色小黄云，仅保留**灰色云朵 DNS Only**），脚本会实时校验 DNS 解析。
2. **选择域名证书申请方式**：
   - `[1]` **Cloudflare DNS API 自动申请与续期（推荐）**：粘贴 Cloudflare API Token（需该域名的 `Zone -> DNS -> Edit` 权限），全程无需开放 80/443 端口，到期自动无感热续期；
   - `[2]` **HTTP 80 端口自动申请**：适合阿里云、腾讯云、Namecheap 等任意域名商（自动识别本机空闲 80 端口或复用现有 Nginx 零停机验证）；
   - `[3]` **指定本机已有证书路径**；
   - `[4]` **跳过证书**（仅运行免证书的 `VLESS-Reality`）。
3. **完成自动打印**：安装完成后，终端会**自动打印出所有订阅链接、单节点连接以及本地配置文件导入目录**！

### 云服务器防火墙 / 安全组放行端口（IPv4 + IPv6）
请在 AWS / 阿里云 / 腾讯云 / 搬瓦工等控制台安全组放行以下端口（均避开了 80/443）：

| 端口 | 协议 | 用途 |
| :--- | :---: | :--- |
| `8443` | `TCP` + `UDP` | `TCP` 为 VLESS-Reality，`UDP` 为 Hysteria2 |
| `8446` | `TCP` | 只读 HTTPS 订阅拉取服务 |
| `8447` | `TCP` | AnyTLS 协议入站 |
| `8448` | `UDP` | TUIC v5 协议入站 |
| `8445` | `TCP` | *(可选)* Telegram 明文 SOCKS5（若开启建议限制源 IP） |

---

## 📋 一键查看所有订阅信息、节点链接与配置导入目录

安装完成后，系统已自动注册全局快捷命令 **`dcx`**（位于 `/usr/local/bin/dcx`）。**无需 `cd` 进入任何目录**，SSH 登录服务器后在任意位置直接输入：

### 1. 一键查看所有订阅链接、节点链接与导入目录
```bash
dcx
```
*(等价于执行 `bash /root/sing-box/clients.sh show`)*

### 2. 一键查看订阅信息并在终端打印扫码二维码
```bash
dcx qr
```
*(等价于执行 `bash /root/sing-box/clients.sh show --qr`，手机小火箭 / v2rayN 等可直接对着屏幕扫码)*

执行后会清晰输出以下四部分完整内容：
1. **【一键导入订阅链接】**：
   - **sing-box 专属订阅**：`https://<你的域名>:8446/sub/<32位私密Token>/singbox`
   - **Clash / Mihomo 专属订阅**：`https://<你的域名>:8446/sub/<32位私密Token>/clash`
   - **通用节点订阅 (Base64)**：`https://<你的域名>:8446/sub/<32位私密Token>`
   - **Shadowrocket 远程分流规则**：`https://<你的域名>:8446/sub/<32位私密Token>/shadowrocket.conf`
2. **【单节点直连分享链接】**：包含全部 `vless://`、`hysteria2://`、`anytls://`、`tuic://`（及双栈 `-IPv6` 节点）URI，可直接复制导入任意客户端。
3. **【Telegram SOCKS5 链接】**：若安装时开启了 SOCKS5，直接展示 `https://t.me/socks?...` 一键直达链接。
4. **【服务器本地订阅与配置文件导入目录】**（支持通过 SFTP/SCP 下载到本地离线导入客户端）：

```text
/root/sing-box-clients/default/          # 默认用户的完整客户端配置与订阅目录 (多用户则为 /root/sing-box-clients/<用户名>/)
  ├─ subscription.txt                    # 4 种 HTTPS 订阅链接文本汇总
  ├─ links.txt                           # 所有单节点直连分享链接 (每行一条 URI)
  ├─ singbox.json                        # sing-box (>=1.14) 完整客户端配置文件 (可直接离线导入图形客户端或裸核运行)
  ├─ clash.yaml                          # Mihomo (Clash Meta) 完整配置文件 (可直接离线导入 Clash Verge Rev / Mihomo Party / FlClash)
  ├─ shadowrocket.conf                   # Shadowrocket 分流与去广告规则配置文件
  └─ telegram-socks5.txt                 # Telegram SOCKS5 代理链接 (开启 SOCKS5 时生成)

/var/lib/sing-box-sub/<32位Token>/       # HTTPS 订阅服务端静态只读分发目录
/etc/sing-box/deploy.env                 # 部署参数持久化文件 (修改后运行 dcx regen 即可生效)
/etc/sing-box/config.json                # 服务端 sing-box 实际运行配置
```

---

## 📱 各平台客户端导入方式

- **iOS / Android / macOS / Windows `sing-box` 官方客户端（要求 `>= 1.14.0`）**：
  打开客户端 -> `Profiles (配置)` -> `New Profile` -> 类型选 `Remote (远程)` -> 粘贴 **`sing-box 专属订阅链接` (`/singbox`)** 保存并启用即可（已内置国内外视频/网页直连、AI/流媒体分组、乐观 DNS 缓存与本地 `127.0.0.1:7890` 混合代理端口）。
- **Clash Verge Rev / Mihomo Party / FlClash / Stash（Mihomo 内核）**：
  复制 **`Clash / Mihomo 专属订阅链接` (`/clash`)** -> 在客户端“订阅”栏新建远程订阅导入即可。
- **iOS Shadowrocket（小火箭）**：
  1. 首页右上角 `+` -> 类型选 `Subscribe` -> URL 粘贴 **`通用节点订阅`**（或直接用 `dcx qr` 扫码）；
  2. 底部切到 `配置` -> 右上角 `+` -> 粘贴 **`Shadowrocket 分流规则远程配置` (`/shadowrocket.conf`)** -> 点击该配置选“使用配置”，即可获得完整的国内视频/网页直连与去广告分流。

---

## 🛠️ 常用运维与多用户管理命令

所有操作均可在**服务器任意目录下**直接通过全局命令 `dcx`（或 `/root/sing-box/` 下对应脚本）完成：

```bash
dcx                     # 一键查看所有活跃用户的订阅链接、节点链接与配置目录 (无需进入目录)
dcx qr                  # 查看订阅信息并打印终端二维码
dcx socks off           # 一键关闭 SOCKS5 代理端口并立即生效
dcx socks on            # 一键开启 SOCKS5 代理端口并自动打印 Telegram 链接
dcx socks               # 查看当前 SOCKS5 开启/关闭状态
dcx ipv6 on             # 一键开启通用 Base64 订阅附带 -IPv6 节点（小火箭等客户端）
dcx ipv6 off            # 一键关闭通用 Base64 订阅附带 -IPv6 节点（默认仅导出 IPv4）
dcx ipv6                # 查看当前通用订阅 IPv6 节点导出状态
dcx add alice           # 新增一个独立用户 alice (生成独立密码/UUID/专属订阅Token，支持多设备隔离)
dcx show alice --qr     # 单独查看用户 alice 的订阅与二维码
dcx list                # 列出所有用户状态
dcx revoke alice        # 吊销用户 alice (立即踢出连接并作废其订阅链接)
dcx delete alice        # 永久删除用户 alice
dcx regen               # 修改 /etc/sing-box/deploy.env 后重新渲染服务端与全量订阅配置
dcx status              # 查看服务运行状态、监听端口与证书有效期
dcx health              # 运行全量健康自检并生成 TEST_REPORT.md
dcx check               # 校验客户端与服务端配置合法性
dcx update              # 检查并安全升级官方最新稳定版 sing-box (失败自动回滚)
dcx uninstall           # 自动备份并安全卸载清理 sing-box 服务
```

### 已有服务器拉取仓库最新脚本与订阅配置
如果另一台服务器之前已经安装过本套件，只需运行以下一行命令即可无损拉取最新脚本、更新 `dcx` 命令并重新生成全部客户端订阅（**不会改动原有证书、端口、UUID 或订阅 Token**）：

```bash
cd /root/sing-box && git pull --ff-only && sudo install -m 755 templates/dcx.sh /usr/local/bin/dcx && sudo dcx regen
```
*(执行完后，客户端手动刷新一次订阅即可生效；如需同时升级 `sing-box` 内核版本，再执行 `dcx update`。)*

### 无人值守（非交互）一键安装示例
若在自动化脚本中部署，可直接通过环境变量传入域名与 Cloudflare Token 并加上 `--non-interactive`：

```bash
CF_API_TOKEN="你的Cloudflare_DNS_Token" SBX_DOMAIN="a.example.com" \
  bash <(curl -fsSL https://raw.githubusercontent.com/gmliy/sing-box/main/bootstrap.sh) --non-interactive
```

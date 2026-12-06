# LenFirstWeb (`lenbotai.com`) → GCP 永久免費 `e2-micro` 完整搬移指南

> **資料安全確認**：本次分析與準備作業**完全未刪除、未修改**任何舊 Mac 本機的資料庫、圖片、`.env` 或執行中的服務（`lenbot-mysql`、`portal-main`、`cloudflared-tunnel` 均保持原狀）。

---

## 0. 專案架構分析與關鍵發現（搬移前必看）

實際檢查整個 workspace (`HandsomeGod0516/LenFirstWeb`) 後，有 **5 個非常關鍵的架構細節**（若照一般純靜態 Vue SPA 方式搬移會踩雷，以下皆已在 `gcp/` 設定檔中妥善解決）：

| 項目 | 實際現況 | 已在 GCP 配置中處理的方式 |
|---|---|---|
| **網站架構** | **不是純靜態 Vue**！`portal-main` 是 **Nuxt 3 SSR + Nitro API 伺服器**（約 40 支 API 連 MySQL），編譯時透過 `import.meta.glob('../../*/App.vue')` 把 `portal`、`dudu`、`fitness`、`wishlist`、`gather` 5 個 Vue 子專案嵌入打包 | `gcp/docker-compose.yml` 納入 `portal-main` (`node:24-slim`) 容器，並由 `nginx:alpine` 直接服務 `/_nuxt/` 靜態資產 + 反向代理 SSR/API |
| **原生套件 (`sharp`) & CPU 架構** | 舊 Mac 是 `linux/arm64`（Apple Silicon）；GCP `e2-micro` 是 **`linux/amd64` (x86_64)**，且 `portal-main` 使用原生 C++ 套件 `sharp` | 1. 移除 `platform: linux/arm64`<br>2. GitHub Actions (`ubuntu-latest` x86_64 glibc) 編譯 `.output`<br>3. GCP 執行容器採用 `node:24-slim`（Debian glibc，與 `ubuntu-latest` ABI 完全相容，避免 Alpine musl 導致 `sharp` 崩潰） |
| **子專案依賴 (`gather`)** | `gather/package.json` 有獨立 `dependencies`（`phaser`、`socket.io-client`、`livekit-client`） | `.github/workflows/deploy-gcp.yml` 自動偵測並安裝有 `dependencies` 的子專案套件後才執行 `nuxt build` |
| **除了 MySQL 之外的實體資料** | `portal-main/data/uploads/` 內有 **13 個 `.webp` 圖片檔（444 KB）**（聊天附圖 + Gather 頭像與家具） | `export-from-mac.sh` / `import-to-gcp.sh` 會連同 `uploads.tar.gz` 一起打包搬移並掛載到 `/app/data/uploads` |
| **1GB RAM 限制項目** | `portal` AI 聊天依賴本機 **Ollama (`gemma4:31b`)**；`gather-ws` / `livekit` 目前為停止狀態 | 1GB RAM 無法跑 Ollama，建議先停用 AI 聊天，或用 Cloudflare Tunnel 把 `OLLAMA_BASE_URL` 連回家裡 Mac 的 `11434`（其他功能：登入、健身紀錄、願望清單、管理後台皆 100% 正常運作） |

### 現有資料量盤點（`lenbot_db` 總計 ~1.0 MB）
- `workout_log_sets`：2,392 筆（0.41 MB）
- `workout_logs`：98 筆（0.05 MB）
- `workout_menu_exercises`：37 筆、`workout_menus`：6 筆
- `chat_messages`：13 筆、`chat_threads`：5 筆
- `users`：3 筆、`roles`：2 筆、`projects`：4 筆、`user_projects`：9 筆
- `gather_*`：10 筆、`wishlist_items`：1 筆
- `portal-main/data/uploads/`：13 個 `.webp` 圖片檔（444 KB）

### GCP `e2-micro` (1GB RAM + 2GB Swap) 記憶體預算
| 容器 / 元件 | `mem_limit` | 預估常駐 RSS | 說明 |
|---|---:|---:|---|
| Linux OS + Docker | - | ~180 MB | Ubuntu 24.04 LTS minimal |
| `mysql:8.0` (`my.cnf` 調校) | 384 MB | ~170 MB | 關 `performance_schema`、關 `binlog`、`innodb_buffer_pool_size=96M` |
| `portal-main` (`node:24-slim`) | 300 MB | ~85 MB | `NODE_OPTIONS=--max-old-space-size=256`（Mac 實測僅 79MB） |
| `adminer` | 96 MB | ~25 MB | 僅綁 `127.0.0.1:8080` |
| `nginx:alpine` | 64 MB | ~15 MB | 反向代理 + `/_nuxt/` 靜態快取 + HTTPS |
| `certbot` | profile | 0 MB | 隨選執行，平常不常駐 |
| **合計** | **844 MB** | **~475 MB** | **尚餘 >500 MB 實體 RAM + 2GB Swap 緩衝** |

---

## 1. GCP 免費機開立防呆清單（確保 $0 費用）

前往 [GCP Console → Compute Engine → VM instances → Create Instance](https://console.cloud.google.com/compute/instancesAdd)，**逐項核對**：

- [ ] **Region（區域）**：只能選美國三個永久免費區之一（⚠️ **千萬不要選 `asia-east1` 台灣，會收費！**）
  - ✅ **推薦：`us-west1` (Oregon)**（台灣連過去延遲最低，約 130-150ms）
  - 或 `us-central1` (Iowa) / `us-east1` (South Carolina)
- [ ] **Machine configuration（機器設定）**：
  - Series：`E2`
  - Machine type：**`e2-micro`**（2 vCPU shared, 1 GB memory）
  - Confirm Provisioning model：`Standard`（不要選 Spot）
- [ ] **Boot disk（開機磁碟）— 最常踩雷！**：
  - 點 **Change**：
  - Operating system：`Ubuntu` → Version：**`Ubuntu 24.04 LTS`**（x86/64，**不要選 Ubuntu Pro**）
  - Boot disk type：**務必改成 `Standard persistent disk`（標準永久磁碟）**（預設是 `Balanced persistent disk`，Balanced 會收費！）
  - Size：**`30` GB**（免費上限 30 GB）
- [ ] **Data protection（資料保護 / 備份快照）**：
  - 選擇 **`No backups`**（關閉預設排程備份與快照，快照會按 GB 計費）
- [ ] **Firewall（防火牆）**：
  - ✅ 勾選 **Allow HTTP traffic** (TCP 80)
  - ✅ 勾選 **Allow HTTPS traffic** (TCP 443)
  - ❌ **不要**開 3306、8080、3000 對外規則！
- [ ] **Advanced options → Networking（網路設定）— 必改！**：
  - 點開 **Network interfaces → default**：
  - **Network Service Tier**：從預設的 `Premium` 改成 **`Standard`**（標準層級）
  - External IPv4 address：保持 `Ephemeral` 或 `Reserve static` 擇一（⚠️ **注意**：不可保留「未掛載到 VM」的靜態 IP，閒置靜態 IP 會計費；且搭配下方 Cloudflare 代理，可大幅壓低 GCP 每月 1GB 北美免費出站額度的消耗）
- [ ] **Observability（監控代理）**：
  - ❌ 取消勾選 **Install Ops Agent**（會額外佔 RAM 且可能產生 Cloud Logging 費用）
- [ ] **帳單安全防呆（強烈建議）**：
  - 到 **Billing → Budgets & alerts** 建立一個 **$1 USD** 的預算警報，只要產生任何 $0.01 異常費用立刻寄信通知。

建立完成後，記下 VM 的 **External IP**（例如 `34.x.x.x`）。

---

## 2. 主機初始化與防當機設定

在建立好的 GCP VM 上（透過網頁 SSH 或本機終端機 SSH 連入）執行初始化腳本：

### 步驟 2.1：從本機 Mac 把 `gcp/` 同步到新 GCP VM
先在本機 Mac 執行（把 `<gcp-user>@<gcp-ip>` 換成你的帳號與 IP）：
```bash
cd /Users/len/Desktop/LenFirstWeb
ssh <gcp-user>@<gcp-ip> "sudo mkdir -p /opt/lenbot && sudo chown -R \$USER:\$USER /opt/lenbot"
rsync -avz --exclude 'migration-bundle' --exclude '.env' gcp/ <gcp-user>@<gcp-ip>:/opt/lenbot/
```

### 步驟 2.2：在 GCP VM 執行一鍵初始化腳本
```bash
ssh <gcp-user>@<gcp-ip>
cd /opt/lenbot
chmod +x scripts/*.sh
sudo ./scripts/01-init-vm.sh
```
這個腳本會自動完成：
1. 建立並持久化 **2GB `/swapfile`**（寫入 `/etc/fstab`，設 `vm.swappiness=20`、`vm.vfs_cache_pressure=50`）
2. 安裝 **Docker Engine + Docker Compose v2 + Git + rsync + htop + apache2-utils (`htpasswd`)**
3. 設定 Docker log 上限（每個容器最多 3 × 10MB，絕不塞滿 30GB 硬碟）
4. 建立 `/opt/lenbot/` 完整目錄結構並把使用者加入 `docker` 群組

> ⚠️ 執行完 `01-init-vm.sh` 後請 **`exit` 登出再重新 SSH 登入**，讓 `docker` 群組生效。

---

## 3. 設定 `.env` 並啟動 Docker Compose

重新 SSH 進 GCP VM 後：
```bash
cd /opt/lenbot
cp .env.gcp.example .env
chmod 600 .env
nano .env
```
至少確認填入：
- `MYSQL_ROOT_PASSWORD`：強密碼（建議與舊 Mac 相同或新產生）
- `SESSION_SECRET`：建議沿用舊 Mac `.env` 裡的 `SESSION_SECRET`（原本登入中的 cookie 甚至能無縫延續），或用 `openssl rand -hex 32` 產生
- `PUBLIC_URL=https://lenbotai.com`
- （選用）`SMTP_*` 寄信設定

啟動資料庫、Adminer 與 Nginx：
```bash
cd /opt/lenbot
docker compose up -d mysql adminer nginx
docker compose ps
free -h
```
> 此時 `portal-main` 還沒放 `.output`，等步驟 4 匯入資料、步驟 6 跑完第一次 GitHub Actions 部署後就會自動起來。

---

## 4. 現有 MySQL 資料與圖片資產搬移（零刪除、含校驗）

### 方法一：使用已寫好的自動化腳本（推薦）

1. **在舊 Mac 執行匯出**（唯讀熱備份，絕不影響舊機運作）：
```bash
cd /Users/len/Desktop/LenFirstWeb
./gcp/scripts/export-from-mac.sh
```
匯出完成會產生在 `gcp/migration-bundle/<timestamp>/`（已加入 `.gitignore`，不會進 Git）：
- `lenbot_db.sql.gz`（含 `--single-transaction --routines --triggers --events --hex-blob --set-gtid-purged=OFF`）
- `uploads.tar.gz`（`portal-main/data/uploads/` 全部 13 個 `.webp` 圖片）
- `SHA256SUMS.txt`

2. **傳送到 GCP VM**（也可以在步驟 1 直接帶參數 `./gcp/scripts/export-from-mac.sh <gcp-user>@<gcp-ip>` 一步完成）：
```bash
scp -r gcp/migration-bundle/latest/ <gcp-user>@<gcp-ip>:/opt/lenbot/migration-bundle/initial/
```

3. **在 GCP VM 執行匯入與筆數驗證**：
```bash
ssh <gcp-user>@<gcp-ip>
cd /opt/lenbot
./scripts/import-to-gcp.sh /opt/lenbot/migration-bundle/initial
```
腳本會自動驗證 SHA256 → 匯入 MySQL → 解壓圖片到 `/opt/lenbot/app/data/uploads/` → 印出所有 16 張表的資料筆數供對帳！

4. **啟用 GCP 每日自動備份**（保留 14 天）：
```bash
(crontab -l 2>/dev/null; echo "0 4 * * * /opt/lenbot/scripts/backup-gcp.sh >> /opt/lenbot/backups/backup.log 2>&1") | crontab -
```

### 方法二：純手動指令對照（參考用）
```bash
# 舊 Mac 匯出
docker exec lenbot-mysql sh -c 'exec mysqldump --single-transaction --routines --triggers --hex-blob --set-gtid-purged=OFF --default-character-set=utf8mb4 -uroot -p"$MYSQL_ROOT_PASSWORD" lenbot_db' | gzip -9 > lenbot_db.sql.gz

# 傳到 GCP
scp lenbot_db.sql.gz <gcp-user>@<gcp-ip>:/opt/lenbot/backups/

# GCP 匯入
gunzip -c /opt/lenbot/backups/lenbot_db.sql.gz | docker exec -i lenbot-mysql sh -c 'exec mysql --default-character-set=utf8mb4 -uroot -p"$MYSQL_ROOT_PASSWORD" lenbot_db'
```

---

## 5. 資料庫安全管理方案（3306 與 Adminer 皆不裸奔）

目前 `gcp/docker-compose.yml` 已強制把 MySQL (`3306`) 與 Adminer (`8080`) **只綁定在 `127.0.0.1`**，公網掃描完全看不到這兩個 Port。請依情境選用：

### 方案 A：SSH Tunnel 連線（⭐ 強烈推薦，公網零暴露面）

在你的 Mac 終端機開一條加密通道（可把下面加進 Mac 的 `~/.ssh/config`）：
```sshconfig
Host lenbot-gcp
    HostName <你的GCP靜態IP>
    User <你的GCP使用者名稱>
    IdentityFile ~/.ssh/id_ed25519
    ServerAliveInterval 60
```

- **用瀏覽器開 Adminer（管理 DB 最省事）**：
  ```bash
  ssh -N -L 8080:127.0.0.1:8080 lenbot-gcp
  ```
  打開本機瀏覽器連 `http://127.0.0.1:8080`：
  - System：`MySQL`｜Server：`mysql`｜Username：`root`｜Password：`.env` 密碼｜Database：`lenbot_db`

- **用本機 DBeaver / TablePlus 連 MySQL**：
  ```bash
  ssh -N -L 3307:127.0.0.1:3306 lenbot-gcp
  ```
  （本機用 `3307` 避免跟 Mac 舊容器 `3306` 撞 port）
  DBeaver / TablePlus 連線設定：Host `127.0.0.1`、Port `3307`、User `root`、Database `lenbot_db`。

### 方案 B：透過 Nginx Basic Auth 密碼保護 Adminer（選用，手機/無 SSH 環境可用）

在完成步驟 6 的 HTTPS 憑證後，在 GCP VM 執行：
```bash
cd /opt/lenbot
./scripts/03-setup-adminer-auth.sh dbadmin
```
輸入要設定的 Basic Auth 密碼後，即可由瀏覽器開啟 **`https://lenbotai.com/db-admin/`**（雙層保護：Nginx Basic Auth + MySQL 帳密，且全程走 HTTPS 加密）。
平常用完想徹底關掉入口：
```bash
./scripts/03-setup-adminer-auth.sh --disable
```

---

## 6. Vue / Nuxt 網站 Git 部署與自訂網域 SSL (`lenbotai.com`)

### 6.1 設定 GitHub Actions 自動編譯部署（絕不在 `e2-micro` 上跑 `npm run build`）

流程檔已建立於 [`.github/workflows/deploy-gcp.yml`](../.github/workflows/deploy-gcp.yml)。

1. **在 Mac 或 GCP 產生一把專用部署 SSH Key**（無 passphrase，專給 GitHub Actions 用）：
   ```bash
   ssh-keygen -t ed25519 -C "github-actions-lenbot" -f ~/.ssh/lenbot_gcp_deploy -N ""
   ```
   把公鑰 `~/.ssh/lenbot_gcp_deploy.pub` 的內容貼到 GCP VM 的 `~/.ssh/authorized_keys`（或 GCP Console VM 編輯頁 → SSH Keys）。

2. **到 GitHub Repo (`HandsomeGod0516/LenFirstWeb`) → Settings → Secrets and variables → Actions 新增 Secrets**：
   | Secret 名稱 | 填入內容 |
   |---|---|
   | `GCP_HOST` | GCP VM 的外部 IP |
   | `GCP_USER` | GCP VM 的 SSH 使用者名稱 |
   | `GCP_SSH_KEY` | `~/.ssh/lenbot_gcp_deploy` 的完整私鑰內容 |
   | `SUBMODULES_PAT` | （若任一 `lenbot-*` 子專案為 **Private** repo 則必填）GitHub Fine-grained PAT，授權所有 `lenbot-*` repo 的 `Contents: Read-only` |

3. **確認本地子專案狀態後 Push 觸發部署**：
   > ⚠️ **提醒**：目前檢查到本機有以下未推送狀態（我沒有擅自幫你改動或還原）：
   > - `fitness/` 有 4 個檔案有尚未 commit 的修改（`LogTab.vue`, `MenuBuilderModal.vue`, `StatsTab.vue`, `shared.css`）
   > - `portal/`、`dudu/`、`wishlist/` 目前在分支 `fix/ios-input-zoom`
   > - `LenFirstWeb` 根目錄有 submodule 指標變更
   >
   > 決定好要上線的版本後，commit 並 `git push origin main`（或到 GitHub → Actions → **Deploy LenFirstWeb to GCP e2-micro** → 點 **Run workflow**），約 2 分鐘即完成雲端編譯、上傳 `.output`、重啟 `portal-main` 並通過健康檢查！

### 6.2 自訂網域 DNS (`lenbotai.com`) 與免費 HTTPS (SSL) 憑證

因為 `lenbotai.com` 目前已經掛在 Cloudflare（走舊 Mac 的 Cloudflare Tunnel）：

1. **切 DNS 到 GCP VM**（到 Cloudflare Dashboard → `lenbotai.com` → DNS → Records）：
   - 記下原本 Cloudflare Tunnel 的 CNAME 目標（萬一想回退可還原）
   - 刪除/修改 `lenbotai.com` 與 `www` 的舊 Tunnel CNAME，改成兩筆 **`A` 紀錄**：
     - `A` | `@` (`lenbotai.com`) | `<你的 GCP 外部 IP>` | **先選 DNS only（灰雲）**
     - `A` | `www` (`www.lenbotai.com`) | `<你的 GCP 外部 IP>` | **先選 DNS only（灰雲）**
   - 等 1–3 分鐘，確認 `dig +short lenbotai.com` 已回傳你的 GCP IP。

2. **在 GCP VM 一鍵申請免費 Let's Encrypt SSL 憑證 + 自動續約**：
   ```bash
   ssh lenbot-gcp
   cd /opt/lenbot
   ./scripts/02-setup-ssl.sh <你的Email>
   ```
   腳本會自動完成：
   - 透過 HTTP-01 webroot 向 Let's Encrypt 簽發 `lenbotai.com` + `www.lenbotai.com` 的 4096-bit SSL 憑證
   - 切換 Nginx 到 `lenbotai.https.conf`（強制 HTTP → HTTPS 301、開啟 HTTP/2、HSTS、Gzip）
   - 建立每日凌晨 3:15 的 `certbot renew` 自動續約 cronjob

3. **切回 Cloudflare 橘雲（強烈建議！可幫你省下 GCP 免費出站流量）**：
   - 確認 `curl -I https://lenbotai.com` 回傳正常後：
   - Cloudflare → **SSL/TLS → Overview** → 設為 **`Full (strict)`**
   - Cloudflare → **SSL/TLS → Edge Certificates** → 開啟 **Always Use HTTPS**
   - Cloudflare → **DNS** → 把 `@` 與 `www` 兩筆 `A` 紀錄的雲朵切回 **Proxied（橘雲）**
   - 這樣靜態 JS/CSS (`/_nuxt/*`) 會被 Cloudflare 邊緣快取，大幅減少 GCP 的出站流量，確保穩穩落在免費額度內！

4. **驗收與下線舊 Mac（可選）**：
   - 開瀏覽器測試 `https://lenbotai.com`：登入、健身紀錄（確認 2,392 筆訓練組都在）、願望清單、頭像/上傳圖片正常顯示。
   - 全部確認沒問題後，才需要把舊 Mac 上的 `pm2 stop cloudflared-tunnel` 停掉（舊 Mac 資料可繼續留作冷備份）。

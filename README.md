<div dir="rtl">

# vpnmall-node

نود **SSH** و **OpenVPN** برای پنل VPN Mall. روی سرور VPN شما داخل یک کانتینر Docker اجرا می‌شود؛ کاربران را از طریق پنل می‌سازد، محدود می‌کند و مصرفشان را می‌شمارد.

</div>

---

<div dir="rtl">

## معرفی و امکانات کلیدی

**پروتکل‌ها**

- **SSH تونلی:** سرویس sshd مخصوص مشتری‌ها (بدون شل و ترمینال، فقط تونل/پورت‌فوروارد) و ورود با نام کاربری و رمز عبور.
- **UDP روی SSH (udpgw):** برای تماس تصویری و برنامه‌های UDP‌محور؛ روی `127.0.0.1` اجرا می‌شود و در مصرف کاربر حساب نمی‌شود.
- **OpenVPN روی UDP و TCP:** هر کدام روی پورت جداگانه و قابل خاموش‌شدن؛ ورود با نام کاربری و رمز، رمزنگاری مدرن (AES-256-GCM / AES-128-GCM / ChaCha20) و `tls-crypt`.
- **گروه‌ها:** هر اشتراک عضو یکی از گروه‌های `ssh`، `openvpn` یا `ssh+openvpn` است.

**محدودیت‌های هر کاربر** (روی خود نود اجرا می‌شود و با قطع ارتباط پنل هم کار می‌کند؛ حلقهٔ کنترل هر ۱۰ ثانیه)

- **انقضا:** تاریخ پایان (UTC) یا تعداد روز از همین لحظه.
- **سقف حجم:** بر حسب گیگابایت؛ مصرف SSH و OpenVPN با هم جمع می‌شود.
- **تعداد دستگاه هم‌زمان:** هر دستگاه یک IP کلاینت است و اتصال‌های اضافه قطع می‌شوند (`0` = نامحدود).
- با رسیدن به سقف زمان یا حجم، کاربر خودکار قفل می‌شود و با افزایش محدودیت دوباره باز می‌شود.

**اتصال با پنل**

- پنل از طریق **API روی HTTPS** با کلید `X-API-Key` کاربران را می‌سازد، تغییر می‌دهد، حذف می‌کند و مصرف و لیست آنلاین‌ها را می‌خواند؛ فایل‌های اتصال هر مشتری (SSH و پروفایل OpenVPN) هم از همین نود گرفته می‌شود.
- گواهی TLS نود خودامضاست و پنل آن را با **اثر انگشت (fingerprint)** تشخیص می‌دهد.
- بسته گواهی OpenVPN را پنل می‌فرستد؛ یا خودتان با `vpnmall-node pki` مدیریتش کنید.

**امنیت و جداسازی**

- **محافظ خروجی (egress guard):** اتصال‌های جدیدی که مشتری از سرور می‌زند به خودِ سرور (`127.0.0.0/8`)، شبکه‌های خصوصی، لینک‌لوکال و متادیتای ابری رد می‌شود. این قانون روی هر دو پروتکل اعمال می‌شود. DNS سرور مجاز می‌ماند و در `config.json` می‌توان شبکه‌های استثنا را در `egress.allow` گذاشت.
- **جلوگیری از نشت IPv6 در OpenVPN:** حالت پیش‌فرض `auto` است و در صورت فعال‌بودن IPv6 روی سرور، ترافیک IPv6 مشتری مسدود می‌شود (`openvpn.ipv6` در `config.json`: `auto` / `block` / `off`).
- **لیست IP مجاز برای API:** فقط پنل (و در صورت استفاده از تونل، آدرس رله) می‌تواند API را صدا بزند.
- **پشتیبانی از تونل و رله:** آدرس‌های رله/تونل (`TRUSTED_TUNNEL_IPS`) هرگز محدود نمی‌شوند؛ محدودیت نرخ اتصال SSH پیش‌فرض خاموش است و در صورت نیاز با `ssh-ratelimit` روشن می‌شود.
- **دامنهٔ جدا برای هر پروتکل:** می‌توان برای SSH و OpenVPN دامنه یا IP متفاوتی به مشتری نشان داد.

</div>

---

<div dir="rtl">

## پیش‌نیازها و پورت‌های پیش‌فرض

- سرور **Ubuntu** یا **Debian**
- دسترسی **root** (یا `sudo`)
- Docker و پلاگین compose؛ با `VPNMALL_INSTALL_DOCKER=1` در صورت نبودن، خودکار نصب می‌شود.
- فایروال سرور و فایروال شرکت میزبان باید پورت‌ها را باز کنند. نصب‌کننده فقط به فایروال **فعال** ufw/firewalld قانون **اضافه** می‌کند و چیزی را حذف یا روشن نمی‌کند.

| سرویس | پورت پیش‌فرض | پروتکل |
|---|---|---|
| API (اتصال پنل) | `8443` | TCP |
| SSH مشتری‌ها | `2222` | TCP |
| udpgw (فقط داخل سرور) | `7300` روی `127.0.0.1` | TCP |
| OpenVPN | `1194` | UDP |
| OpenVPN | `1194` | TCP |

> SSH مشتری‌ها یک sshd جدا روی `2222` است و به SSH مدیریتی خودِ سرور روی پورت `22` دست نمی‌زند.

</div>

---

<div dir="rtl">

## نصب یک‌خطی و گزینه‌های نصب

این یک خط را روی سرور اجرا کنید. هیچ سؤالی نمی‌پرسد و کانتینر را روی همان سرور می‌سازد:

</div>

<div dir="ltr">

```bash
curl -fsSL https://raw.githubusercontent.com/amir-peno/vpnmall-node/main/install.sh | sudo env VPNMALL_INSTALL_DOCKER=1 VPNMALL_YES=1 bash
```

</div>

<div dir="rtl">

در پایان، پورت، کلید و اثر انگشت نود چاپ می‌شود. بدون `VPNMALL_YES=1` و از داخل یک ترمینال، نصب‌کننده سؤال‌های اولیه را می‌پرسد. برای سفارشی‌کردن، متغیرها را کنار دستور بالا به `sudo env` بدهید (مثلاً `sudo env VPNMALL_YES=1 VPNMALL_SSH_PORT=2200 bash`). این متغیرها فقط در **نصب اول** خوانده می‌شوند.

| متغیر | معنی | پیش‌فرض |
|---|---|---|
| `VPNMALL_YES=1` | بدون پرسش، با پاسخ‌های پیش‌فرض | — |
| `VPNMALL_INSTALL_DOCKER=1` | نصب Docker در صورت نبودن | — |
| `VPNMALL_NODE_REF` | شاخه، تگ یا کامیت مخزن | `main` |
| `VPNMALL_HOST` | دامنه یا IP که مشتری‌ها وصل می‌شوند | IP همین سرور |
| `VPNMALL_PROTOCOLS` | `ssh` ، `openvpn` یا `ssh,openvpn` | `ssh,openvpn` |
| `VPNMALL_API_PORT` | پورت API | `8443` |
| `VPNMALL_SSH_PORT` | پورت SSH مشتری‌ها | `2222` |
| `VPNMALL_UDP_PORT` | پورت UDP اوپن‌وی‌پی‌ان یا `off` | `1194` |
| `VPNMALL_TCP_PORT` | پورت TCP اوپن‌وی‌پی‌ان یا `off` | `1194` |
| `VPNMALL_UDPGW` | `yes` / `no`؛ UDP برای تماس تصویری روی SSH | `yes` |
| `ALLOWED_PANEL_IPS` | IP/CIDRهای مجاز برای صدا زدن API (با ویرگول) | هر کسی که کلید را دارد |
| `TRUSTED_TUNNEL_IPS` | IP/CIDR رله یا تونل که هرگز محدود نمی‌شوند | هیچ |
| `VPNMALL_FIREWALL` | `yes` / `no`؛ افزودن قانون به ufw/firewalld فعال | `yes` |
| `GITHUB_TOKEN` | فقط اگر مخزن خصوصی باشد (توکن فقط‌خواندنی) | — |

</div>

---

<div dir="rtl">

## اتصال نود به پنل VPN Mall

۱. اطلاعات نود را نمایش دهید:

</div>

<div dir="ltr">

```bash
vpnmall-node api
```

</div>

<div dir="rtl">

۲. در پنل مدیریت به **پنل‌ها ← پنل جدید** بروید، **آدرس سرور، پورت، کلید API و اثر انگشت** چاپ‌شده را وارد کنید.

۳. اگر می‌خواهید فقط پنل به API دسترسی داشته باشد، IP آن را مجاز کنید (در صورت اتصال از طریق تونل، آدرس رله‌ای که درخواست‌ها از آن می‌رسد را هم اضافه کنید) و همان پورت را فقط برای این آدرس‌ها در فایروال باز کنید:

</div>

<div dir="ltr">

```bash
vpnmall-node api --allowed-ips 203.0.113.5,198.51.100.7
```

</div>

<div dir="rtl">

۴. بسته گواهی OpenVPN را در پنل بارگذاری کنید (یا با `vpnmall-node pki` مدیریت کنید) و در پایان نود را بررسی کنید:

</div>

<div dir="ltr">

```bash
vpnmall-node doctor
```

</div>

---

<div dir="rtl">

## مرجع کامل دستورات

دستورها را روی خود سرور و با root (یا `sudo`) اجرا کنید؛ `vpnmall-node` دستور را داخل کانتینر اجرا می‌کند. **راهنمای هر دستور:** `vpnmall-node <دستور> --help`

### دستورات عمومی، سرویس و عیب‌یابی

</div>

<div dir="ltr">

| Command | Description |
|---|---|
| `vpnmall-node status` | version, host, ports, certificate expiry, user counts, online now |
| `vpnmall-node doctor` | checks TUN, forwarding, nftables, ports, firewall, API, DNS, certificate, limits loop |
| `vpnmall-node online` | live connections: user, protocol, client IP, duration |
| `vpnmall-node api` | show API port, key, fingerprint and allow-list |
| `vpnmall-node api --port N` | change the API port |
| `vpnmall-node api --new-key` | generate a new API key (give it to the panel) |
| `vpnmall-node api --allowed-ips a,b` | allow-list of IPs/CIDRs (`any` = unrestricted) |
| `vpnmall-node host [value]` | host shown to customers (`auto` = this server's IP) |
| `vpnmall-node host --ssh X` / `--openvpn X` | a separate host per protocol (`default` = the common one) |
| `vpnmall-node protocol list` | list protocols (on/off) |
| `vpnmall-node protocol enable ssh\|openvpn` | enable a protocol |
| `vpnmall-node protocol disable ssh\|openvpn` | disable a protocol |
| `docker logs vpnmall-node --tail 50` | node logs (Docker, not part of the CLI) |
| `docker restart vpnmall-node` | restart the node (Docker) |

</div>

<div dir="rtl">

### دستورات اختصاصی SSH

</div>

<div dir="ltr">

| Command | Description |
|---|---|
| `vpnmall-node ssh-port PORT` | customers' SSH port (open it in the firewall) |
| `vpnmall-node ssh-udpgw PORT` | udpgw on `127.0.0.1:PORT` for UDP / video calls (`0` = off), not counted in usage |
| `vpnmall-node ssh-ratelimit [N]` | new SSH connections per minute per address (`0` = off, the default) |
| `vpnmall-node tunnel-ips a,b` | addresses exempt from the SSH rate limit |

</div>

<div dir="rtl">

### دستورات اختصاصی OpenVPN

</div>

<div dir="ltr">

| Command | Description |
|---|---|
| `vpnmall-node openvpn` | show the UDP/TCP ports |
| `vpnmall-node openvpn --udp PORT\|off --tcp PORT\|off` | change a port or turn it off (keep at least one) |
| `vpnmall-node ovpn` | print the client profile (`.ovpn`) |
| `vpnmall-node pki show` | server certificate expiry |
| `vpnmall-node pki create` | create a certificate bundle (refused if one exists) |
| `vpnmall-node pki import < bundle.tgz` | import a bundle from standard input |
| `vpnmall-node pki export > bundle.tgz` | export the bundle to standard output |

</div>

<div dir="rtl">

بعد از تغییر پورت، آن را در فایروال باز کنید (`ufw allow <port>/<udp|tcp>`). مشتری‌ها فقط وقتی پورت عوض شده باشد به پروفایل جدید نیاز دارند.

### مدیریت کاربران و نشست‌ها

</div>

<div dir="ltr">

| Command | Description |
|---|---|
| `vpnmall-node user add NAME [--password P] [--group G] [limits]` | create a user (random password if none; default group `ssh`, 1 device) |
| `vpnmall-node user set NAME [--group G] [limits]` | change limits or group |
| `vpnmall-node user list` | all users: group, status, online, usage, limit, devices, expiry |
| `vpnmall-node user show NAME` | details of one user |
| `vpnmall-node user passwd NAME [--password P]` | set a new password (random if none) |
| `vpnmall-node user disable NAME` / `enable NAME` | lock / unlock |
| `vpnmall-node user kick NAME` | disconnect the user's live sessions |
| `vpnmall-node user reset-usage NAME` | zero the usage counter |
| `vpnmall-node user del NAME` | delete the user |

</div>

<div dir="rtl">

گزینه‌های `[limits]` (در `user add` و `user set`):

</div>

<div dir="ltr">

| Option | Description |
|---|---|
| `--days N` | expires in N days from now |
| `--expire "YYYY-MM-DD HH:MM:SS"` | expiry in UTC, or `none` |
| `--data GB` | data limit in GB (`0` = unlimited) |
| `--devices N` | simultaneous devices, by client IP (`0` = unlimited) |

</div>

<div dir="rtl">

گروه‌ها: `ssh`، `openvpn` و `ssh+openvpn`. مثال: `vpnmall-node user add ali --group ssh+openvpn --days 30 --data 50 --devices 2`

</div>

---

<div dir="rtl">

## به‌روزرسانی و حذف کامل

**به‌روزرسانی:** همان دستور نصب را دوباره اجرا کنید. کد جدید ساخته می‌شود و اطلاعات و کاربران (`/opt/vpnmall-node/data`) حفظ می‌شوند.

<div dir="ltr">

```bash
curl -fsSL https://raw.githubusercontent.com/amir-peno/vpnmall-node/main/install.sh | sudo env VPNMALL_INSTALL_DOCKER=1 VPNMALL_YES=1 bash
```

</div>

**حذف کامل:** همهٔ کاربران و اطلاعات نود پاک می‌شود و برگشت ندارد.

<div dir="ltr">

```bash
cd /opt/vpnmall-node && sudo docker compose down && sudo docker image rm vpnmall-node:local
sudo rm -rf /opt/vpnmall-node /usr/local/bin/vpnmall-node /etc/sysctl.d/99-vpnmall-node.conf
```

</div>

قانون‌هایی که نصب‌کننده به ufw/firewalld اضافه کرده با این دستور حذف نمی‌شوند؛ در صورت نیاز خودتان پاکشان کنید.

</div>

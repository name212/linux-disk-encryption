# linux-disk-encryption

A ready-to-use setup for Network-Bound Disk Encryption (**NBDE**) of LUKS2 volumes using **Tang** and **Clevis**, protected by an IP-restricted **Nginx reverse proxy**, plus pre-built offline `.deb` repository images for air-gapped or degraded network recovery.

## Architecture & Security Model

The **Clevis (client on the storage server)** + **Tang (server on the local network)** setup relies on the McCallum-Relyea Diffie-Hellman key exchange scheme:

1. **Tang never stores your disk encryption keys.** The Tang host only stores its own asymmetric key pair (`.jwk` files) used for cryptographic exchanges.
2. **The encrypted key lives inside the LUKS2 header on your server.** During binding, Clevis generates a high-entropy key, encrypts it with Tang's public key, and stores the resulting JWE payload in a LUKS2 keyslot.
3. **Zero host ports exposed by Tang (`tang_net` bridge).** The `tang` container runs in an isolated `/30` Docker bridge network (`172.31.255.252/30`) at a static internal IP (`172.31.255.254:8080`), drops all Linux capabilities except `CHOWN`/`SETUID`/`SETGID`, and stores keys in `./tang-keys:/db` without publishing any host ports.
4. **Hardened non-root Nginx proxy (`network_mode: host`).** The `tang-proxy` container runs with `read_only: true`, `cap_drop: ["ALL"]`, `no-new-privileges:true`, and unprivileged user `101:101` (`nginx`), validates `TANG_PROXY_ADDR`, `TANG_ALLOWED_IPS`, and `TANG_UPSTREAM` on startup, generates `/tmp/tang-proxy.conf` in `tmpfs`, and forwards requests only from allowed IPv4 addresses or CIDR subnets.

### Threat Model
* **Only the storage server is stolen or seized:** The volume cannot be unlocked outside your local network without access to the Tang server.
* **Only the Tang device (e.g., router) is stolen or compromised:** It holds neither your data nor the LUKS keys for your disks.
* **Network outage or Tang is offline:** Automatic unlock fails gracefully (`nofail`), and you can still unlock the volume manually using the backup LUKS2 passphrase.

---

## Repository Structure

```text
linux-disk-encryption/
├── Makefile                                  # Entrypoint including build.mk and submodules
├── build.mk                                  # Multi-arch build/push and compose targets (nbde/*)
├── VERSION                                   # Release version prefix for built image tags
├── docker-compose.yaml                       # Hardened Tang + Nginx proxy stack
├── .env.example                              # Environment variables template
├── tang/
│   └── Dockerfile                            # Tang server image wrapper
├── proxy/
│   └── Dockerfile                            # Non-root Nginx proxy with validating entrypoint
└── clevis-packages-dump/
    └── debian-based/
        └── Dockerfile                        # Multi-stage offline APT repo builder & extractor
```

---

## Part 1. Deploying the Tang Server

You can run Tang on any always-on device in your local network: an **OpenWrt** router, a home NAS, a Raspberry Pi, or another Linux host.

### 1.1. Assign a Dedicated Static IP (Recommended)

Avoid binding clients to your router's primary gateway IP (e.g., `192.168.1.1`). Assign a free static IP outside your DHCP pool (e.g., **`192.168.1.250`**) as an IP alias. If the Tang host ever fails, you can spin up Tang with this exact IP on another machine without touching your storage server configuration.

**On an OpenWrt router (via SSH):**
```bash
uci add_list network.lan.ipaddr='192.168.1.250/24'
uci commit network
/etc/init.d/network reload
```
*(Or via LuCI: **Network → Interfaces → Edit (LAN) → IPv4 address** → add `192.168.1.250/24`).*

**On a standard Linux host (temporary alias via `iproute2`):**
```bash
sudo ip addr add 192.168.1.250/24 dev eth0
```

### 1.2. Build and Push Custom Multi-Arch Images (Optional)

You can use pre-built images from `name212/nbde`: 
- `nmit212/nbde:v1-tang-git.a50fcc7a-git.ada56bcf`- tang
- `nmit212/nbde:v1-proxy-nginx-1.30.9-alpine3.24` - tang proxy
- `nmit212/nbde:v1-clevis-repo-debian-bookworm` - prepared clevis repo packages for `Debian Bookworm`
- `nmit212/nbde:v1-clevis-repo-debian-trixie` - prepared clevis repo packages for `Debian Trixie`
- `nmit212/nbde:v1-clevis-repo-ubuntu-24.04` - prepared clevis repo packages for `Ubuntu 24.04`
- `nmit212/nbde:v1-clevis-repo-ubuntu-26.04` - prepared clevis repo packages for `Ubuntu 26.04`

Or build and push your own multi-architecture (`linux/amd64`, `linux/arm64`) images using `build.mk` (tags are versioned using the `VERSION` file):


```bash
git clone --recurse-submodules <YOUR_REPO_URL>
cd linux-disk-encryption

# Build and push Tang and Proxy repo images
make nbde/build/all REGISTRY=your-dockerhub-user

# Or build individual components:
make nbde/build/tang REGISTRY=your-dockerhub-user
make nbde/build/proxy REGISTRY=your-dockerhub-user
make nbde/build/clevis-repo/debian-based REGISTRY=your-dockerhub-user
```

### 1.3. Configure and Start Docker Compose

1. Copy `.env.example` to `.env` and set your addresses:
```bash
cp .env.example .env
```

Example `.env`:
```env
TANG_IMAGE="nmit212/nbde:v1-tang-git.a50fcc7a-git.ada56bcf"
TANG_PROXY_IMAGE="nmit212/nbde:v1-proxy-nginx-1.30.9-alpine3.24"

# Dedicated IP:PORT for the Nginx proxy to listen on
TANG_PROXY_ADDR="192.168.1.250:7500"

# Comma-separated IPv4 addresses and/or CIDR subnets allowed to query Tang
TANG_ALLOWED_IPS="192.168.1.100,192.168.1.101"

# Optional overrides if 172.31.255.252/30 collides with existing Docker networks:
# TANG_SUBNET="172.31.255.252/30"
# TANG_INTERNAL_IP="172.31.255.254"
```

2. Start the stack:
```bash
make nbde/run
# Management helpers:
# make nbde/logs FOLLOW=true
# make nbde/stop
```

3. Verify connectivity **from an allowed storage server (`192.168.1.100`)**:
```bash
curl -s http://192.168.1.250:7500
```
You should receive a JSON response containing a `payload` field. Requests from any IP not listed in `TANG_ALLOWED_IPS` will receive `403 Forbidden`.

4. **Back up your Tang keys:**
On first startup, Tang generates two `.jwk` files inside `./tang-keys` (or `TANG_KEYS_HOST_PATH`). Store a copy of these files in your password manager or offline backup—they are required if you ever need to migrate Tang to replacement hardware.

---
## Part 2. Configuring the Storage Server (NVMe + LUKS2 + Clevis)

The following steps assume an unencrypted root filesystem (`/`) and a secondary NVMe drive (e.g., `/dev/nvme1n1`) used for data storage. Verify your target device name with `lsblk` first.

> **Warning:** All existing data on `/dev/nvme1n1` will be permanently erased.

### 2.1. Partitioning, LUKS2 Encryption, and `ext4` Formatting

**ATTENTION!**

In the next steps we are using:
- `/dev/nvme1n1` - as target device
- `/dev/nvme1n1p1` - as target partition
- `/mnt/data` - as mount point
- `http://192.168.1.250:7500` - as tang server url
- `nvme_crypt` - as crypttab device name.

Device settings as nvme device, but this instruction also available for SATA devices.

For find your device, please run `fdisk --list` for discovery your own target device.

We **HIGH** recommended copy next steps to standalone file (for example `/root/enc-instruction.md`).

**ATTENTION!** If you encrypt multiple devices, crypttab device name (`nvme_crypt`)
**SHOULD BE DIFFERENT** for each device!

Replace the example device, partition, and mount point with your values (replace the partition **before** the base device path so `/dev/nvme1n1p1` is not partially matched):
```bash
sed -i 's|/dev/nvme1n1p1|YOUR_OWN_PARTITION|g' /root/enc-instruction.md
sed -i 's|/dev/nvme1n1|YOUR_OWN_DEVICE|g' /root/enc-instruction.md
sed -i 's|/mnt/data|YOUR_OWN_MOUNT_POINT|g' /root/enc-instruction.md
sed -i 's|http://192.168.1.250:7500|YOUR_OWN_TANG_SERVER_URL|g' /root/enc-instruction.md
sed -i 's|nvme_crypt|YOUR_OWN_CRYPT_TAB_NAME|g' /root/enc-instruction.md
sed -i 's|-L data|-L YOUR_OWN_FS_LABEL|g' /root/enc-instruction.md
```

and use instructions from prepared `/root/enc-instruction.md` for prevent **LOST** data!

In the future we add spatial script for automation. 

0. **Install cryptsetup and parted**:
```bash
sudo apt update && sudo apt install -y cryptsetup parted
```

1. **Create a GPT partition table and a single primary partition (`/dev/nvme1n1p1`):**
```bash
sudo parted -s /dev/nvme1n1 mklabel gpt
sudo parted -s /dev/nvme1n1 mkpart primary 0% 100%
```

2. **Initialize the LUKS2 container and open it:**
Set a strong backup passphrase—this remains your emergency recovery method if Tang is unreachable.
When we got message `Are you sure? (Type 'yes' in capital letters)`, enter `YES`.
```bash
sudo cryptsetup luksFormat --type luks2 /dev/nvme1n1p1
sudo cryptsetup open /dev/nvme1n1p1 nvme_crypt
```

3. **Format the unlocked mapper device with `ext4`, create a mount point, and mount it:**
```bash
sudo mkfs.ext4 -m 1 -L data /dev/mapper/nvme_crypt
sudo mkdir -p /mnt/data
sudo mount /dev/mapper/nvme_crypt /mnt/data
```

### 2.2. Installing Clevis Client Packages

#### Option A: Online Installation (Standard Repositories)

* **Debian / Ubuntu:**
  ```bash
  sudo apt update && sudo apt install -y clevis clevis-luks clevis-systemd
  ```

* **RHEL / AlmaLinux / Rocky Linux / Fedora:**
  ```bash
  sudo dnf install -y clevis clevis-luks clevis-systemd
  ```

* **Arch Linux:**
  ```bash
  sudo pacman -S --needed clevis
  ```

#### Option B: Offline Installation (Using Pre-Built `clevis-repo` Images)

If the target Debian/Ubuntu host has no internet access or upstream repositories are unavailable, extract the pre-packaged `.deb` repository from the matching OS image (`ubuntu-26.04`, `ubuntu-24.04`, `debian-trixie`, or `debian-bookworm`):

1. **Extract the offline APT repository on a machine with Docker:**
```bash
mkdir -p ./clevis-offline
docker run --rm -v "$(pwd)/clevis-offline:/out" name212/nbde:v1-clevis-repo-ubuntu-24.04
```

2. **Copy `./clevis-offline` to the target server and run `install.sh`:**
```bash
cd /path/to/clevis-offline
sudo ./install.sh
```
The script temporarily registers the local directory as a trusted APT source, installs `clevis`, `clevis-luks`, `clevis-systemd`, `cryptsetup`, and `parted` with all dependencies, and cleans up the temporary APT list file automatically.

### 2.3. Binding the LUKS2 Volume to Tang

1. **Bind `/dev/nvme1n1p1` to your Tang proxy endpoint:**
```bash
sudo clevis luks bind -d /dev/nvme1n1p1 tang '{"url":"http://192.168.1.250:7500"}'
```
Clevis will display the Tang signing key thumbprint and prompt `Do you wish to trust these keys? [ynYN]`. Press `y` and enter your backup LUKS passphrase.

2. **Enable the `systemd` auto-unlock service:**
```bash
sudo systemctl enable --now clevis-luks-askpass.path
```

### 2.4. Configuring `/etc/crypttab` and `/etc/fstab`

1. **Retrieve both UUIDs** (the underlying LUKS partition UUID and the inner `ext4` filesystem UUID):
```bash
echo "CRYPT_UUID=$(sudo blkid -s UUID -o value /dev/nvme1n1p1)"
echo "FS_UUID=$(sudo blkid -s UUID -o value /dev/mapper/nvme_crypt)"
```

2. **Add the LUKS mapping to `/etc/crypttab`** using `CRYPT_UUID` (do **not** add `nofail` here, otherwise `systemd-cryptsetup-generator` skips automatic startup on boot):
```text
nvme_crypt  UUID=<CRYPT_UUID>  none  luks,discard,_netdev,tries=3,timeout=15s
```

3. **Add the mount entry to `/etc/fstab`** using `FS_UUID`:
```text
UUID=<FS_UUID>  /mnt/data  ext4  defaults,nofail,discard,_netdev,x-systemd.device-timeout=15s  0  2
```

4. **Enable required `systemd` targets and reload daemon:**
```bash
sudo systemctl enable remote-cryptsetup.target systemd-networkd-wait-online.service
sudo systemctl daemon-reload
```

* **`_netdev`**: Moves the cryptsetup unit under `remote-cryptsetup.target` so `systemd` waits until the network stack is online.
* **`tries=3,timeout=15s`**: Allows up to 3 unlock attempts against Tang while capping the passphrase/unlock wait time at 15 seconds instead of hanging indefinitely on the console prompt.
* **`nofail,x-systemd.device-timeout=15s` (in `/etc/fstab`)**: Allows the OS to finish booting cleanly within 15 seconds even if unlocking failed.
* **`discard`**: Enables TRIM passthrough for NVMe longevity (alternatively, rely on `fstrim.timer`).

> **Console Tip:** If you are watching the server console during boot while Tang is offline and want to skip the 15-second wait immediately, press **Enter** 3 times—after 3 empty attempts (`tries=3`), `systemd-cryptsetup` fails gracefully and boot continues.

### 2.5. Pre-Reboot Verification

Test automatic unlocking and mounting without rebooting the server:

```bash
# Unmount and close the LUKS device
sudo umount /mnt/data 2>/dev/null || true
sudo cryptsetup close nvme_crypt

# Trigger systemd remote-cryptsetup target and mount via fstab
sudo systemctl start remote-cryptsetup.target
sudo mount -a

# Confirm the volume is mounted
df -h /mnt/data
```
If `/mnt/data` mounts cleanly without prompting for a passphrase, reboot the server to confirm end-to-end boot automation.

---
## Part 3. Disaster Recovery & Operational Edge Cases

### 3.1. Scenario A: The Tang Host Dies (Migrating to a Backup Device)

Because Tang is stateless aside from its `.jwk` key pair, you can restore automatic unlocking on any Linux machine (e.g., a laptop) in under two minutes without re-binding your storage server.

1. **Identify the network interface name on the backup Linux host:**
```bash
ip -br a
```

2. **Temporarily assign the Tang static IP (`192.168.1.250`) to that interface:**
*(This alias is non-persistent and automatically disappears upon reboot).*
```bash
sudo ip addr add 192.168.1.250/24 dev <INTERFACE_NAME>
```

3. **Restore your backed-up `.jwk` files into `./tang-keys/` (or your configured `TANG_KEYS_HOST_PATH`) and start the stack:**
```bash
mkdir -p tang-keys
cp /path/to/backup/*.jwk ./tang-keys/
make nbde/run
```

4. **Reboot or unlock the storage server.** Once the primary router/Tang host is repaired, stop the backup stack (`make nbde/stop`) and remove the temporary IP alias from the backup device:
```bash
sudo ip addr del 192.168.1.250/24 dev <INTERFACE_NAME>
```

> **What if the `.jwk` backup is also lost?**
> Unlock the drive manually on the storage server using your backup LUKS2 passphrase (`sudo cryptsetup open /dev/nvme1n1p1 nvme_crypt`), remove the old Clevis keyslot (`sudo clevis luks unbind -d /dev/nvme1n1p1 -s <SLOT>`), and re-bind to a freshly deployed Tang instance.

---

### 3.2. Scenario B: Moving the NVMe Drive to a New Server

The Clevis JWE metadata is stored directly inside the LUKS2 header on the NVMe drive itself, so the drive remains self-contained when moved to new hardware:

1. **Install Clevis packages, crypto and parted** on the new server (online or offline via `clevis-repo`, see Section 2.2) and enable the `systemd` askpass watcher:
```bash
sudo systemctl enable --now clevis-luks-askpass.path
```

2. **Allow the new server's IP in Tang Proxy:**
Add the new server's IPv4 address (or subnet) to the comma-separated `TANG_ALLOWED_IPS` list in `.env` on the Tang host and reload the stack:
```bash
make nbde/run
```

3. **Unlock the volume temporarily via Clevis to expose `/dev/mapper/nvme_crypt` and read both UUIDs:**
```bash
sudo clevis luks unlock -d /dev/nvme1n1p1 -n nvme_crypt
echo "CRYPT_UUID=\$(sudo blkid -s UUID -o value /dev/nvme1n1p1)"
echo "FS_UUID=\$(sudo blkid -s UUID -o value /dev/mapper/nvme_crypt)"
```

4. **Configure `/etc/crypttab` and `/etc/fstab` on the new server:**
Create the mount point (`sudo mkdir -p /mnt/data`) and add both entries using `CRYPT_UUID` and `FS_UUID` (see Section 2.4).

5. **Enable `remote-cryptsetup.target`, reload `systemd`, and mount:**
```bash
sudo systemctl enable remote-cryptsetup.target systemd-networkd-wait-online.service
sudo systemctl daemon-reload
sudo mount -a
```

---

### 3.3. Scenario C: Upgrading Clevis or the Host OS

Major OS upgrades (e.g., Debian/Ubuntu release upgrades) or `clevis` package updates rarely break existing LUKS2 bindings, as the JWE token format is stable. However, keep the following risks and checks in mind:

* **Systemd Unit State Reset:** Distribution upgrades occasionally reset or rename `systemd` units (`clevis-luks-askpass.path`). Always verify that the path unit remains enabled after an upgrade.
* **Network Ordering Race Conditions (`_netdev`):** If an OS upgrade switches network managers (e.g., `ifupdown` to `Netplan` or `systemd-networkd`), `network-online.target` may trigger before DHCP/static IP assignment completes, causing Clevis to time out during boot.
* **Keyslot Corruption / Incompatibility:** Never delete your manual passphrase keyslot (usually slot `0`). Keep at least one passphrase slot active alongside the Clevis slot (`sudo cryptsetup luksDump /dev/nvme1n1p1` shows all active slots and Clevis tokens).

#### Post-Upgrade Verification Checklist
Run these checks after upgrading `clevis`, `cryptsetup`, `systemd`, or your OS release:

```bash
# 1. Verify active LUKS2 keyslots and Clevis tokens
sudo cryptsetup luksDump /dev/nvme1n1p1
sudo clevis luks list -d /dev/nvme1n1p1

# 2. Confirm the systemd askpass path watcher is active and enabled
systemctl status clevis-luks-askpass.path

# 3. Verify network-online.target is enabled so _netdev waits for connectivity
systemctl is-enabled systemd-networkd-wait-online.service NetworkManager-wait-online.service 2>/dev/null || true
```

#!/usr/bin/env bash
# bootstrap_amd.sh — AMD Micro 노드(node-ops-amd1, node-worker-amd2, Ubuntu 24.04 amd64) 부트스트랩
#
# 설계 기준 (AGENTS.md, docs/knowledge/oci-gotchas.md):
# - 1GB RAM OOM 방지를 위해 최우선으로 2GB Swap(/swapfile, vm.swappiness=10)을 생성한다.
# - 공식 Docker apt 저장소로 Docker CE + Compose 플러그인을 설치한다 (Snap Docker 금지).
# - /etc/docker/daemon.json 로그 로테이션 및 주 1회 docker system prune -f 크론을 구성한다.
# - 호스트 UFW를 켜지 않고 OCI Ubuntu 기본 iptables REJECT 규칙만 멱등 제거한다.
# - OpenSSH first-match-wins 규칙에 맞춰 01-hardening.conf 를 생성하고 sshd -T 로 검증한다.
#
# 사용법:
#   sudo bash bootstrap_amd.sh                  # 규칙 적용 후 2차 SSH 확인 안내 (자동 저장 안 함)
#   sudo bash bootstrap_amd.sh --save-iptables  # 2차 SSH 확인 완료 후 netfilter-persistent save 실행
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold")

SAVE_IPTABLES=0
for arg in "$@"; do
  case "$arg" in
    --save-iptables) SAVE_IPTABLES=1 ;;
    -h|--help)
      sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "알 수 없는 옵션: $arg" >&2
      exit 2
      ;;
  esac
done

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
  echo "오류: root 권한(sudo)으로 실행하세요." >&2
  exit 1
fi

log() { printf '[bootstrap_amd] %s\n' "$*"; }

# 1. [최우선] 2GB Swap 생성 (apt/Docker 설치 중 1GB RAM OOM 방지)
if swapon --show=NAME --noheadings | grep -qx '/swapfile'; then
  log "2GB Swap(/swapfile)이 이미 활성화되어 있습니다."
else
  log "2GB Swap(/swapfile) 생성 및 활성화 중..."
  if [ ! -f /swapfile ]; then
    fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
  else
    chmod 600 /swapfile
  fi
  swapon /swapfile
fi

if ! grep -qE '^/swapfile[[:space:]]' /etc/fstab; then
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

cat <<'EOF' > /etc/sysctl.d/99-swap.conf
vm.swappiness = 10
EOF
sysctl -p /etc/sysctl.d/99-swap.conf >/dev/null
log "Swap 상태: $(swapon --show --noheadings | tr -s ' ')"

# 2. 타임존 및 기본 패키지 설치 (비대화형)
log "타임존을 Asia/Seoul 로 설정합니다."
timedatectl set-timezone Asia/Seoul

echo "iptables-persistent iptables-persistent/autosave_v4 boolean false" | debconf-set-selections
echo "iptables-persistent iptables-persistent/autosave_v6 boolean false" | debconf-set-selections

log "패키지 목록 갱신 및 보안/유틸리티 패키지 설치 중..."
apt-get update -qq
apt-get install "${APT_OPTS[@]}" \
  ca-certificates \
  curl \
  gnupg \
  jq \
  fail2ban \
  unattended-upgrades \
  apt-listchanges \
  iptables-persistent \
  netfilter-persistent

# 3. Snap Docker 금지 확인
if command -v snap >/dev/null 2>&1 && snap list docker >/dev/null 2>&1; then
  echo "오류: Snap Docker 가 감지되었습니다. 제거한 뒤 다시 실행하세요." >&2
  exit 1
fi

# 4. 자동 보안 업데이트 설정 (자동 재부팅 비활성화: 매주 일요일 04:00 KST 윈도우 수동 관리)
log "unattended-upgrades 설정 중..."
cat <<'EOF' > /etc/apt/apt.conf.d/20auto-upgrades
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

cat <<'EOF' > /etc/apt/apt.conf.d/52oci-unattended-upgrades
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
EOF

# 5. fail2ban 설정 (Ubuntu 24.04 systemd journal backend 사용)
log "fail2ban SSH 보호 설정 중..."
cat <<'EOF' > /etc/fail2ban/jail.d/sshd.local
[sshd]
enabled = true
backend = systemd
port = ssh
maxretry = 5
findtime = 10m
bantime = 1h
EOF

systemctl enable --now fail2ban
systemctl restart fail2ban

# 6. OpenSSH 강화 (first-match-wins: 01-hardening.conf)
log "OpenSSH 설정(/etc/ssh/sshd_config.d/01-hardening.conf) 적용 중..."
mkdir -p /etc/ssh/sshd_config.d
cat <<'EOF' > /etc/ssh/sshd_config.d/01-hardening.conf
# Managed by oci-infra/scripts/bootstrap_amd.sh
# Ubuntu 24.04 OpenSSH는 first-match-wins이므로 50-cloud-init.conf 보다 먼저 평가된다.
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
# AMD 노드는 Coolify를 실행하지 않으므로 root SSH 로그인을 완전히 차단한다.
PermitRootLogin no
MaxAuthTries 4
EOF

sshd -t
systemctl reload ssh

eff_pw="$(sshd -T | awk '$1=="passwordauthentication"{print $2}')"
eff_root="$(sshd -T | awk '$1=="permitrootlogin"{print $2}')"
log "sshd -T 검증: passwordauthentication=${eff_pw}, permitrootlogin=${eff_root}"
if [ "$eff_pw" != "no" ]; then
  echo "오류: passwordauthentication 이 no 가 아닙니다 (${eff_pw})." >&2
  exit 1
fi
if [ "$eff_root" != "no" ]; then
  echo "오류: permitrootlogin 이 no 가 아닙니다 (${eff_root})." >&2
  exit 1
fi

# 7. 공식 apt 저장소로 Docker CE + Compose 플러그인 설치
log "공식 Docker CE 저장소 구성 및 설치 중..."
install -m 0755 -d /etc/apt/keyrings
if [ ! -f /etc/apt/keyrings/docker.asc ]; then
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
fi

# shellcheck source=/dev/null
. /etc/os-release
arch="$(dpkg --print-architecture)"
cat <<EOF > /etc/apt/sources.list.d/docker.list
deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable
EOF

apt-get update -qq
apt-get install "${APT_OPTS[@]}" \
  docker-ce \
  docker-ce-cli \
  containerd.io \
  docker-compose-plugin

mkdir -p /etc/docker
cat <<'EOF' > /etc/docker/daemon.json
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF

systemctl enable --now docker
systemctl restart docker

if id -u ubuntu >/dev/null 2>&1; then
  usermod -aG docker ubuntu
fi

# 주 1회 미사용 이미지·컨테이너 정리 (볼륨 제외 — oci-gotchas.md 10장)
cat <<'EOF' > /etc/cron.d/docker-prune
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
30 3 * * 0 root docker system prune -f >/dev/null 2>&1
EOF
chmod 644 /etc/cron.d/docker-prune

# 8. 방화벽: UFW 비활성화 유지 + OCI Ubuntu 기본 REJECT 규칙 멱등 제거
if command -v ufw >/dev/null 2>&1; then
  if ufw status | grep -qi "Status: active"; then
    log "경고: UFW가 활성화되어 있어 비활성화합니다 (OCI Security List 단일 방화벽 원칙)."
    ufw --force disable
  fi
fi

input_policy="$(iptables -S INPUT | awk '$1=="-P" && $2=="INPUT"{print $3}')"
if [ "$input_policy" != "ACCEPT" ]; then
  echo "오류: iptables INPUT 기본 정책이 ACCEPT 가 아닙니다 (${input_policy}). SSH 단절 방지를 위해 중단합니다." >&2
  exit 1
fi

removed=0
while iptables -C INPUT -j REJECT --reject-with icmp-host-prohibited 2>/dev/null; do
  iptables -D INPUT -j REJECT --reject-with icmp-host-prohibited
  removed=$((removed + 1))
done
while iptables -C FORWARD -j REJECT --reject-with icmp-host-prohibited 2>/dev/null; do
  iptables -D FORWARD -j REJECT --reject-with icmp-host-prohibited
  removed=$((removed + 1))
done
log "OCI 기본 icmp-host-prohibited REJECT 규칙 제거 완료 (${removed}건)."

if [ "$SAVE_IPTABLES" -eq 1 ]; then
  log "netfilter-persistent save 실행 중..."
  netfilter-persistent save
  log "iptables 규칙 영구 저장 완료."
else
  cat <<'EOF'

[중요 — SSH 끊김 방지 절차 (oci-gotchas.md 2장)]
1. 현재 터미널을 닫지 말고, 새 터미널에서 두 번째 SSH 세션 접속이 정상인지 확인하세요.
2. 접속이 확인되면 아래 명령으로 iptables 규칙을 영구 저장하세요:
     sudo netfilter-persistent save
   (또는 `sudo bash bootstrap_amd.sh --save-iptables` 재실행)
3. `ubuntu` 계정의 docker 그룹 반영을 위해 재접속 또는 재부팅 후 `docker ps`를 확인하세요.
EOF
fi

log "AMD Micro 노드 부트스트랩 완료 (Docker $(docker --version))."

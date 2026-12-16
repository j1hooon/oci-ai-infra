#!/usr/bin/env bash
# bootstrap_arm.sh — node-main-arm (VM.Standard.A1.Flex, Ubuntu 24.04 arm64) 부트스트랩
#
# 설계 기준 (AGENTS.md, docs/knowledge/oci-gotchas.md):
# - Docker CE 본체 설치는 Phase 3 Coolify 공식 스크립트에 위임한다 (Snap Docker 금지).
# - 호스트 UFW를 켜지 않고 OCI Security List를 단일 방화벽으로 유지한다.
# - OCI Ubuntu 기본 iptables REJECT 규칙만 멱등 제거하며, 2차 SSH 세션 확인 후 저장한다.
# - OpenSSH first-match-wins 규칙에 맞춰 01-hardening.conf 를 생성하고 sshd -T 로 검증한다.
# - Coolify의 localhost:22 root 연동을 위해 PermitRootLogin prohibit-password 를 유지한다.
#
# 사용법:
#   sudo bash bootstrap_arm.sh                  # 규칙 적용 후 2차 SSH 확인 안내 (자동 저장 안 함)
#   sudo bash bootstrap_arm.sh --save-iptables  # 2차 SSH 확인 완료 후 netfilter-persistent save 실행
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
APT_OPTS=(-y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold")

SAVE_IPTABLES=0
for arg in "$@"; do
  case "$arg" in
    --save-iptables) SAVE_IPTABLES=1 ;;
    -h|--help)
      sed -n '2,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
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

log() { printf '[bootstrap_arm] %s\n' "$*"; }

# 1. 타임존 및 기본 패키지 설치 (비대화형)
log "타임존을 Asia/Seoul 로 설정합니다."
timedatectl set-timezone Asia/Seoul

# iptables-persistent 설치 중 대화형 프롬프트 방지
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

# 2. Snap Docker 금지 확인 (Coolify 충돌 방지)
if command -v snap >/dev/null 2>&1 && snap list docker >/dev/null 2>&1; then
  echo "오류: Snap Docker 가 감지되었습니다. 제거한 뒤 다시 실행하세요 (oci-gotchas.md 6장)." >&2
  exit 1
fi

# 3. 자동 보안 업데이트 설정 (자동 재부팅은 비활성화: 매주 일요일 04:00 KST 윈도우 수동 관리)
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

# 4. fail2ban 설정 (Ubuntu 24.04 systemd journal backend 사용)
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

# 5. OpenSSH 강화 (first-match-wins: cloud-init 50/60번 drop-in 보다 먼저 읽히도록 01- 접두사 사용)
log "OpenSSH 설정(/etc/ssh/sshd_config.d/01-hardening.conf) 적용 중..."
mkdir -p /etc/ssh/sshd_config.d
cat <<'EOF' > /etc/ssh/sshd_config.d/01-hardening.conf
# Managed by oci-infra/scripts/bootstrap_arm.sh
# Ubuntu 24.04 OpenSSH는 first-match-wins이므로 50-cloud-init.conf 보다 먼저 평가된다.
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
# Coolify가 localhost:22로 root 키 접속을 사용하므로 prohibit-password 유지
PermitRootLogin prohibit-password
MaxAuthTries 4
EOF

sshd -t
systemctl reload ssh

# sshd -T 로 실제 반영값 강제 검증
eff_pw="$(sshd -T | awk '$1=="passwordauthentication"{print $2}')"
eff_root="$(sshd -T | awk '$1=="permitrootlogin"{print $2}')"
log "sshd -T 검증: passwordauthentication=${eff_pw}, permitrootlogin=${eff_root}"
if [ "$eff_pw" != "no" ]; then
  echo "오류: passwordauthentication 이 no 가 아닙니다 (${eff_pw})." >&2
  exit 1
fi
# OpenSSH sshd -T 는 prohibit-password 를 정규 명칭인 without-password 로 출력한다.
if [ "$eff_root" != "prohibit-password" ] && [ "$eff_root" != "without-password" ]; then
  echo "오류: permitrootlogin 이 prohibit-password/without-password 가 아닙니다 (${eff_root})." >&2
  exit 1
fi

# 6. Docker 로그 로테이션 사전 설정 (Phase 3 Coolify 설치 후 재검증 필요)
log "/etc/docker/daemon.json 로그 로테이션 사전 구성 중..."
mkdir -p /etc/docker
if [ ! -f /etc/docker/daemon.json ]; then
  cat <<'EOF' > /etc/docker/daemon.json
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
else
  log "기존 /etc/docker/daemon.json 이 존재해 덮어쓰지 않습니다. 로그 옵션을 직접 확인하세요."
fi

# 7. 방화벽: UFW 비활성화 유지 + OCI Ubuntu 기본 REJECT 규칙 멱등 제거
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
   (또는 `sudo bash bootstrap_arm.sh --save-iptables` 재실행)
3. Docker 본체는 Phase 3 Coolify 공식 설치 스크립트에 위임합니다.
   Coolify 설치 후 /etc/docker/daemon.json 의 로그 로테이션 설정을 재확인하세요.
EOF
fi

log "node-main-arm 부트스트랩 완료."

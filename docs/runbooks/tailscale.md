# Runbook — Phase 2 노드 부트스트랩 & Tailscale Exit Node

OCI 오사카 3노드(`node-main-arm`, `node-ops-amd1`, `node-worker-amd2`)의 초기 보안·방화벽·Swap·Docker·Tailscale 메시 및 Exit Node 구성을 위한 절차서이다.

> 근거 문서: [`docs/knowledge/oci-gotchas.md`](../knowledge/oci-gotchas.md) 2·4·6·7·10장

---

## 1. 사전 주의사항 (필독)

1. **UFW 금지:** 호스트에서 UFW를 켜지 않는다. OCI Security List + NSG가 단일 방화벽이다.
2. **2차 SSH 세션 확인 후 `iptables` 저장:** 기본 `REJECT` 규칙 제거 직후 현재 터미널을 닫지 말고, 새 터미널에서 SSH 재접속을 확인한 뒤에만 `sudo netfilter-persistent save`를 실행한다.
3. **`node-main-arm` Docker 설치 위임:** `node-main-arm`에는 Phase 2에서 Docker CE 본체를 설치하지 않고 Phase 3 Coolify 공식 설치 스크립트에 위임한다. (Snap Docker 금지, 별도 Nginx/Caddy 금지)
4. **Tailscale 인증 키 보안:** 기본 방식은 대화형 로그인 URL이다. 자동 인증(`TS_AUTHKEY`)을 쓸 경우 파일·git·쉘 히스토리에 남기지 않고 실행 시점 환경변수로만 전달한다.

---

## 2. 스크립트 배포 및 부트스트랩 실행

로컬 워크스페이스(`d:\work\oci-infra`)에서 각 노드로 스크립트를 복사한 뒤 실행한다.

### 2.1 `node-main-arm` (`129.225.177.43`)
```bash
scp scripts/bootstrap_arm.sh scripts/setup_tailscale_exit.sh ubuntu@129.225.177.43:~/
ssh ubuntu@129.225.177.43 "sudo bash ~/bootstrap_arm.sh"
```
* **확인 사항:**
  1. 출력에 `sshd -T 검증: passwordauthentication=no, permitrootlogin=without-password` (`prohibit-password`의 OpenSSH 정규 출력)가 표시되는지 확인.
  2. **새 터미널에서 2차 SSH 접속**(`ssh ubuntu@129.225.177.43`)이 성공하는지 확인.
  3. 확인 후 영구 저장:
     ```bash
     ssh ubuntu@129.225.177.43 "sudo netfilter-persistent save"
     ```

### 2.2 `node-ops-amd1` (`129.225.221.137`) & `node-worker-amd2` (`161.33.33.74`)
```bash
# node-ops-amd1
scp scripts/bootstrap_amd.sh scripts/setup_tailscale_exit.sh ubuntu@129.225.221.137:~/
ssh ubuntu@129.225.221.137 "sudo bash ~/bootstrap_amd.sh"

# node-worker-amd2
scp scripts/bootstrap_amd.sh scripts/setup_tailscale_exit.sh ubuntu@161.33.33.74:~/
ssh ubuntu@161.33.33.74 "sudo bash ~/bootstrap_amd.sh"
```
* **확인 사항:**
  1. 최우선으로 2GB Swap(`/swapfile`, `vm.swappiness=10`)이 활성화되었는지 확인.
  2. 출력에 `sshd -T 검증: passwordauthentication=no, permitrootlogin=no` 및 공식 Docker CE 버전이 표시되는지 확인.
  3. 각 노드에 **새 터미널로 2차 SSH 접속** 확인 후 `sudo netfilter-persistent save` 실행.

---

## 3. Tailscale 메시 연결 및 `node-ops-amd1` Exit Node 구성

### 3.1 대화형 로그인 URL 방식 (기본 권장)
```bash
# node-main-arm (메시 노드)
ssh -t ubuntu@129.225.177.43 "sudo bash ~/setup_tailscale_exit.sh --hostname node-main-arm"

# node-ops-amd1 (오사카 VPN Exit Node)
ssh -t ubuntu@129.225.221.137 "sudo bash ~/setup_tailscale_exit.sh --exit-node --hostname node-ops-amd1"

# node-worker-amd2 (메시 노드)
ssh -t ubuntu@161.33.33.74 "sudo bash ~/setup_tailscale_exit.sh --hostname node-worker-amd2"
```
터미널에 출력되는 `https://login.tailscale.com/...` URL을 브라우저에서 열어 각 노드를 승인한다.

### 3.2 `TS_AUTHKEY` 환경변수 자동 인증 방식 (선택)
일회용/단기 만료 키를 사용할 경우 환경변수로만 전달한다(앞 공백을 두거나 서브셸에서 실행해 히스토리 기록 방지):
```bash
ssh ubuntu@129.225.221.137 "sudo TS_AUTHKEY='<YOUR_KEY>' bash ~/setup_tailscale_exit.sh --exit-node --hostname node-ops-amd1"
```

### 3.3 Tailscale Admin Console 승인 (필수)
1. [Tailscale Admin Console](https://login.tailscale.com/admin/machines) 접속
2. `node-ops-amd1` → **⋯ → Edit route settings → Use as exit node** 체크 후 저장
3. 서버 3대(`node-main-arm`, `node-ops-amd1`, `node-worker-amd2`) 모두 **Disable key expiry** 활성화 권장
4. OCI Security List/NSG: `node-ops-amd1`에는 Phase 1에서 UDP `41641` 전용 NSG(`oci-osaka-tailscale-exit-nsg`)가 이미 부착되어 있음

---

## 4. 재부팅 및 Phase 2 완료 검증 (Exit Criteria)

3노드를 순차 재부팅(`sudo reboot`)한 뒤 아래 항목이 모두 유지되는지 확인한다.

```bash
# 공통 확인 (3노드)
timedatectl                                     # Asia/Seoul
sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin) '
sudo fail2ban-client status sshd                # active, systemd backend
sudo iptables -S INPUT | grep icmp-host-prohibited || echo "REJECT 제거 유지 OK"
tailscale status                                # 3노드 모두 online, direct 연결 여부 확인

# AMD 2노드 추가 확인 (node-ops-amd1, node-worker-amd2)
swapon --show                                   # /swapfile 2G
cat /proc/sys/vm/swappiness                     # 10
docker --version && docker compose version
cat /etc/docker/daemon.json                     # max-size: 10m, max-file: 3

# node-ops-amd1 Exit Node 추가 확인
sysctl net.ipv4.ip_forward net.ipv6.conf.all.forwarding   # 모두 1
```
* 로컬 PC 또는 스마트폰 Tailscale 클라이언트에서 Exit Node를 `node-ops-amd1`로 선택한 뒤 외부 IP가 `129.225.221.137`(일본 오사카)로 표시되는지 확인한다.
* 검증 완료 후 각 노드 홈 디렉터리의 임시 스크립트 복사본(`~/bootstrap_*.sh`, `~/setup_tailscale_exit.sh`)은 삭제해도 된다.

---

## 5. Phase 3 인수인계 및 후속 운영 메모

* **Phase 3 Coolify 설치 후 재검증 (`node-main-arm`):**
  1. Coolify 공식 설치 스크립트가 Docker CE를 설치·재시작하는 과정에서 `/etc/docker/daemon.json`을 덮어쓰지 않았는지 확인하고, `"max-size": "10m"`, `"max-file": "3"` 로그 로테이션 설정을 재검증한다.
  2. `sudo sshd -T | grep permitrootlogin`이 여전히 `without-password`(`prohibit-password`)이고 Coolify의 localhost:22 연동이 정상인지 확인한다.
* **공개 SSH(22) 축소 (선택):** 재부팅 후에도 3노드 모두 Tailscale IP(`100.x.y.z`)로 SSH 접속이 안정적으로 유지되는 것을 확인한 뒤, 필요 시 `infra/network.tf`의 공개 22번 규칙 제거/축소를 별도 `make plan` → 승인 절차로 진행한다.
* **아웃바운드 트래픽 관리:** Exit Node 경유 트래픽은 OCI 월 10TB 무료 아웃바운드 한도에 합산되므로 `docs/STATUS.md`에서 주기적으로 추적한다.
* **커널 패치 재부팅 윈도우:** `unattended-upgrades` 자동 재부팅은 비활성화되어 있으며, `/var/run/reboot-required` 존재 시 **매주 일요일 04:00 KST** 윈도우에 계획 재부팅한다.

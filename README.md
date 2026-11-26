# OCI Always Free Homelab & AI Infrastructure

Oracle Cloud Infrastructure(OCI) Always Free 자원만으로 **Public/Private 서브넷 망분리, 관리형 OCI Bastion, Flexible Network Load Balancer(L4 TCP 80/443 패스스루), 개인 AI 허브(Caddy 자동 HTTPS + Open WebUI + n8n), Prometheus/Grafana 모니터링, Uptime Kuma 외부 생존 감시**를 IaC(Terraform) 및 Docker Compose로 운영하는 프로젝트입니다.

## 아키텍처 개요



- **VCN (`10.0.0.0/16`)**: Public Subnet (`10.0.1.0/24`, IGW) / Private Subnet (`10.0.2.0/24`, NAT Gateway + Service Gateway)
- **보안 망분리**: 인스턴스 역할별 NSG(`nsg-lb`, `nsg-public-amd`, `nsg-private-arm`) 적용, Private Subnet 직접 SSH·인터넷 인바운드 차단
- **관리형 OCI Bastion**: 0 GB 디스크, 임시 세션 기반 Private Subnet SSH 접속
- **컴퓨트 & 스토리지 (총 200 GB, $0)**:
  - **Arm A1 (`VM.Standard.A1.Flex`)**: 2 OCPU / 12 GB RAM / 150 GB (Private Subnet — AI 허브·모니터링·원격 개발, `cloud-init`으로 Docker·Swap 자동 세팅, 주간 자동 부트 볼륨 백업 최대 4개 보관)
  - **AMD Micro (`VM.Standard.E2.1.Micro`)**: 1/8 OCPU / 1 GB RAM / 50 GB (Public Subnet — Uptime Kuma 외부 생존 감시·보조 노드, `cloud-init`으로 Docker·2 GB Swap 자동 세팅)
  - **Flexible Network Load Balancer (L4)**: TCP 80/443 패스스루 (대역폭 10 Mbps 제한 없음, Arm A1 내부 Caddy가 자동 HTTPS 처리, Always Free)

## 디렉토리 구조

```text
oci-ai-infra/
├── .gitattributes              # LF 줄바꿈 통일 (Windows/macOS/Linux 호환)
├── .editorconfig               # 공백(2칸)·UTF-8·LF 규칙 통일
├── .gitignore                  # 민감 키(.pem, .env, terraform.tfvars) 차단
├── docs/
│   └── architecture.svg        # 망분리 아키텍처 다이어그램
├── infra/
│   └── terraform/              # OCI 네트워크·NSG·Bastion·NLB·VM·백업 Terraform 코드
│       └── cloud-init/         # Arm A1 / AMD Micro 초기 세팅 (Docker·Swap·iptables)
└── services/
    ├── ai-hub/                 # Caddy(Auto TLS) + Open WebUI + n8n Docker Compose
    ├── monitoring/             # Prometheus + Node Exporter + cAdvisor + Grafana
    └── uptime-kuma/            # AMD Micro용 외부·내부 생존 감시 스택
```

## 빠른 시작

### 1) OCI 인프라 배포 (Terraform)

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars
# terraform.tfvars에 본인 OCID, API 키 경로, 홈 리전, admin_cidr 입력
terraform init
terraform validate
terraform plan
terraform apply
```

- 배포 완료 후 출력되는 `load_balancer_public_ip`를 본인 도메인(`chat.*`, `n8n.*`)의 DNS A 레코드로 등록하세요.

### 2) AI 허브 실행 (Arm A1 서버)

```bash
cd services/ai-hub
cp .env.example .env
cp Caddyfile.example Caddyfile
# .env에 도메인 및 시크릿 키 입력 (openssl rand -hex 32 로 생성)
# - WEBUI_SECRET_KEY / N8N_ENCRYPTION_KEY 필수
docker compose config
docker compose up -d
```

- 최초 Open WebUI 관리자 계정 생성 시에만 `.env`의 `ENABLE_SIGNUP=true`로 실행한 뒤, 가입 완료 후 `false`로 되돌려 재시작하세요.

### 3) 모니터링 스택 실행 (Arm A1 서버)

```bash
cd services/monitoring
cp .env.example .env
# .env에 강력한 GF_SECURITY_ADMIN_PASSWORD 입력
docker compose up -d
```

- Grafana(`127.0.0.1:3000`, SSH 포트포워딩 또는 Tailscale로 접속)에서 Prometheus(`http://prometheus:9090`) 연결
- 추천 대시보드 ID: Node Exporter Full(`1860`), cAdvisor(`19792`)

### 4) 외부 생존 감시 실행 (AMD Micro 서버)

```bash
cd services/uptime-kuma
cp .env.example .env
docker compose up -d
```

- `http://<amd_public_ip>:3001` 접속 후 외부 도메인(`https://chat.example.com`)과 Arm A1 내부 헬스체크(`http://<arm_private_ip>/healthz`) 모니터를 등록하세요.
- 추후 Tailscale을 구성한 뒤에는 `docker-compose.yml`의 포트를 `127.0.0.1:3001:3001`로 변경하고 NSG의 3001 인바운드 규칙을 닫는 것을 권장합니다.

## 참고 공식 문서

- [OCI Always Free Resources](https://docs.oracle.com/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm)
- [OCI Flexible Network Load Balancer](https://docs.oracle.com/en-us/iaas/Content/NetworkLoadBalancer/overview.htm)
- [Terraform OCI Provider](https://registry.terraform.io/providers/oracle/oci/latest/docs)

# OCI Always Free Homelab & AI Infrastructure

Oracle Cloud Infrastructure(OCI) Always Free 자원만으로 **Public/Private 서브넷 망분리, 관리형 OCI Bastion, 10 Mbps Flexible Load Balancer, 개인 AI 허브(Open WebUI + n8n), Prometheus/Grafana 모니터링**을 IaC(Terraform) 및 Docker Compose로 운영하는 프로젝트입니다.

## 아키텍처 개요

![OCI Network Architecture](docs/architecture.svg)

- **VCN (`10.0.0.0/16`)**: Public Subnet (`10.0.1.0/24`, IGW) / Private Subnet (`10.0.2.0/24`, NAT Gateway + Service Gateway)
- **보안 망분리**: 인스턴스 역할별 NSG(`nsg-lb`, `nsg-public-amd`, `nsg-private-arm`) 적용, Private Subnet 직접 SSH·인터넷 인바운드 차단
- **관리형 OCI Bastion**: 0 GB 디스크, 임시 세션 기반 Private Subnet SSH 접속
- **컴퓨트 & 스토리지 (총 200 GB, $0)**:
  - **Arm A1 (`VM.Standard.A1.Flex`)**: 2 OCPU / 12 GB RAM / 150 GB (Private Subnet — AI 허브·모니터링·원격 개발)
  - **AMD Micro (`VM.Standard.E2.1.Micro`)**: 1/8 OCPU / 1 GB RAM / 50 GB (Public Subnet — 외부 생존 감시·보조 노드)
  - **Flexible Load Balancer**: 최소·최대 10 Mbps 고정 (Always Free)

## 디렉토리 구조

```text
oci-homelab-infra/
├── .gitattributes              # LF 줄바꿈 통일 (Windows/macOS/Linux 호환)
├── .editorconfig               # 공백(2칸)·UTF-8·LF 규칙 통일
├── .gitignore                  # 민감 키(.pem, .env, terraform.tfvars) 차단
├── docs/
│   └── architecture.svg        # 망분리 아키텍처 다이어그램
├── infra/
│   └── terraform/              # OCI 네트워크·NSG·Bastion·LB·VM Terraform 코드
└── services/
    ├── ai-hub/                 # Caddy + Open WebUI + n8n Docker Compose
    └── monitoring/             # Prometheus + Node Exporter + cAdvisor + Grafana
```

## 빠른 시작

### 1) OCI 인프라 배포 (Terraform)

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars
# terraform.tfvars에 본인 OCID, API 키 경로, 홈 리전, admin_cidr 입력
terraform init
terraform plan
terraform apply
```

### 2) AI 허브 실행 (Arm A1 서버)

```bash
cd services/ai-hub
cp .env.example .env
cp Caddyfile.example Caddyfile
docker compose up -d
```

### 3) 모니터링 스택 실행 (Arm A1 서버)

```bash
cd services/monitoring
cp .env.example .env
docker compose up -d
```

- Grafana 접속 후 Prometheus(`http://prometheus:9090`) 연결
- 추천 대시보드 ID: Node Exporter Full(`1860`), cAdvisor(`19792`)

## 참고 공식 문서

- [OCI Always Free Resources](https://docs.oracle.com/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm)
- [Terraform OCI Provider](https://registry.terraform.io/providers/oracle/oci/latest/docs)

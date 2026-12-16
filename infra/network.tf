# ---------------------------------------------------------------------------
# VCN, Internet Gateway, Route Table, Security List, Tailscale NSG
#
# 단일 방화벽 원칙 (oci-gotchas.md 2장):
# - 호스트 UFW 미사용, OCI Security List + NSG 를 단일 방화벽으로 운영한다.
# - NAT Gateway / OCI Load Balancer 미사용 (AGENTS.md 2.2 블랙리스트).
# - Coolify 관리 포트(8000, 6001, 6002)는 외부에 절대 열지 않는다.
# ---------------------------------------------------------------------------

resource "oci_core_vcn" "main" {
  compartment_id = local.compartment_ocid
  cidr_blocks    = [var.vcn_cidr]
  display_name   = "${var.project_prefix}-vcn"
  dns_label      = "ociosakavcn"
}

resource "oci_core_internet_gateway" "main" {
  compartment_id = local.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.project_prefix}-igw"
  enabled        = true
}

resource "oci_core_route_table" "public_rt" {
  compartment_id = local.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.project_prefix}-public-rt"

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.main.id
    description       = "Default route to Internet Gateway"
  }
}

resource "oci_core_security_list" "public_sl" {
  compartment_id = local.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.project_prefix}-public-sl"

  # Egress: 패키지 업데이트, 컨테이너 이미지 풀, Object Storage 백업, Tailscale 허용
  egress_security_rules {
    protocol    = "all"
    destination = "0.0.0.0/0"
    stateless   = false
    description = "Allow all outbound traffic"
  }

  # Ingress 1: SSH(22)는 관리자 CIDR 로만 제한 (Tailscale 개통 후 내부망으로 축소 예정)
  ingress_security_rules {
    protocol    = "6" # TCP
    source      = var.admin_cidr
    stateless   = false
    description = "SSH access restricted to admin_cidr"

    tcp_options {
      min = 22
      max = 22
    }
  }

  # Ingress 2: HTTP(80) 공개 (Coolify 내장 프록시 / ACME HTTP-01)
  ingress_security_rules {
    protocol    = "6" # TCP
    source      = "0.0.0.0/0"
    stateless   = false
    description = "Public HTTP for Coolify reverse proxy"

    tcp_options {
      min = 80
      max = 80
    }
  }

  # Ingress 3: HTTPS(443) 공개 (Coolify 내장 프록시)
  ingress_security_rules {
    protocol    = "6" # TCP
    source      = "0.0.0.0/0"
    stateless   = false
    description = "Public HTTPS for Coolify reverse proxy"

    tcp_options {
      min = 443
      max = 443
    }
  }

  # Ingress 4: Path MTU Discovery (ICMP Type 3 Code 4)
  ingress_security_rules {
    protocol    = "1" # ICMP
    source      = "0.0.0.0/0"
    stateless   = false
    description = "ICMP Path MTU Discovery"

    icmp_options {
      type = 3
      code = 4
    }
  }

  # Ingress 5: VCN 내부 ICMP Destination Unreachable
  ingress_security_rules {
    protocol    = "1" # ICMP
    source      = var.vcn_cidr
    stateless   = false
    description = "ICMP Destination Unreachable within VCN"

    icmp_options {
      type = 3
    }
  }
}

resource "oci_core_subnet" "public_subnet" {
  compartment_id             = local.compartment_ocid
  vcn_id                     = oci_core_vcn.main.id
  cidr_block                 = var.public_subnet_cidr
  display_name               = "${var.project_prefix}-public-subnet"
  dns_label                  = "publicsubnet"
  route_table_id             = oci_core_route_table.public_rt.id
  security_list_ids          = [oci_core_security_list.public_sl.id]
  prohibit_public_ip_on_vnic = false
}

# ---------------------------------------------------------------------------
# Tailscale Exit Node 전용 NSG (node-ops-amd1 VNIC 에만 부착)
# 다른 노드에 UDP 41641 을 불필요하게 열지 않도록 최소 권한으로 분리한다.
# ---------------------------------------------------------------------------

resource "oci_core_network_security_group" "tailscale_exit_nsg" {
  compartment_id = local.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.project_prefix}-tailscale-exit-nsg"
}

resource "oci_core_network_security_group_security_rule" "tailscale_udp_41641" {
  network_security_group_id = oci_core_network_security_group.tailscale_exit_nsg.id
  direction                 = "INGRESS"
  protocol                  = "17" # UDP
  source                    = "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  stateless                 = false
  description               = "Tailscale WireGuard direct connection for node-ops-amd1 Exit Node"

  udp_options {
    destination_port_range {
      min = 41641
      max = 41641
    }
  }
}

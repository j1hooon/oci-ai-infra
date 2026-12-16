# ---------------------------------------------------------------------------
# Compute Instances (Always Free 3노드 / 총 스토리지 200GB Zero-Headroom)
#
# - node-main-arm    : VM.Standard.A1.Flex    (2 OCPU, 12GB RAM, Boot 100GB, VPU 10)
# - node-ops-amd1    : VM.Standard.E2.1.Micro (1/8 OCPU, 1GB RAM, Boot 50GB, VPU 10) + Tailscale NSG
# - node-worker-amd2 : VM.Standard.E2.1.Micro (1/8 OCPU, 1GB RAM, Boot 50GB, VPU 10)
#
# CRITICAL (oci-gotchas.md 1장):
# 모든 인스턴스에 prevent_destroy = true 와
# ignore_changes = [source_details[0].source_id, metadata["user_data"], defined_tags, freeform_tags]
# 를 적용해 OS 이미지 갱신으로 인한 강제 재생성을 원천 차단한다.
# ---------------------------------------------------------------------------

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.tenancy_ocid
}

# 아키텍처별 Ubuntu LTS 이미지 조회 (var.arm_image_id / var.amd_image_id 미지정 시 사용)
data "oci_core_images" "ubuntu_arm" {
  compartment_id           = local.compartment_ocid
  operating_system         = "Canonical Ubuntu"
  operating_system_version = var.ubuntu_version
  shape                    = "VM.Standard.A1.Flex"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

data "oci_core_images" "ubuntu_amd" {
  compartment_id           = local.compartment_ocid
  operating_system         = "Canonical Ubuntu"
  operating_system_version = var.ubuntu_version
  shape                    = "VM.Standard.E2.1.Micro"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

locals {
  # 오사카 리전은 단일 AD 이므로 [0] 을 사용한다.
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  arm_image_id        = var.arm_image_id != "" ? var.arm_image_id : data.oci_core_images.ubuntu_arm.images[0].id
  amd_image_id        = var.amd_image_id != "" ? var.amd_image_id : data.oci_core_images.ubuntu_amd.images[0].id
}

# 1. 메인 ARM 노드 (Coolify, n8n/MCP, Vaultwarden, 웹/API)
resource "oci_core_instance" "node_main_arm" {
  availability_domain = local.availability_domain
  compartment_id      = local.compartment_ocid
  display_name        = "node-main-arm"
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = var.max_arm_ocpus
    memory_in_gbs = var.max_arm_memory_gb
  }

  source_details {
    source_type             = "image"
    source_id               = local.arm_image_id
    boot_volume_size_in_gbs = var.arm_boot_gb
    boot_volume_vpus_per_gb = 10
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.public_subnet.id
    assign_public_ip = true
    display_name     = "node-main-arm-vnic"
    hostname_label   = "node-main-arm"
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      source_details[0].source_id,
      metadata["user_data"],
      defined_tags,
      freeform_tags,
    ]
  }
}

# 2. 운영/네트워크 AMD 노드 (Tailscale Exit Node, Uptime Kuma)
resource "oci_core_instance" "node_ops_amd1" {
  availability_domain = local.availability_domain
  compartment_id      = local.compartment_ocid
  display_name        = "node-ops-amd1"
  shape               = "VM.Standard.E2.1.Micro"

  source_details {
    source_type             = "image"
    source_id               = local.amd_image_id
    boot_volume_size_in_gbs = var.amd1_boot_gb
    boot_volume_vpus_per_gb = 10
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.public_subnet.id
    assign_public_ip = true
    display_name     = "node-ops-amd1-vnic"
    hostname_label   = "node-ops-amd1"
    nsg_ids          = [oci_core_network_security_group.tailscale_exit_nsg.id]
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      source_details[0].source_id,
      metadata["user_data"],
      defined_tags,
      freeform_tags,
    ]
  }
}

# 3. 경량 워커 AMD 노드 (봇, 크롤러, 독립 실행 MCP 서버)
resource "oci_core_instance" "node_worker_amd2" {
  availability_domain = local.availability_domain
  compartment_id      = local.compartment_ocid
  display_name        = "node-worker-amd2"
  shape               = "VM.Standard.E2.1.Micro"

  source_details {
    source_type             = "image"
    source_id               = local.amd_image_id
    boot_volume_size_in_gbs = var.amd2_boot_gb
    boot_volume_vpus_per_gb = 10
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.public_subnet.id
    assign_public_ip = true
    display_name     = "node-worker-amd2-vnic"
    hostname_label   = "node-worker-amd2"
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
  }

  lifecycle {
    prevent_destroy = true
    ignore_changes = [
      source_details[0].source_id,
      metadata["user_data"],
      defined_tags,
      freeform_tags,
    ]
  }
}

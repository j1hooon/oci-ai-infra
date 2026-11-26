data "oci_core_images" "ubuntu_arm" {
  compartment_id           = var.compartment_ocid
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = "VM.Standard.A1.Flex"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

data "oci_core_images" "ubuntu_amd" {
  compartment_id           = var.compartment_ocid
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = "VM.Standard.E2.1.Micro"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

# Main Server: Arm Ampere A1 (2 OCPU / 12 GB / 150 GB) in Private Subnet
resource "oci_core_instance" "arm_main" {
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  compartment_id      = var.compartment_ocid
  display_name        = "${var.project_name}-arm-main"
  shape               = "VM.Standard.A1.Flex"

  shape_config {
    ocpus         = var.arm_ocpus
    memory_in_gbs = var.arm_memory_in_gbs
  }

  source_details {
    source_type             = "image"
    source_id               = data.oci_core_images.ubuntu_arm.images[0].id
    boot_volume_size_in_gbs = var.arm_boot_volume_gb
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.private_subnet.id
    assign_public_ip = false
    display_name     = "${var.project_name}-arm-vnic"
    nsg_ids          = [oci_core_network_security_group.private_arm.id]
  }

  metadata = {
    ssh_authorized_keys = file(pathexpand(var.ssh_public_key_path))
    user_data = base64encode(templatefile("${path.module}/cloud-init/arm-main.yaml", {
      swap_size_gb = var.arm_swap_size_gb
    }))
  }

  # Enable Bastion plugin on Oracle Cloud Agent for Managed SSH sessions
  agent_config {
    are_all_plugins_disabled = false
    is_management_disabled   = false
    is_monitoring_disabled   = false

    plugins_config {
      name          = "Bastion"
      desired_state = "ENABLED"
    }
  }

  # Prevent unintended VM destruction when Canonical publishes newer Ubuntu 24.04 images
  # or when cloud-init templates are tweaked post-provisioning.
  lifecycle {
    ignore_changes = [
      source_details[0].source_id,
      metadata["user_data"],
    ]
  }
}

# Auxiliary Server: AMD Micro (1/8 OCPU / 1 GB / 50 GB) in Public Subnet
resource "oci_core_instance" "amd_public" {
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  compartment_id      = var.compartment_ocid
  display_name        = "${var.project_name}-amd-public"
  shape               = "VM.Standard.E2.1.Micro"

  source_details {
    source_type             = "image"
    source_id               = data.oci_core_images.ubuntu_amd.images[0].id
    boot_volume_size_in_gbs = var.amd_boot_volume_gb
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.public_subnet.id
    assign_public_ip = true
    display_name     = "${var.project_name}-amd-vnic"
    nsg_ids          = [oci_core_network_security_group.public_amd.id]
  }

  metadata = {
    ssh_authorized_keys = file(pathexpand(var.ssh_public_key_path))
    user_data = base64encode(templatefile("${path.module}/cloud-init/amd-public.yaml", {
      swap_size_gb = var.amd_swap_size_gb
    }))
  }

  lifecycle {
    ignore_changes = [
      source_details[0].source_id,
      metadata["user_data"],
    ]
  }
}

# ---------------------------------------------------------
# Always Free Boot Volume Backup Policy (max 4 retained <= 5 free limit)
# ---------------------------------------------------------
resource "oci_core_volume_backup_policy" "always_free_weekly" {
  count          = var.enable_boot_volume_backup ? 1 : 0
  compartment_id = var.compartment_ocid
  display_name   = "${var.project_name}-always-free-weekly"

  schedules {
    backup_type       = "INCREMENTAL"
    period            = "ONE_WEEK"
    offset_type       = "STRUCTURED"
    day_of_week       = "SUNDAY"
    hour_of_day       = 3
    time_zone         = "REGIONAL_DATA_CENTER_TIME"
    retention_seconds = 2419200 # 28 days -> keeps up to 4 backups (within 5 Always Free limit)
  }
}

resource "oci_core_volume_backup_policy_assignment" "arm_boot_backup" {
  count     = var.enable_boot_volume_backup ? 1 : 0
  asset_id  = oci_core_instance.arm_main.boot_volume_id
  policy_id = oci_core_volume_backup_policy.always_free_weekly[0].id
}

# ---------------------------------------------------------
# 1. Network Load Balancer NSG (Public Internet -> NLB -> Private Arm)
# ---------------------------------------------------------
resource "oci_core_network_security_group" "lb" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.project_name}-nsg-lb"
}

resource "oci_core_network_security_group_security_rule" "lb_ingress_http" {
  network_security_group_id = oci_core_network_security_group.lb.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 80
      max = 80
    }
  }
}

resource "oci_core_network_security_group_security_rule" "lb_ingress_https" {
  network_security_group_id = oci_core_network_security_group.lb.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = "0.0.0.0/0"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}

resource "oci_core_network_security_group_security_rule" "lb_egress_to_arm_http" {
  network_security_group_id = oci_core_network_security_group.lb.id
  direction                 = "EGRESS"
  protocol                  = "6" # TCP
  destination               = oci_core_network_security_group.private_arm.id
  destination_type          = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = 80
      max = 80
    }
  }
}

resource "oci_core_network_security_group_security_rule" "lb_egress_to_arm_https" {
  network_security_group_id = oci_core_network_security_group.lb.id
  direction                 = "EGRESS"
  protocol                  = "6" # TCP
  destination               = oci_core_network_security_group.private_arm.id
  destination_type          = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}

# ---------------------------------------------------------
# 2. Public AMD Micro NSG (Uptime Kuma / Tailscale / Admin)
# ---------------------------------------------------------
resource "oci_core_network_security_group" "public_amd" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.project_name}-nsg-public-amd"
}

resource "oci_core_network_security_group_security_rule" "amd_ingress_ssh" {
  network_security_group_id = oci_core_network_security_group.public_amd.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = var.admin_cidr
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 22
      max = 22
    }
  }
}

resource "oci_core_network_security_group_security_rule" "amd_ingress_uptime_kuma" {
  network_security_group_id = oci_core_network_security_group.public_amd.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = var.admin_cidr
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 3001
      max = 3001
    }
  }
}

resource "oci_core_network_security_group_security_rule" "amd_egress_all" {
  network_security_group_id = oci_core_network_security_group.public_amd.id
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
}

# ---------------------------------------------------------
# 3. Private Arm A1 NSG (No direct Internet ingress)
# ---------------------------------------------------------
resource "oci_core_network_security_group" "private_arm" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.main.id
  display_name   = "${var.project_name}-nsg-private-arm"
}

resource "oci_core_network_security_group_security_rule" "arm_ingress_from_lb_http" {
  network_security_group_id = oci_core_network_security_group.private_arm.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = oci_core_network_security_group.lb.id
  source_type               = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = 80
      max = 80
    }
  }
}

resource "oci_core_network_security_group_security_rule" "arm_ingress_from_lb_https" {
  network_security_group_id = oci_core_network_security_group.private_arm.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = oci_core_network_security_group.lb.id
  source_type               = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}

# Allow SSH from within Private Subnet (required for OCI Bastion private endpoint)
resource "oci_core_network_security_group_security_rule" "arm_ingress_bastion_ssh" {
  network_security_group_id = oci_core_network_security_group.private_arm.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = var.private_subnet_cidr
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 22
      max = 22
    }
  }
}

# Allow internal health checks from Public AMD (Uptime Kuma)
resource "oci_core_network_security_group_security_rule" "arm_ingress_from_amd_http" {
  network_security_group_id = oci_core_network_security_group.private_arm.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = oci_core_network_security_group.public_amd.id
  source_type               = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = 80
      max = 80
    }
  }
}

resource "oci_core_network_security_group_security_rule" "arm_ingress_from_amd_https" {
  network_security_group_id = oci_core_network_security_group.private_arm.id
  direction                 = "INGRESS"
  protocol                  = "6" # TCP
  source                    = oci_core_network_security_group.public_amd.id
  source_type               = "NETWORK_SECURITY_GROUP"
  tcp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}

# Outbound via NAT Gateway (apt, Docker Hub, LLM APIs, Telegram alerts)
resource "oci_core_network_security_group_security_rule" "arm_egress_all" {
  network_security_group_id = oci_core_network_security_group.private_arm.id
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
}

# Managed OCI Bastion (Free, 0 GB boot volume) targeting Private Subnet
resource "oci_bastion_bastion" "main" {
  bastion_type                 = "STANDARD"
  compartment_id               = var.compartment_ocid
  target_subnet_id             = oci_core_subnet.private_subnet.id
  name                         = replace("${var.project_name}-bastion", "_", "-")
  client_cidr_block_allow_list = [var.admin_cidr]
  max_session_ttl_in_seconds   = 10800 # 3 hours
}

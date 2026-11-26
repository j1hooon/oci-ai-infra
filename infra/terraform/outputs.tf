output "load_balancer_public_ip" {
  description = "Public IP address of the Always Free 10 Mbps Flexible Load Balancer"
  value       = oci_load_balancer_load_balancer.main.ip_address_details[0].ip_address
}

output "amd_public_ip" {
  description = "Public IP address of the AMD Micro VM (Public Subnet)"
  value       = oci_core_instance.amd_public.public_ip
}

output "arm_private_ip" {
  description = "Private IP address of the Arm A1 VM (Private Subnet)"
  value       = oci_core_instance.arm_main.private_ip
}

output "arm_instance_ocid" {
  description = "OCID of the Arm A1 VM (needed when creating OCI Bastion Managed SSH sessions)"
  value       = oci_core_instance.arm_main.id
}

output "bastion_ocid" {
  description = "OCID of the Managed OCI Bastion"
  value       = oci_bastion_bastion.main.id
}

output "load_balancer_public_ip" {
  description = "Public IP address of the Always Free Flexible Network Load Balancer"
  value = [
    for ip in oci_network_load_balancer_network_load_balancer.main.ip_addresses :
    ip.ip_address if ip.is_public
  ][0]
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

output "arm_boot_volume_id" {
  description = "Boot Volume OCID of the Arm A1 VM"
  value       = oci_core_instance.arm_main.boot_volume_id
}

output "bastion_ocid" {
  description = "OCID of the Managed OCI Bastion"
  value       = oci_bastion_bastion.main.id
}

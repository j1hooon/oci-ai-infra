# ---------------------------------------------------------------------------
# 배포 결과 출력 (Public IP, SSH 접속 명령어, 백업 버킷 정보)
# ---------------------------------------------------------------------------

output "availability_domain" {
  description = "배포된 오사카 Availability Domain."
  value       = local.availability_domain
}

output "node_main_arm_public_ip" {
  description = "node-main-arm (A1.Flex) Public IP."
  value       = oci_core_instance.node_main_arm.public_ip
}

output "node_ops_amd1_public_ip" {
  description = "node-ops-amd1 (E2.1.Micro) Public IP."
  value       = oci_core_instance.node_ops_amd1.public_ip
}

output "node_worker_amd2_public_ip" {
  description = "node-worker-amd2 (E2.1.Micro) Public IP."
  value       = oci_core_instance.node_worker_amd2.public_ip
}

output "node_public_ips" {
  description = "전체 3노드 Public IP 맵."
  value = {
    node-main-arm    = oci_core_instance.node_main_arm.public_ip
    node-ops-amd1    = oci_core_instance.node_ops_amd1.public_ip
    node-worker-amd2 = oci_core_instance.node_worker_amd2.public_ip
  }
}

output "ssh_commands" {
  description = "각 노드 SSH 접속 명령어 (Canonical Ubuntu 기본 사용자: ubuntu)."
  value = {
    node-main-arm    = "ssh ubuntu@${oci_core_instance.node_main_arm.public_ip}"
    node-ops-amd1    = "ssh ubuntu@${oci_core_instance.node_ops_amd1.public_ip}"
    node-worker-amd2 = "ssh ubuntu@${oci_core_instance.node_worker_amd2.public_ip}"
  }
}

output "coolify_ssh_tunnel_command" {
  description = "Phase 3 Coolify UI(8000) 초기 접속용 SSH 포트 포워딩 명령어."
  value       = "ssh -L 8000:localhost:8000 ubuntu@${oci_core_instance.node_main_arm.public_ip}"
}

output "backup_bucket_name" {
  description = "암호화 백업용 Object Storage 버킷 이름."
  value       = oci_objectstorage_bucket.backup.name
}

output "object_storage_namespace" {
  description = "OCI Object Storage 네임스페이스."
  value       = data.oci_objectstorage_namespace.ns.namespace
}

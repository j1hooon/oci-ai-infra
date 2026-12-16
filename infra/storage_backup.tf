# ---------------------------------------------------------------------------
# 암호화 백업용 Object Storage 버킷 + 자동 만료 Lifecycle Policy
#
# 한도 근거 (docs/knowledge/free-tier-limits.md 2장):
# - Always Free 전용(합계 20GB) / PAYG(Standard 10GB) 모두 안전하도록 Standard 10GB 이내로 운영한다.
# - versioning / auto_tiering 비활성화로 예기치 않은 용량 증가 및 티어 전환 비용을 차단한다.
# ---------------------------------------------------------------------------

data "oci_objectstorage_namespace" "ns" {
  compartment_id = local.compartment_ocid
}

resource "oci_objectstorage_bucket" "backup" {
  compartment_id = local.compartment_ocid
  namespace      = data.oci_objectstorage_namespace.ns.namespace
  name           = var.backup_bucket_name
  access_type    = "NoPublicAccess"
  storage_tier   = "Standard"
  versioning     = "Disabled"
  auto_tiering   = "Disabled"

  lifecycle {
    prevent_destroy = true
  }
}

resource "oci_objectstorage_object_lifecycle_policy" "backup_retention" {
  namespace = data.oci_objectstorage_namespace.ns.namespace
  bucket    = oci_objectstorage_bucket.backup.name

  # 독립 암호화 아카이브(archives/)만 30일 후 자동 삭제한다.
  # restic/ 저장소는 config·keys·초기 팩 파일이 유지되어야 하므로 주 1회 `restic forget --prune`으로만 정리한다.
  rules {
    name        = "delete-expired-backups"
    action      = "DELETE"
    is_enabled  = true
    target      = "objects"
    time_amount = tostring(var.backup_retention_days)
    time_unit   = "DAYS"

    object_name_filter {
      inclusion_prefixes = ["archives/"]
    }
  }

  # 실패한 멀티파트 업로드 잔여 조각 자동 정리
  rules {
    name        = "abort-incomplete-multipart-uploads"
    action      = "ABORT"
    is_enabled  = true
    target      = "multipart-uploads"
    time_amount = "1"
    time_unit   = "DAYS"
  }
}

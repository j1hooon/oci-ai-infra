# ---------------------------------------------------------------------------
# 선택적 월 $1 예산 알림 (AGENTS.md 2.1)
# 콘솔에 free-tier-alert 가 이미 활성이므로 var.create_budget 기본값은 false 다.
# ---------------------------------------------------------------------------

resource "oci_budget_budget" "free_tier_guard" {
  count = var.create_budget ? 1 : 0

  # OCI Budget 리소스는 루트 컴파트먼트(tenancy_ocid)에 생성해야 한다.
  compartment_id = var.tenancy_ocid
  amount         = var.budget_amount
  display_name   = "${var.project_prefix}-free-tier-budget"
  description    = "Always Free guard budget ($1/month)."
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [local.compartment_ocid]
}

resource "oci_budget_alert_rule" "free_tier_alert" {
  count = var.create_budget ? 1 : 0

  budget_id      = oci_budget_budget.free_tier_guard[0].id
  display_name   = "${var.project_prefix}-free-tier-alert-rule"
  description    = "Alert when actual monthly spend reaches 50% of $1 guard budget."
  threshold      = 50
  threshold_type = "PERCENTAGE"
  type           = "ACTUAL"
  recipients     = var.budget_alert_email
  message        = "OCI Always Free 경고: ap-osaka-1 리전에서 실제 과금이 감지되었습니다."
}

# 표준 명령어 (AGENTS.md 0장). 탭 들여쓰기 필수.
INFRA := infra
PLAN  := tfplan.binary

.PHONY: help verify verify-strict fmt init validate plan apply

help:
	@echo "make verify         정적 가드레일 검사"
	@echo "make verify-strict  도구 누락/plan 없음도 실패 처리"
	@echo "make fmt            terraform fmt -recursive"
	@echo "make init           terraform init"
	@echo "make plan           plan -> tfplan.json -> 한도/파괴 검사 (읽기 전용)"
	@echo "make apply          [사람 승인 필수] plan 검사 통과 후 apply"

verify:
	@bash scripts/verify.sh

verify-strict:
	@bash scripts/verify.sh --strict

fmt:
	terraform -chdir=$(INFRA) fmt -recursive

init:
	terraform -chdir=$(INFRA) init

validate: init
	terraform -chdir=$(INFRA) validate

# 읽기 전용: 상태를 바꾸지 않는다. tfplan.* 는 .gitignore 대상.
plan:
	terraform -chdir=$(INFRA) plan -out=$(PLAN)
	terraform -chdir=$(INFRA) show -json $(PLAN) > $(INFRA)/tfplan.json
	@bash scripts/verify.sh --plan $(INFRA)/tfplan.json

# 변경 작업: AGENTS.md 2.4 — 사용자 명시적 승인 후에만 실행.
# 검사에 실패하면(destroy/한도 초과) apply 로 진행하지 않는다.
# --no-docker: Docker 는 서버에만 설치하는 로컬(Windows) 환경에서도 apply 가 막히지 않도록 compose 검사만 생략한다.
apply:
	@test -f $(INFRA)/$(PLAN) || { echo "먼저 'make plan' 을 실행하세요"; exit 1; }
	@bash scripts/verify.sh --strict --no-docker --plan $(INFRA)/tfplan.json
	terraform -chdir=$(INFRA) apply $(PLAN)

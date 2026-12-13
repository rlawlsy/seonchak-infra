# AI 작업 지침 (이 저장소에서 AI 에이전트가 따르는 규칙)

## 목표와 범위
- 서비스: 학생회 행사 선착순 신청 "선착". 우선순위 1 성능·확장, 2 가용성.
- 수치 목표는 `docs/REPORT.md` 1.3을 기준으로 한다. 목표를 바꾸려면 사람에게 먼저 묻는다.

## 통과 조건 (코드를 바꿀 때마다)
1. `terraform fmt -check -recursive`, `terraform validate` 통과
2. `tflint` 경고 0, `trivy config` MEDIUM 이상 0건. 못 고치는 항목은 `#trivy:ignore:<ID>` 위에 이유를 한 줄로 적는다.
3. `conftest verify -p terraform/policy` 통과. plan이 있으면 `conftest test plan.json`도 통과.
4. 앱을 고치면 로컬 Postgres·Redis 컨테이너로 신청·중복·매진을 확인한다.
5. CI에 쓰는 도구와 액션은 전부 버전을 고정하고, 로컬에서 같은 버전으로 먼저 돌려 본다(`latest`·`master` 금지).

## 금지
- API 키, 비밀번호, tfvars 실제 값, tfstate를 대화·커밋·리포트·캡처에 넣지 않는다. 시크릿 값이 필요한 확인은 앞 4자와 길이만 출력한다.
- 계정 번호, IP는 증빙에 남기기 전에 가린다.
- `terraform apply`는 저장된 plan 파일로만 하고, 그 전에 plan 요약과 정책 검사 결과를 남긴다. `-auto-approve` 금지.
- 콘솔에서 자원을 손으로 만들지 않는다(예외는 Terraform 실행용 IAM 사용자뿐).
- 실제 공격 도구, 타인 시스템 대상 시험, 실제 개인정보 금지. 시나리오의 "외부"는 본인 ALB로 한다.

## 기록
- 측정 원본은 `tmp/`(커밋 안 함)에 두고, 리포트에 쓰는 요약과 캡처는 `evidence/`·`scenarios/`로 옮긴다.
- AI가 틀린 것을 발견하면 바로 `ai-log.md`에 적는다(무엇이 틀렸고, 어떻게 알았고, 어떻게 고쳤는지).

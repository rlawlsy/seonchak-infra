# AI 활용 기록

## 1. 쓴 도구와 방식
- **도구**: Claude Code(에이전트형, VS Code 확장). 모델 Claude Opus 5.5.
- **역할 나눔**
  - 사람(나): 주제·우선순위·클라우드 결정, AWS 계정·IAM 키 발급(키는 AI에게 보여 주지 않고 `aws configure`에 직접 입력), 플랜 업그레이드와 지출 한도($20) 설정, 콘솔 화면 확인, 결과 검토.
  - AI: 앱·Terraform·정책·CI·부하 스크립트 초안, 정적 분석 실행과 조치, 배포·측정 실행, 리포트 초안.
- **사전 지침**: 작업 규칙을 `CLAUDE.md`에 적었다. 통과 조건(fmt·validate·tflint·trivy·conftest), 금지 사항(시크릿을 대화에 넣지 않기, 저장된 plan으로만 apply, 콘솔 수동 생성 금지), 기록 방법을 담았다. 수치 목표는 리포트 1.3에 먼저 정해 두고 그 기준으로 측정하게 했다.
- **실행 승인**: 에이전트는 명령을 실행하기 전에 내용을 보여 주었다. `terraform apply`는 plan 요약(`evidence/policy/plan-before.txt`)과 Conftest 결과를 확인한 뒤 저장된 plan 파일로만 실행했다.

## 2. AI에게 맡긴 일과 확인 방법
| 맡긴 일 | 확인 방법 | 결과 |
|---|---|---|
| Node.js 신청 API | 로컬 Docker Postgres·Redis로 신청·중복·매진·캐시 HIT를 curl로 확인 | 통과 |
| Terraform 전체(71개 자원) | fmt, validate, tflint, Trivy, plan 검토, 실제 apply와 destroy 후 재생성 | ⟦TBD⟧ |
| Trivy 지적 7건 조치 | 고친 1건(RDS IAM 인증)과 예외 6건의 사유를 하나씩 읽고 동의 여부 판단 | 0건 |
| Conftest 정책 4종 | 단위 테스트 9개 + 일부러 m5.2xlarge로 plan을 만들어 실제로 막히는지 확인 | 막힘 확인 |
| k6 부하·장애 스크립트 | 결과 CSV를 직접 집계(`scripts/error_window.py`)하고 CloudWatch 지표와 대조 | ⟦TBD⟧ |
| 리포트·포스트모템 초안 | 타임라인과 수치는 원본 로그(`scenarios/`, `evidence/`)에서 다시 맞춤 | ⟦TBD⟧ |

## 3. AI가 틀린 사례
### 사례 1. 계정 제약을 확인하지 않고 리전을 서울로 정했다
- **틀린 것**: AI는 사용자 위치만 보고 `ap-northeast-2`(서울)로 모든 코드를 썼다. 그런데 새로 만든 AWS 계정은 "프로젝트" 계정이었다. 이 계정은 조직의 서비스 제어 정책(SCP)으로 배정 리전(시드니)과 us-east-1·us-west-2만 쓸 수 있다.
- **알게 된 방법**: `terraform plan`이 `ec2:DescribeAvailabilityZones ... explicit deny in a service control policy`로 실패했다. AI는 처음에 "계정 활성화 지연"이나 "무료 플랜 제한"으로 추측해 유료 플랜 업그레이드를 권했다. 업그레이드 뒤에도 같은 오류가 났고, 내가 EC2 콘솔을 열어 보니 "프로젝트가 아시아 태평양(시드니)에 할당됨"이라는 안내가 떴다.
- **고친 것**: 리전 변수를 `ap-southeast-2`로 바꾸고 CLI로 시드니에서 EC2·RDS·ElastiCache·ELB·Secrets Manager 권한을 하나씩 확인했다. AI는 "고급 기능 활성화"도 해결책으로 제시했다. 하지만 문서를 확인해 보니 되돌릴 수 없고 지출 한도가 사라져서 하지 않았다.
- **교훈**: 오류 메시지가 가리키는 정책의 실제 내용(어떤 리전·행동을 막는지)을 확인하기 전에 원인을 추측하지 말 것.

### 사례 2. VPC 흐름 로그 필터가 공개 서브넷까지 잡을 뻔했다
- **틀린 것**: "앱 서버의 비정상 아웃바운드" 경보 필터를 AI가 `src="10.20.1*"`로 썼다. 앱 서브넷(10.20.10.0/24, 10.20.11.0/24)만 잡으려던 것이다. 하지만 이 패턴은 공개 서브넷 10.20.1.0/24(NAT가 있는 곳)도 포함한다.
- **알게 된 방법**: `network.tf`의 `cidrsubnet` 계산 결과(공개 0·1, 앱 10·11, 데이터 20·21)와 필터를 대조하다 발견했다.
- **고친 것**: 앱 서브넷 CIDR에서 패턴을 자동 생성하게 바꿨다(`src=10.20.10.* || src=10.20.11.*`).

### 사례 3. Windows 환경을 고려하지 않은 실행 오류
- **틀린 것**: (1) 가격 조회 스크립트가 `subprocess`로 `aws`를 불렀는데, Windows에서는 `aws.cmd`라 모든 항목이 "파일을 찾을 수 없음"이 됐다. 결과 파일에는 오류 문자열만 들어 있었다. (2) tflint를 Docker로 돌릴 때 `--init`으로 받은 플러그인이 일회용 컨테이너와 함께 사라져 "Plugin aws not found"가 났다. (3) git의 `autocrlf` 때문에 `user_data` 셸 스크립트가 CRLF로 바뀌면 리눅스에서 실행되지 않을 위험이 있었다.
- **알게 된 방법**: (1)은 결과 JSON을 직접 열어 봤고, (2)는 도구 출력, (3)은 커밋할 때 나온 LF→CRLF 경고를 보고 알았다.
- **고친 것**: `shutil.which("aws")` 사용, `TFLINT_PLUGIN_DIR`를 마운트한 폴더로 지정, `.gitattributes`로 LF 고정.

⟦MORE⟧

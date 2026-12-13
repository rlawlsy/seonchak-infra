# 선착(Seonchak): 학생회 행사 선착순 신청 서비스 인프라

인프라 설계 및 구축 최종 과제 · 32211157 김진영 · 2026-12-13

> 이 문서는 `docs/REPORT.md`이며 `docs/REPORT.pdf`와 내용이 같습니다. 근거 파일 경로는 저장소 기준입니다. 공개 저장소: https://github.com/rlawlsy/seonchak-infra
>
> **리전 안내**: AWS 계정(신규 "프로젝트" 계정)의 조직 정책이 ap-southeast-2(시드니)만 허용해 시드니에 배포했습니다(ai-log 사례 1). 모든 시각은 KST, CloudWatch 그래프 축은 UTC입니다.

## 1. 서비스와 요구사항

### 1.1 문제와 사용자
단과대학 학생회는 체육대회 리그, 축제 부스, 농촌봉사활동처럼 **정원이 정해진 행사**를 자주 엽니다. 지금은 구글 폼으로 받고 사람이 마감 시각과 인원을 세는데, 오픈 직후 폼이 느려지거나 정원을 넘겨 받은 뒤 개별 연락으로 취소하는 일이 생깁니다. 이 서비스는 그 일을 대신합니다.

- **고객**: 단과대학 학생회(운영자). **사용자**: 그 단과대학 재학생(학번으로 신청).
- **핵심 기능**: 행사 목록·남은 자리 조회, 학번 1인 1회 선착순 신청, 정원 초과 차단, 운영자 초기화.
- **실제 개인정보는 쓰지 않습니다.** 시험 데이터는 무작위 8자리 숫자 학번입니다.

### 1.2 우선순위와 트레이드오프
| 순위 | 항목 | 이유 |
|---|---|---|
| 1 | **성능·확장** | 오픈 시각 1~2분에 요청이 몰리고, 그때 느리면 "먼저 누른 사람이 떨어지는" 불공정이 생깁니다. |
| 2 | **가용성** | 신청 창이 열린 동안 멈추면 공지를 다시 내야 하고 신뢰를 잃습니다. 다만 결제·재난 서비스만큼 치명적이지는 않습니다. |
| 3 | 보안·규제 | 학번 외 민감 정보가 없어 기본 통제(망 분리, 암호화, 최소 권한)만 둡니다. |
| 4 | 비용 효율 | 학생회 예산이 작아 중요하지만, 신청 창이 짧아 "행사 기간에만 켜는" 운영으로 풉니다(7장). |

**얻은 것과 양보한 것**: 성능을 위해 Redis 캐시와 좌석 선차감을 넣었고(복잡도·비용↑), 가용성을 위해 앱 2대, RDS Multi-AZ, Redis 복제본을 두었습니다(상시 비용 약 2배). 대신 NAT 게이트웨이는 1개만 두어 비용을 아꼈고(이 NAT는 SPOF지만 **요청 경로가 아니라 패키지 설치 경로**라 서비스는 멈추지 않음), 도메인이 없어 HTTPS를 양보했습니다(4.3).

### 1.3 수치 목표(SLO)와 규모 가정
| 구분 | 목표 | 측정 방법 |
|---|---|---|
| 처리량 | 피크 **300 RPS**에서 오류율 < 1% | k6 `tests/rush.js` |
| 지연 | 목록 조회 p95 < **300 ms**, 신청 p95 < **500 ms** | k6, ALB `TargetResponseTime` p95 |
| 정합성 | 정원 초과 신청 **0건**, 중복 신청 0건 | DB 집계(`registrations` vs `capacity`) |
| 가용성 SLO | 신청 기간 월 **99.9%** (30일 기준 43분 허용) | ALB 5xx 비율 경보 |
| 앱 1대 장애 | 오류가 **30초 안에** 사라짐 | k6 `tests/steady.js` 오류 구간 |
| DB 장애 | RTO **2분**, RPO **0**(AZ 장애, 동기 복제) | RDS 강제 페일오버 |
| 데이터 손상 | RPO **5분**, RTO **30분**(시점 복구) | RDS PITR 복구 시험 |
| 비용 | 상시 운영 월 비용과 행사 기간 운영 비용을 비교, 학생 1인당 월 비용 산출 | 7장 |

**규모 산정**: 단과대학 재학생 **6,000명**, 인기 행사 오픈 순간 30%인 **1,800명**이 첫 1분에 들어온다고 가정합니다. 한 사람이 그 1분에 목록 새로고침 5회와 신청 1회를 하면 1,800 × 6 ÷ 60 = **약 180 RPS**입니다. 학기 초 여러 행사가 겹치거나 새로고침이 더 잦은 경우를 대비해 안전 계수 약 1.7을 곱해 **목표 300 RPS**로 잡았습니다. 요청 비율은 조회 80%, 신청 20%입니다.

## 2. 아키텍처

### 2.1 전체 구성도
```mermaid
flowchart LR
  U[학생 브라우저] -->|HTTP 80| ALB
  subgraph VPC["VPC 10.20.0.0/16 (ap-southeast-2)"]
    subgraph PUB["공개 서브넷 x2 AZ"]
      ALB[ALB<br/>접근 로그→S3]
      NAT[NAT GW x1]
    end
    subgraph APP["앱 서브넷 x2 AZ (공인 IP 없음)"]
      A1[EC2 앱 a<br/>Node.js]
      A2[EC2 앱 c<br/>Node.js]
      ASG[[ASG 2~4대<br/>CPU 50% 목표 추적]]
    end
    subgraph DATA["데이터 서브넷 x2 AZ (인터넷 경로 없음)"]
      RDS[(RDS PostgreSQL 16<br/>Multi-AZ 주/대기)]
      RC[(ElastiCache Redis 7.1<br/>주 + 복제본)]
    end
  end
  ALB --> A1 & A2
  A1 & A2 -->|5432 TLS| RDS
  A1 & A2 -->|6379 TLS| RC
  A1 & A2 -.->|443만| NAT -.-> I[(dnf/npm, AWS API)]
  SM[Secrets Manager<br/>DB 비밀번호·관리자 토큰] -.-> A1 & A2
  CW[CloudWatch<br/>대시보드·경보·흐름 로그] -.-> SNS[SNS 이메일]
  SSM[SSM 세션 매니저] -.->|SSH 대신| A1
```

| 계층 | 자원(Terraform 파일) | 이중화 |
|---|---|---|
| 진입 | ALB, 타깃 그룹, 리스너, 접근 로그 S3(`alb.tf`) | ALB는 2개 AZ 서브넷에 걸침 |
| 앱 | 시작 템플릿, ASG, 목표 추적 정책(`compute.tf`) | 2개 AZ에 최소 2대, 장애 시 ASG가 교체 |
| 캐시·대기열 | ElastiCache 복제 그룹(`data.tf`) | 주+복제본, 자동 페일오버, Multi-AZ |
| DB | RDS PostgreSQL(`data.tf`) | Multi-AZ 동기 대기 복제본, 자동 백업 7일 |
| 네트워크 | VPC, 서브넷 3계층×2AZ, IGW, NAT, 라우팅(`network.tf`) | NAT만 1개(트레이드오프) |
| 보안 | 보안 그룹 체인, IAM 역할, Secrets Manager(`security.tf`) | — |
| 관측 | 대시보드, 경보 6개, SNS, 흐름 로그, 예산(`monitoring.tf`, `network.tf`) | — |

### 2.2 요청 처리 흐름
```mermaid
sequenceDiagram
  participant S as 학생
  participant L as ALB
  participant A as 앱(EC2)
  participant R as Redis
  participant D as RDS
  S->>L: GET /api/events
  L->>A: 라운드 로빈
  A->>R: GET cache:events
  alt 캐시 HIT (TTL 2초)
    R-->>A: 목록
  else MISS
    A->>D: SELECT events
    A->>R: SET cache:events EX 2
  end
  A-->>S: 200 (x-cache 헤더)
  S->>L: POST /api/events/1/register
  L->>A: 전달
  A->>R: DECR seats:1 (원자적 선차감)
  alt 남은 자리 < 0
    A->>R: INCR (되돌림)
    A-->>S: 409 SOLD_OUT (DB에 가지 않음)
  else 자리 있음
    A->>D: BEGIN → UPDATE remaining-1 WHERE remaining>0 → INSERT (UNIQUE event·student) → COMMIT
    A-->>S: 201 OK / 409 DUPLICATE(되돌림)
  end
```
Redis는 **앞단 거름망**이고 정합성의 최종 근거는 DB입니다. `remaining > 0` 조건부 UPDATE와 `UNIQUE(event_id, student_id)` 제약 덕분에 Redis가 죽어도 초과·중복 신청은 생기지 않으며, 앱은 Redis 장애 시 DB 경로로 그대로 동작합니다.

### 2.3 배포 흐름
```mermaid
flowchart LR
  D[코드 수정] --> P[git push]
  P --> CI{GitHub Actions<br/>fmt·validate·tflint<br/>trivy·conftest verify·gitleaks}
  CI -- 실패 --> D
  CI -- 통과 --> PL[로컬: scripts/plan-check.sh<br/>plan → JSON → Conftest]
  PL -- 정책 위반 --> D
  PL -- 통과 --> H[사람이 plan 확인]
  H --> AP[terraform apply tfplan]
  AP --> IR[ASG 인스턴스 새로 고침<br/>Rolling, 최소 50% 정상]
```
앱 코드는 시작 템플릿 user_data에 gzip+base64로 들어갑니다. 코드나 설정이 바뀌면 시작 템플릿 버전이 오르고 ASG가 한 대씩 교체합니다(무중단).

### 2.4 SPOF 분석과 대안 비교
| 지점 | SPOF인가 | 조치 |
|---|---|---|
| 앱 서버 | 아니오 | 2개 AZ에 2대 이상, ELB 헬스 체크로 교체 |
| DB | 아니오 | Multi-AZ 동기 복제, 자동 페일오버(6.3에서 측정) |
| Redis | 아니오(그리고 필수도 아님) | 복제본 자동 페일오버 + 앱이 DB 경로로 우회 |
| ALB | 아니오 | AWS 관리형, 2개 AZ |
| NAT 게이트웨이 | **예** | 요청 경로가 아님. 죽으면 새 인스턴스 부트스트랩만 실패. `nat_per_az=true`로 AZ마다 둘 수 있음(월 약 $43 추가) |
| 리전 | 예 | 단과대 행사 서비스에 다중 리전은 과함. RDS 스냅샷으로 다른 리전 복구 가능 |

| 결정 | 고른 것 | 대안 | 이유 |
|---|---|---|---|
| 워크로드 | EC2 + ASG | EKS, ECS Fargate, Lambda | EKS는 컨트롤 플레인만 월 $73으로 예산 대비 과함. Lambda는 RDS 연결 폭주(오픈 순간) 관리에 RDS Proxy가 추가로 필요. EC2는 장애 주입(프로세스 정지)·측정이 가장 직접적 |
| DB | RDS PostgreSQL Multi-AZ | Aurora, EC2에 직접 설치 | Aurora 최소 비용이 더 크고, 직접 설치는 페일오버를 손으로 짜야 함 |
| 선착순 처리 | Redis DECR 선차감 + DB 조건부 UPDATE | DB 행 잠금만, SQS 대기열 | DB만 쓰면 한 행에 잠금이 몰림(5장 측정). SQS는 결과를 비동기로 알려야 해 UX가 복잡 |
| 캐시 TTL | 2초 | 캐시 없음, 30초 | 남은 자리 숫자가 2초 늦어도 신청 자체는 DB가 판정하므로 안전 |
| 접속 | SSM 세션 매니저 | 배스천 + SSH | 22번 포트·키 관리가 사라짐 |

## 3. 네트워크와 보안 설계

### 3.1 망 분리와 접근 경로
- **3계층 서브넷**: 공개(ALB·NAT) / 앱(공인 IP 없음, NAT로만 외부) / 데이터(라우팅 테이블에 인터넷 경로 자체가 없음).
- **보안 그룹 체인**: 인터넷 → ALB:80 → 앱:8080 → RDS:5432 / Redis:6379. 각 규칙은 CIDR이 아니라 **앞 계층 보안 그룹 ID**를 참조합니다. 기본 보안 그룹은 규칙을 모두 비웠습니다.
- **앱 아웃바운드**: 443(패키지·AWS API)과 DB·Redis 포트만. S4 대응에서 "전부 허용"을 이렇게 줄였습니다(8.2).
- **운영자 접속**: SSH 없음. IAM 권한이 있는 사람만 SSM 세션 매니저로 들어가며 접속 기록이 CloudTrail에 남습니다.

### 3.2 암호화와 시크릿
| 대상 | 저장 | 전송 |
|---|---|---|
| RDS | `storage_encrypted` (KMS) | `rds.force_ssl=1`, 앱은 TLS로만 접속 |
| Redis | `at_rest_encryption_enabled` | `transit_encryption_enabled` (rediss://) |
| EBS | gp3 암호화 | — |
| S3(ALB 로그) | SSE-S3, 공개 차단, 버전 관리, 30일 만료 | `aws:SecureTransport=false` 거부 |

- **DB 비밀번호**는 Terraform이 만들지 않습니다. `manage_master_user_password = true`로 RDS가 Secrets Manager에 직접 만들고 관리합니다.
- **관리자 토큰**은 `random_password`로 만들어 Secrets Manager에 저장합니다. `admin_token_version` 값을 올리면 새 토큰이 발급됩니다(S4 대응에서 사용).
- 앱 서버는 시작할 때 `fetch-env.sh`가 **자기 시크릿 두 개만** 읽을 수 있는 IAM 정책으로 값을 받아 `/run`(메모리)에 둡니다.
- IMDSv2를 강제해(`http_tokens=required`, hop limit 1) SSRF로 인스턴스 자격 증명을 빼 가는 경로를 막았습니다.
- 저장소에는 `terraform.tfvars.example`만 있고 `*.tfvars`, `*.tfstate`, `.terraform/`은 `.gitignore`에 있습니다. 커밋 이력 전체를 gitleaks로 검사합니다(4.3).

## 4. Terraform 구성과 재현

### 4.1 파일 구성
```
terraform/
├─ versions.tf      # 프로바이더 고정(aws ~> 6.0), default_tags(Project/Owner/ManagedBy)
├─ variables.tf     # 모든 조절값(대수, 헬스 체크, 캐시 스위치, S4 재현 스위치)
├─ outputs.tf       # ALB 주소, ASG·RDS·Redis 이름, 대시보드 URL(시크릿 값은 출력하지 않음)
├─ network.tf       # VPC, 서브넷 3계층×2AZ, NAT, 라우팅, 흐름 로그
├─ security.tf      # 보안 그룹 체인, IAM 역할(최소 권한), Secrets Manager
├─ alb.tf           # ALB, 타깃 그룹(헬스 체크), 접근 로그 S3 버킷
├─ compute.tf       # 시작 템플릿(IMDSv2, 암호화 EBS), ASG, 목표 추적 확장
├─ data.tf          # RDS PostgreSQL Multi-AZ, ElastiCache Redis 복제 그룹
├─ monitoring.tf    # 대시보드, 경보(5xx 비율·p95·비정상 타깃·DB CPU·비정상 아웃바운드), SNS, 예산
├─ templates/user_data.sh.tftpl
├─ policy/main.rego, main_test.rego   # Conftest 정책과 단위 테스트
└─ terraform.tfvars.example
```
콘솔에서 손으로 만든 자원은 **없습니다.** 예외는 Terraform을 실행하는 IAM 사용자(자격 증명 자체)뿐입니다.

### 4.2 재현 방법
```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # 이메일 등 실제 값 입력(커밋 안 됨)
terraform init
../scripts/plan-check.sh                       # plan → Conftest 정책 검사
terraform apply tfplan                         # 사람이 plan 확인 후
terraform output alb_url
terraform destroy                              # 끝나면 정리
```
**실제 재현 결과**(`evidence/repro/timeline.txt`): 측정을 마친 뒤 전체를 지우고 같은 코드로 다시 만들었습니다.

| 단계 | 시각 | 걸린 시간 | 결과 |
|---|---|---|---|
| destroy | 21:15:47 → 21:22:46 | 419초 | 71개 삭제 |
| plan + 정책 검사 | 21:22:46 → 21:23:19 | 약 30초 | 71개 추가 계획, Conftest 9/9 통과(`evidence/policy/conftest-final.txt`) |
| apply | 21:23:19 → 21:40:11 | 1,012초(약 17분) | 71개 추가, 오류 0건 |
| 서비스 확인 | 21:41:20 | apply 후 69초 | 대상 2개 healthy, `/readyz`·`/api/events` 200 |

코드나 콘솔을 손대지 않고 처음과 같은 71개 자원이 만들어졌습니다. 가장 오래 걸린 것은 RDS Multi-AZ와 ElastiCache 생성(각 10분 이상)으로, 처음부터 다시 세우는 RTO의 하한은 약 18분입니다. 따라서 데이터 손실 복구는 PITR(6장)로, 앱 장애 복구는 ASG 교체로 하고, 전체 재생성은 리전 단위 사고 같은 마지막 수단으로 둡니다.

**서비스 화면**: 아래는 AWS 자원을 정리한 뒤 **같은 `app/server.js`를 로컬(Docker의 PostgreSQL·Redis)에서 실행해** 찍은 화면입니다. AWS 환경에서의 동작은 위 재생성 확인과 5장 부하 시험(요청 8만여 건, 정원 초과 0건)으로 확인했습니다. 시험용 학번은 임의의 숫자입니다.

| 신청 성공 | 같은 학번 재신청 | 정원이 찬 행사 |
|---|---|---|
| ![신청 성공](../evidence/screens/app-2-registered.png) | ![중복 거절](../evidence/screens/app-3-duplicate.png) | ![마감](../evidence/screens/app-4-soldout.png) |

### 4.3 코드 점검: fmt·validate·정적 분석·Policy as Code·파이프라인
| 단계 | 도구 | 결과 | 근거 |
|---|---|---|---|
| 형식 | `terraform fmt -check -recursive` | 통과 | CI `fmt` 단계 |
| 문법 | `terraform validate` | `Success! The configuration is valid.` | CI `validate` 단계 |
| 린트 | TFLint 0.66.0 + aws ruleset 0.40.0 | 경고 0건 | `evidence/static/tflint.txt`(빈 출력 = 0건) |
| 보안 정적 분석 | Trivy 0.77.0 `trivy config` | **조치 전 7건 → 조치 후 0건** | `evidence/static/trivy-before.txt`, `trivy-after.txt` |
| 정책 단위 테스트 | Conftest 0.71.1 `verify` | 9개 통과 | `terraform/policy/main_test.rego` |
| plan 정책 검사 | Conftest `test plan.json` | 정상 plan 통과(경고 1), 위반 plan 차단 | `evidence/policy/conftest-*.txt` |
| 시크릿 | Gitleaks 8.30.1 (커밋 이력 전체) | 누출 0건(커밋 8개 전체, `no leaks found`) | `evidence/static/gitleaks.txt` |

**Trivy 7건의 조치 내역**(조치 전 결과: CRITICAL 2, HIGH 3, MEDIUM 2)
| ID | 심각도 | 내용 | 조치 |
|---|---|---|---|
| AWS-0176 | MEDIUM | RDS IAM 인증 꺼짐 | **조치**: `iam_database_authentication_enabled = true` |
| AWS-0177 | MEDIUM | RDS 삭제 보호 꺼짐 | **미조치(사유)**: 과제 요건인 destroy 후 재생성을 위해 끔. `db_deletion_protection` 변수로 분리해 운영에서는 true |
| AWS-0054 | CRITICAL | ALB 리스너가 HTTP | **미조치(사유)**: 도메인이 없어 ACM 인증서를 발급할 수 없음. 운영 전환 시 도메인+ACM+HTTP→HTTPS 리다이렉트(7장 위험 요소) |
| AWS-0104 | CRITICAL | 앱 아웃바운드 0.0.0.0/0 | **부분 조치**: S4 대응으로 "모든 포트"를 "443만"으로 줄임. dnf·npm 저장소 IP가 고정되지 않아 443은 남김(대안: 이그레스 프록시, VPC 엔드포인트) |
| AWS-0053 | HIGH | ALB가 인터넷에 공개 | **미조치(의도)**: 학생이 접속하는 공개 서비스 |
| AWS-0132 | HIGH | S3를 CMK로 암호화 안 함 | **미조치(제약)**: ALB 접근 로그 버킷은 SSE-S3만 지원 |
| AWS-0136 | HIGH | SNS를 CMK로 암호화 안 함 | **미조치(비용)**: AWS 관리형 키(`alias/aws/sns`)로 암호화함. 경보 내용에 개인정보가 없어 CMK 월 $1을 아낌 |

미조치 항목은 코드에 `#trivy:ignore:<ID>`와 사유 주석을 함께 달았습니다. 사유 없이 무시한 항목은 없습니다.

**Policy as Code(Conftest)**: `terraform/policy/main.rego`에 직접 정한 규칙 4종이 있습니다. ① 0.0.0.0/0에는 80/443만 열기(SSH 금지) ② 인스턴스 크기 상한(t3/t4g micro~medium) ③ RDS 암호화·비공개, Redis 전송 암호화 ④ IMDSv2 강제. 그리고 경고 1종으로 열린 아웃바운드를 알립니다. 일부러 `instance_type=m5.2xlarge`로 plan을 만들었더니 다음과 같이 막혔습니다.
```
FAIL - plan-bad.json - main - [SIZE-CAP] aws_launch_template.app: instance_type m5.2xlarge는 허용 목록 밖입니다
9 tests, 8 passed, 0 warnings, 1 failure, 0 exceptions
```
"개선 전" plan(S4 재현용으로 아웃바운드 전체 허용)에서는 경고가 떴습니다: `WARN ... [EGRESS-OPEN] aws_vpc_security_group_egress_rule.app_all[0]: 모든 아웃바운드가 열려 있습니다`.

**파이프라인**: `.github/workflows/iac-check.yml`은 push·PR마다 fmt → validate → tflint → trivy → conftest verify를 돌리고, 따로 gitleaks로 커밋 이력 전체를 검사합니다. plan과 apply는 자격 증명이 있는 로컬에서 `scripts/plan-check.sh`(plan → JSON → Conftest)를 거친 뒤 사람이 plan을 보고 실행합니다. 세 번째 실행(커밋 `11e1358`)에서 두 작업(terraform 6단계, secrets 1단계)이 모두 통과했습니다: https://github.com/rlawlsy/seonchak-infra/actions/runs/49109435863 (앞의 두 번은 액션 버전 오류와 tflint 설치 오류로 실패했고, 고친 과정은 `ai-log.md` 사례 6·6-2에 있습니다).

![GitHub Actions terraform 작업: fmt·validate·tflint·trivy·conftest 모두 통과](../evidence/screens/ci-terraform-job.png)

*공개 저장소의 CI 실행 화면(로그인 없이 보이는 화면). 같은 실행의 secrets(gitleaks) 작업도 통과했습니다.*

## 5. 성능: 부하 테스트와 병목 분석
### 5.1 방법
- 도구: k6 2.4.0(Docker), 시험 PC(서울) → ALB(시드니). 스크립트 `tests/rush.js`: 도착률을 PEAK/4 → PEAK/2 → PEAK로 40초씩 올리고 PEAK에서 40초 유지. 요청 비율은 목록 조회 80%, 신청 20%(무작위 학번).
- 비교: **개선 전**(`cache_enabled=false`, `redis_gate=false`: 모든 요청이 DB로) vs **개선 후**(목록 Redis 캐시 TTL 2초 + 좌석 Redis 선차감). 전환은 Terraform 변수와 롤링 교체로 했다.
- 사용자 체감 지연(k6)과 함께 **서버 처리 시간**(ALB `TargetResponseTime`), RDS·앱·Redis 지표를 CloudWatch에서 같은 구간으로 뽑았다(`tmp/server-metrics.txt` → 아래 표).

### 5.2 결과
| 구간 | 요청 수 | 평균 RPS | 오류율 | 체감 p95 (목록 / 신청) | 서버 p95 / p99 (1분 최대) | RDS CPU 최대 | DB 연결 최대 | 앱 CPU 최대 |
|---|---|---|---|---|---|---|---|---|
| 개선 전 PEAK 300 | 25,499 | 212 | 0 % | 222 / 227 ms | — | — | — | — |
| 개선 전 PEAK 1000 | 84,936 | 707 | 0 % | 223 / 226 ms | 4.7 / **66.0** ms | **24.7 %** | **40** | 12.3 % |
| 개선 후 PEAK 300 | 25,499 | 212 | 0 % | 220 / 222 ms | 8.5 / 27.6 ms(첫 1분, 캐시 예열) | 7.6 % | 4 | 4.8 % |
| 개선 후 PEAK 1000 | 84,626 | 704 | 0 % | 222 / 224 ms | 3.1 / **4.6** ms | **8.6 %** | **5** | 9.4 % |

- 캐시 적중률(개선 후, 앱 `/api/stats`): 서버 A **99.77 %**(44,012 / 44,113), 서버 B **99.73 %**(43,877 / 43,995).
- 목표 대비: 피크 300 RPS 오류율 0 % ✅, 목록 p95 222 ms < 300 ms ✅, 신청 p95 224 ms < 500 ms ✅. 1000 RPS(목표의 3.3배)에서도 오류 0 %.
- 정합성: 개선 전 시험이 끝난 뒤 DB 집계 `taken=1000`, `registrations=1000`(정원 합계 1,000석과 정확히 같음, 초과 0건). 개선 후 Redis 선차감에서도 `remaining > 0` 조건부 UPDATE와 UNIQUE 제약이 최종 판정을 하므로 초과·중복이 생길 수 없다.

![부하 시험 구간 서버 지표](../evidence/metrics/load-server.png)
*그래프 시간축은 UTC(KST−9). 11:37–11:41이 개선 전, 11:57–12:02가 개선 후.*

### 5.3 병목 분석
1. **체감 지연의 병목은 네트워크 거리다.** k6 최소 응답 시간이 196 ms, 중앙값 205 ms인데 서버 처리 p95는 3~5 ms다. 체감 지연의 **97 % 이상이 서울↔시드니 왕복 시간**이다. 리전이 계정 정책으로 시드니에 고정된 탓이다(ai-log 사례 1). 개선책은 서울 리전 이전(체감 약 10 ms대 예상) 또는 목록 응답을 CloudFront로 서울 엣지에 캐시하는 것이다. 신청(POST)은 캐시할 수 없어 리전 이전이 근본 해법이다.
2. **서버 쪽 병목 후보는 DB였다.** 개선 전에는 1000 RPS에서 RDS CPU가 24.7 %, 연결 40개(앱 2대 × 풀 20)까지 올랐고 서버 p99가 66 ms로 튀었다. db.t4g.micro(버스트형)는 크레딧이 떨어지면 기준 성능(약 10 %)으로 떨어지므로, 같은 추세라면 약 1,000~1,500 RPS에서 DB가 먼저 포화된다.
3. **개선 후**: 목록 요청의 99.7 %가 Redis에서 끝나 RDS CPU **24.7 → 8.6 %**, DB 연결 **40 → 5**, 서버 p99 **66 → 4.6 ms**. 남은 DB 부하는 신청(쓰기) 20 %뿐이다. 매진 뒤 신청은 Redis 선차감에서 409로 끝나 DB에 아예 닿지 않는다.
4. **시험 도구의 한계**: 1000 RPS에서 k6가 `dropped_iterations` 63~373건을 보고했다. 시험 PC가 VU(최대 1,500)를 더 만들지 못한 것으로, 서버 한계가 아니라 부하 발생기 한계다. 더 높은 부하는 같은 리전의 EC2에서 k6를 돌려야 정확하다.

## 6. 가용성: 페일오버, SLO, 백업·복구
### 6.1 SLI·SLO 정의
| SLI | 정의 | SLO | 경보 |
|---|---|---|---|
| 가용성 | 1 − (ALB 5xx + 타깃 5xx) / 전체 요청 | 신청 기간 월 99.9 % | `seonchak-alb-5xx-rate`: 1분 5xx 비율 > 1 %가 2분 연속 |
| 지연 | ALB `TargetResponseTime` p95 | < 300 ms | `seonchak-latency-p95` |
| 용량 | 정상 타깃 수 | ≥ 2 | `seonchak-unhealthy-hosts` |

### 6.2 측정 기간 달성 여부
- 20:35~21:20(KST) 동안 ALB가 처리한 요청 **234,970건** 중 ALB·타깃 5xx는 **0건**이었다. 서버 측 SLI로는 가용성 100 %, 서버 p95 최대 8.5 ms로 SLO를 달성했다.
- **하지만 사용자 측에서는 실패가 있었다.** S1 개선 전 구간에서 클라이언트는 5초 타임아웃 788건을 겪었는데, ALB 지표에는 5xx가 하나도 잡히지 않았다. 클라이언트가 먼저 연결을 끊으면 ALB는 이를 5xx가 아닌 460(client closed)으로 남기기 때문이다. 같은 구간을 k6 기준으로 보면 6분 성공률이 89.06 %였다. **교훈: 서버 5xx만으로는 "매달림"형 장애를 놓친다.** 지연 SLI(p99)와 합성 모니터링(CloudWatch Synthetics로 1분마다 실제 신청 흐름 호출)을 함께 SLO 판단에 써야 한다(10장).
- 오류 예산으로 환산하면, 99.9 %는 30일에 43분이다. 개선 전 구성에서 서버 1대 장애는 매번 약 2.5분 동안 요청의 절반을 잃게 하므로, 한 달에 장애가 몇 번만 나도 예산 상당 부분을 쓴다. 개선 후(11초)에는 같은 장애가 예산의 0.5 % 미만만 쓴다.

### 6.3 페일오버
| 장애 | 감지·전환 | 사용자 영향 | 목표 |
|---|---|---|---|
| 앱 1대 멈춤(개선 전) | ALB unhealthy 판정 +156 s, 2대 복귀 +328 s | 오류 150 s, 788건 | ≤ 30 s ❌ |
| 앱 1대 멈춤(개선 후) | ALB unhealthy 판정 ≤ +18 s, 2대 복귀 +128 s | 오류 **11 s**, 93건 | ≤ 30 s ✅ |
| RDS Multi-AZ 강제 페일오버 | RDS 이벤트: 시작 21:11:24 → 완료 21:12:08 (**44 s**), 주 DB AZ 전환 | 신청 API 오류 **70 s**(+11~+80 s), 113건 / 2,401건 | RTO ≤ 2 분 ✅, RPO 0(동기 복제) |

DB 페일오버 때 사용자 오류(70초)가 RDS 전환(44초)보다 긴 이유: 앱의 연결 풀이 죽은 연결을 오류가 난 뒤에야 버리고, DNS(엔드포인트 CNAME) 갱신을 기다리는 시간이 더해졌다. 개선책은 RDS Proxy(연결 유지·빠른 전환) 또는 풀에 `keepAlive`와 짧은 `connectionTimeoutMillis`, 쓰기 요청 1회 재시도다.

![S1 개선 후](../evidence/metrics/s1-after.png)
![DB 페일오버](../evidence/metrics/db-failover.png)

### 6.4 백업·복구 (RPO·RTO 실측)
- 방법: RDS 자동 백업(보존 7일)과 트랜잭션 로그로 "가장 최근 복구 가능 시점"에 새 DB를 만들었다(`scripts/pitr-drill.sh`). 복구본은 훈련용이라 Terraform 밖에서 CLI로 만들었고, 검증 후 바로 지웠다.
- 결과(`evidence/availability/pitr-meta.txt`): 요청 시각 20:35:58, 복구 가능 최근 시점 20:32:49 → **RPO 3분 9초**(목표 5분 ✅). 새 DB 사용 가능까지 **RTO 13분 18초**(798초, 목표 30분 ✅).
- 데이터 검증(`pitr-verify.txt`): 복구본에 행사 4건이 있고 신청은 0건이었다. 원본에는 그 뒤 부하 시험으로 쌓인 신청 1,000건이 있었다. 복구 시점(20:32:49)이 부하 시험(20:36~) 이전이므로 **정확히 그 시점의 상태로 돌아온 것**이고, 그 뒤 3분여의 데이터는 RPO 범위만큼 잃는다는 것을 보여 준다.
- 실제 운영 절차: 복구본을 확인한 뒤 앱의 `DB_HOST`를 바꾸거나(시작 템플릿 변수), 복구본을 원래 이름으로 바꾸는 방식으로 전환한다. 전환까지 포함한 실제 RTO는 약 20분으로 본다.

## 7. 비용과 상용화
### 7.1 월 비용 (시드니 온디맨드 단가, AWS Pricing API로 2026-12-13 조회)
단가 원본은 `evidence/cost/prices.json`, 계산은 730시간/월 기준입니다.

| 항목 | 월 USD |
|---|---|
| ALB 시간 요금 ($0.0252/h) | 18.40 |
| ALB LCU (평시 평균 1 LCU 가정, $0.008/LCU-h) | 5.84 |
| NAT 게이트웨이 1개 ($0.059/h) | 43.07 |
| NAT 처리 데이터 (월 10 GB 가정) | 0.59 |
| EC2 t3.small × 2 ($0.0264/h) | 38.54 |
| EBS gp3 8 GB × 2 | 1.54 |
| RDS db.t4g.micro Multi-AZ ($0.051/h) | 37.23 |
| RDS gp3 20 GB Multi-AZ | 5.52 |
| ElastiCache cache.t4g.micro × 2 ($0.024/h) | 35.04 |
| Secrets Manager 2개 | 0.80 |
| CloudWatch (경보 6, 대시보드, 상세 모니터링, 로그) | 9.80 |
| **합계 (상시 이중화)** | **약 196** |

- **사용자당 비용**: 단과대학 재학생 6,000명 기준 **월 $0.033(약 45원)/명**.
- **비용 구조의 특징**: 이중화 자체(EC2 2대, RDS Multi-AZ, Redis 복제본)가 약 $111로 절반을 넘고, 트래픽과 무관한 NAT 게이트웨이가 $43로 단일 항목 중 가장 큽니다.

### 7.2 운영 방식별 비교
| 방식 | 월 비용 | 1인당 | 얻는 것 / 잃는 것 |
|---|---|---|---|
| A. 상시 이중화(현재 구성) | 약 $196 | $0.033 | 언제든 신청 가능 / 대부분 시간에 노는 자원 |
| B. 평시 축소(ASG 1대·RDS Single-AZ·Redis 1노드), 신청 기간(월 192시간)만 이중화 | 약 $155 | $0.026 | 데이터 상시 유지 / ALB·NAT 고정비 때문에 절감 폭이 작음 |
| C. **신청 기간에만 전체 기동**(Terraform apply → 마감 후 스냅샷 남기고 destroy), 월 4회 × 48시간 | 약 **$50** | **$0.008** | 비용 75% 절감 / 기동 15~20분, 기동 실패 위험을 오픈 1시간 전 리허설로 관리 |

학생회는 행사 공지를 미리 내므로 **C**가 맞습니다. 이 과제에서 destroy 후 apply로 같은 환경이 다시 만들어지는 것을 확인했고(4.2), 그 재현성이 바로 이 운영 방식의 전제입니다.

### 7.3 차별점
- 구글 폼과 달리 **정원 초과·중복을 DB 제약으로 원천 차단**하고, 오픈 순간 부하를 Redis가 먼저 흡수합니다.
- 비용을 "행사 기간에만 켜는" 구조로 설계해, 학생회비(연 수백만 원 규모)로도 감당할 수 있는 월 $50 수준을 제시했습니다.
- 다른 단과대학이 같은 코드를 `project` 변수만 바꿔 따로 배포할 수 있습니다(멀티 테넌트 대신 테넌트별 스택이라 데이터가 섞이지 않음).

### 7.4 규모가 커질 때 바뀌는 점과 위험
| 규모 | 바뀌는 점 |
|---|---|
| 대학 전체(3만 명, 피크 약 1,500 RPS) | ASG 최대 대수 상향, RDS 인스턴스 상향과 읽기 복제본, 목록을 CloudFront로 캐시, NAT 대신 미리 구운 AMI+VPC 엔드포인트로 고정비 절감 |
| 여러 대학(SaaS) | 테넌트별 스택 대신 계정 분리(AWS Organizations)와 비용 태그별 청구, 도메인·HTTPS 필수, 개인정보 처리방침과 접근 기록 보존 |

위험 요소: ① HTTP만 쓰는 현재 구성은 학번이 평문으로 전송됩니다(도메인+ACM 필요). ② 봇·매크로 신청에는 대응하지 않습니다(WAF 속도 제한, CAPTCHA 필요). ③ 단일 리전이며, 이 계정은 리전이 시드니로 고정되어 한국 사용자 지연이 약 130 ms 늘어납니다. ④ NAT가 하나라 그 AZ가 죽으면 새 인스턴스 부트스트랩이 실패합니다.

## 8. 시나리오 대응
두 시나리오를 골랐다: **S1 장애**(필수 조건 S1/S4 중 하나)와 **S4 보안 사고**. 둘 다 "개선 전" 구성(약점을 Terraform 변수로 켠 상태)에서 재현하고, Terraform 변경으로 개선한 뒤 같은 방법으로 다시 재현해 수치를 비교했다. 원본 기록은 `scenarios/s1-failover/`, `scenarios/s4-secret-leak/`에 있다.

**시나리오 대응 흐름(공통)**
```mermaid
flowchart LR
  A[장애/사고 주입<br/>스크립트] --> B[감지<br/>경보·흐름 로그·ALB 로그·k6]
  B --> C[분석<br/>타임라인·원인]
  C --> D[격리·완화<br/>토큰 교체·경로 차단·대상 제외]
  D --> E[Terraform 변경<br/>plan → Conftest → 사람 확인 → apply]
  E --> F[롤링 교체<br/>ASG instance refresh]
  F --> G[같은 방법으로 재현<br/>전후 수치 비교]
  G --> H[포스트모템<br/>근본 원인·재발 방지]
```

### 8.1 S1 장애: 앱 서버 한 대 멈춤
### 상황 설정과 대응 목표
- **상황**: 신청 기간 새벽에 앱 서버 1대의 프로세스가 **응답 없이 멈춘다**(죽지 않고 매달림). 프로세스가 살아 있어 systemd는 재시작하지 않고, ALB가 헬스 체크로 알아채기 전까지 요청 절반이 그 서버로 간다.
- **재현**: k6로 초당 20건의 목록 조회를 6분간 보내면서, 60초째에 SSM으로 한 대의 node 프로세스에 `SIGSTOP`을 보낸다(`scripts/s1-freeze.sh`). 클라이언트 타임아웃은 5초.
- **대응 목표**: 서버 1대 장애 때 **오류가 30초 안에 사라질 것**(1.3절 SLO), 사람 개입 없이 대수가 복구될 것.
- **함께 측정**: RDS Multi-AZ 강제 페일오버 중 신청(쓰기) API의 오류 구간(`scripts/db-failover.sh`).

### 타임라인
#### 개선 전 (헬스 체크 30초 간격 × 5회, 타깃 해제 대기 300초)
| 시각(KST) | 경과 | 본 것 / 일어난 일 |
|---|---|---|
| 20:42:51 | 0 s | 인스턴스 i-0128…의 node 프로세스 정지 |
| 20:42:59 | +8 s | 첫 5초 타임아웃(그 서버로 간 요청) |
| 20:45:27 | +156 s | ALB가 타깃을 **unhealthy**로 판정 → 그 서버로 라우팅 중단 |
| 20:45:28 | +157 s | 마지막 타임아웃. 이후 오류 없음 |
| 20:47:14 | +263 s | ASG가 비정상 인스턴스 종료 시작(타깃 해제 대기 300초 진입), 새 인스턴스 시작 |
| 20:48:19 | +328 s | 새 인스턴스 healthy → 2대 복귀 |

#### 개선 후 (헬스 체크 5초 간격 × 2회, 타임아웃 2초, 해제 대기 10초)
| 시각(KST) | 경과 | 본 것 / 일어난 일 |
|---|---|---|
| 21:03:24 | 0 s | 인스턴스 i-0cb3…의 node 프로세스 정지 |
| 21:03:35 | +11 s | 첫 타임아웃 |
| 21:03:42 이전 | ≤ +18 s | ALB가 **unhealthy** 판정(기록 간격 15초) |
| 21:03:45 | +21 s | 마지막 타임아웃. 이후 오류 없음 |
| 21:04:29 | +65 s | 타깃 해제(draining) → 인스턴스 교체 시작 |
| 21:05:32 | +128 s | 새 인스턴스 healthy → 2대 복귀 |

원본: `before/`, `after/`의 `targets.log`(10초마다 타깃 상태), `result.txt`(오류 구간 계산), `asg-activities.txt`.

### 조치와 설계 변경 (Terraform 변경 내역)
```diff
 # terraform/variables.tf 기본값(개선 후). 개선 전은 scripts/vars-before.txt로 덮어썼다.
-hc_interval            = 30   # 개선 전
-hc_timeout             = 5
-hc_unhealthy_threshold = 5
-hc_healthy_threshold   = 3
-deregistration_delay   = 300
+hc_interval            = 5
+hc_timeout             = 2
+hc_unhealthy_threshold = 2
+hc_healthy_threshold   = 2
+deregistration_delay   = 10
```
`aws_lb_target_group.app`이 in-place로 바뀌었다(plan: `~ health_check`, `~ deregistration_delay`). ASG는 처음부터 `health_check_type = "ELB"`라 ALB가 비정상으로 본 인스턴스를 자동 교체한다.

**왜 이 값인가**: 비정상 판정까지 걸리는 시간은 대략 `간격 × 횟수`다. 30×5=150초는 목표(30초)를 넘고, 5×2=10초면 목표 안에 든다. 대신 헬스 체크 요청이 6배로 늘고(대당 초당 0.2건, 무시할 수준), 일시적인 GC 멈춤 같은 2초 이상 지연에도 빠질 수 있다. 이 트레이드오프는 `/healthz`가 DB를 보지 않는 가벼운 검사라서 받아들일 만하다고 판단했다. DB까지 보는 깊은 검사는 DB 장애 때 모든 서버를 한꺼번에 빼 버리는 연쇄 장애를 만들 수 있다.

### 전후 수치 비교
| 지표 | 개선 전 | 개선 후 | 목표 |
|---|---|---|---|
| 오류가 이어진 시간 | **150 초** | **11 초** | ≤ 30 초 ✅ |
| 장애 주입 후 마지막 오류 | +157 초 | +21 초 | — |
| 실패 요청(6분, 7,200건 중) | 788건 (10.9%) | 93건 (1.3%) | — |
| 2대로 복귀(새 인스턴스 healthy) | +328 초 | +128 초 | 사람 개입 0 ✅ |
| 6분 구간 성공률 | 89.06 % | 98.71 % | — |

![S1 before](../evidence/metrics/s1-before.png)

#### DB 페일오버 (개선 후 구성에서 측정)
| 항목 | 값 |
|---|---|
| 강제 페일오버 요청 | 21:11:16 (`aws rds reboot-db-instance --force-failover`) |
| RDS 이벤트 | 21:11:24 시작 → 21:11:45 재시작 → 21:12:08 완료 (**44초**) |
| 신청 API(초당 10건) 오류 구간 | +11초 ~ +80초 (**70초**), 2,401건 중 113건 실패(성공률 95.29 %) |
| 목표(RTO 2분, RPO 0) | 충족 ✅ (Multi-AZ 동기 복제라 커밋된 신청 손실 없음) |

원본: `evidence/availability/rds-events.txt`, `db-failover-result.txt`, 그래프 `evidence/metrics/db-failover.png`.

### 포스트모템
- **근본 원인**: "프로세스는 살아 있는데 응답이 없는" 고장은 systemd가 못 잡고 ALB 헬스 체크만 잡을 수 있다. 그런데 헬스 체크가 기본값에 가까운 30초×5회라 감지에 2.5분이 걸렸다. 그동안 요청 절반이 멈춘 서버로 가서 5초씩 매달렸다.
- **잘한 점**: ASG `health_check_type = "ELB"` 덕분에 사람 개입 없이 인스턴스가 교체됐다. 다른 AZ의 서버가 남은 요청을 오류 없이 처리했다.
- **재발 방지**
  1. (완료) 헬스 체크 5초×2회, 해제 대기 10초. 결과 오류 구간이 150초에서 11초로 줄었다.
  2. (예정) 앱 안에 이벤트 루프 지연 감시(watchdog)를 넣어, 멈추면 스스로 종료하게 해서 systemd 재시작으로 더 빨리 복구.
  3. (예정) 남은 11초도 없애려면 클라이언트(프런트엔드)가 GET을 1회 재시도하게 한다. 조회는 멱등이라 안전하다.
  4. (예정) `UnHealthyHostCount > 0` 경보(이미 있음)를 SNS 이메일 대신 야간 호출(PagerDuty 등)로 연결.

### 8.2 S4 보안 사고: 시크릿 유출과 비정상 외부 통신
### 상황 설정과 대응 목표
- **상황**: 앱 서버 한 대에 침입한 프로세스가 (1) 인스턴스 메타데이터의 user_data에서 관리자 토큰을 읽고, (2) 외부로 보낸 뒤, (3) 그 토큰으로 관리자 API(`/admin/reset`, 모든 신청 초기화)를 호출한다.
- **재현 방법**: 실제 공격 도구는 쓰지 않았다. SSM으로 서버에서 `curl` 몇 줄을 실행해 행동만 흉내 냈다(`scripts/s4-incident.sh`). "외부 목적지"는 **내 ALB의 공인 주소**(본인 자원)다. 토큰 값은 앞 4자와 길이만 출력했다.
- **사고 전 상태(일부러 만든 약점)**: `insecure_token_in_user_data=true`로 관리자 토큰이 user_data에 평문으로 들어감, `insecure_open_egress=true`로 앱 서버 아웃바운드 전부 허용.
- **대응 목표**: 10분 안에 ① 유출된 토큰 무효화 ② 외부 전송 경로 차단 ③ 재발 시 탐지, 그리고 서비스 중단 0.

### 타임라인 (2026-12-13, KST)
| 시각 | 본 것 / 한 것 | 근거 |
|---|---|---|
| 20:51:04 | 침입 행동 재현 시작(인스턴스 i-0a90…) | `scripts/s4-incident.sh before` |
| 20:51:12 | [1] user_data에서 토큰 발견 `Xtko**** (길이 40)` / [2] 내 ALB:80으로 전송 **성공**(HTTP 404 = 연결됨) / [3] 훔친 토큰으로 `/admin/reset` **200** | `attack-before.txt`, ALB 접근 로그 2줄 |
| 20:51 | VPC 흐름 로그: 앱 서브넷 → 외부:80 **ACCEPT 3건** | `flowlogs.txt` |
| 20:51:38 | **탐지·대응 시작**. ALB 접근 로그에서 NAT 주소발 `/collect?leak=…`, `/admin/reset`을 확인 → 서버 내부발 관리자 호출이므로 토큰 유출로 판단 | ALB 로그 |
| 20:51:43 | 같은 날 작업 중 DB 비밀번호가 출력에 노출된 일도 있어(ai-log 사례 5) RDS 관리형 시크릿 **즉시 교체** 요청 | `rotate-secret` |
| 20:52:03 | `terraform apply` 시작: 관리자 토큰 버전 1→2(새 토큰 발급), user_data에서 토큰 제거(Secrets Manager에서 읽기), 앱 아웃바운드 "전체" → "443만" | plan `3 add, 4 change, 3 destroy` |
| 20:52:19 | apply 완료 → ASG 롤링 교체 시작 | `apply2.log` |
| 20:52:26 | 흐름 로그에 앱 → ALB 내부 주소 **REJECT** 다수(규칙 교체 순간의 기존 연결) | `rejects.txt` |
| 20:53:23 | 경보 `seonchak-app-egress-reject` OK → **ALARM** (위 REJECT 때문에 울림, 오탐) | 경보 이력 |
| 20:57:08 | 인스턴스 교체 완료(2대 모두 새 시작 템플릿), 서비스 계속 정상 | refresh `Successful` |
| 20:57:26 | 같은 침입 행동 재시도: [1] **토큰 없음** / [2] 외부 전송 **차단**(HTTP 000) / [3] 시도 불가 | `attack-after.txt` |
| 20:57 | 흐름 로그: 앱 서브넷 → 외부:80 **REJECT 2건** | `flowlogs.txt` |
| 20:57:40 | 옛 토큰으로 관리자 API → **401**, 새 토큰 → 200 | `attack-after.txt` |

**대응 시간**: 대응 시작부터 토큰 무효화·전송 차단까지(apply 완료) **41초**, 모든 서버 교체와 재시험 확인까지 **약 6분**. 목표 10분 안.

### 조치와 설계 변경 (Terraform 변경 내역)
```diff
 # terraform apply -var=admin_token_version=2 (insecure_* 변수는 기본값 false로 복귀)
-  random_password.admin_token            keepers.version = 1
+  random_password.admin_token            keepers.version = 2   # must be replaced → 새 토큰
-  aws_vpc_security_group_egress_rule.app_all[0]     ip_protocol = "-1", 0.0.0.0/0   # destroyed
+  aws_vpc_security_group_egress_rule.app_https[0]   tcp 443, 0.0.0.0/0              # created
~  aws_launch_template.app   user_data: ADMIN_TOKEN='…' → aws secretsmanager get-secret-value (in-place, 새 버전)
~  aws_autoscaling_group.app launch_template.version → 롤링 교체
```
`terraform/security.tf`의 `app_https`/`app_all`, `templates/user_data.sh.tftpl`의 `%{ if insecure_token }` 분기, `compute.tf`의 `admin_token_plain`이 해당 코드다.

### 전후 비교
| 항목 | 사고 전 | 대응 후 |
|---|---|---|
| user_data(IMDS·시작 템플릿)에 토큰 | 있음(40자 평문) | **없음** |
| 서버 → 외부:80 전송 | 성공(ACCEPT 3) | **차단(REJECT 2, HTTP 000)** |
| 훔친 토큰으로 관리자 API | 200 (신청 전체 초기화 가능) | **401** (토큰 교체로 무효) |
| 토큰이 존재하는 곳 | user_data, 시작 템플릿 버전, 인스턴스 메모리, Secrets Manager, tfstate | Secrets Manager, 인스턴스 메모리(`/run`), tfstate |
| 비정상 아웃바운드 탐지 | 없음(전부 허용이라 REJECT가 생기지 않음) | 흐름 로그 지표 필터 + 경보 |
| 대응 중 서비스 오류 | — | 0 (롤링 교체, 최소 정상 50%) |

### 포스트모템
- **근본 원인**: 시크릿을 "배포 설정(user_data)"으로 전달했다. user_data는 서버 안의 어떤 프로세스든 IMDS로 읽을 수 있고, `ec2:DescribeLaunchTemplateVersions` 권한만 있으면 콘솔에서도 보인다. 여기에 아웃바운드가 전부 열려 있어 유출 경로까지 생겼다.
- **잘한 점**: 토큰이 `random_password` + `keepers`로 관리돼 변수 한 개로 교체할 수 있었다. 롤링 교체로 대응 중 서비스가 멈추지 않았다.
- **아쉬운 점**:
  1. 사고 전 구성에는 탐지 수단이 없었다. 유출은 ALB 접근 로그를 사람이 보고서야 알았다.
  2. 아웃바운드 규칙을 바꾸는 순간 기존 연결의 응답이 REJECT로 찍혀 **경보가 오탐으로 울렸다.** 지표 필터가 목적지를 가리지 않았기 때문이다.
  3. 443은 여전히 0.0.0.0/0으로 열려 있어 HTTPS로 빼내는 경로는 남아 있다.
- **재발 방지**
  1. (완료) 시크릿은 Secrets Manager에서만 읽기. user_data에는 시크릿 ARN(위치)만 둔다. 정책: 시작 템플릿 user_data에 `ADMIN_TOKEN=`/`PASSWORD=` 문자열이 있으면 Conftest에서 막는 규칙 추가 예정.
  2. (완료) 앱 아웃바운드는 443만, DB·Redis는 보안 그룹 참조로만.
  3. (예정) 경보 지표 필터에서 목적지가 VPC 내부(10.20.0.0/16)인 흐름 제외 → 오탐 제거.
  4. (예정) 443도 줄이기: 패키지를 미리 구운 AMI + Secrets Manager·SSM용 VPC 인터페이스 엔드포인트로 바꾸면 NAT와 0.0.0.0/0:443을 모두 없앨 수 있다(NAT 월 $43 절감도 함께).
  5. (예정) 관리자 API는 ALB 리스너 규칙으로 내부 경로만 허용하거나 IAM 인증(SigV4) 뒤로 옮긴다.

## 9. AI 활용
원본은 저장소 루트의 `ai-log.md`이며 아래에 그대로 옮긴다.

### 1. 쓴 도구와 방식
- **도구**: Claude Code(에이전트형, VS Code 확장). 모델 Claude Opus 5.5.
- **역할 나눔**
  - 사람(나): 주제·우선순위·클라우드 결정, AWS 계정·IAM 키 발급(키는 AI에게 보여 주지 않고 `aws configure`에 직접 입력), 플랜 업그레이드와 지출 한도($20) 설정, 콘솔 화면 확인, 결과 검토.
  - AI: 앱·Terraform·정책·CI·부하 스크립트 초안, 정적 분석 실행과 조치, 배포·측정 실행, 리포트 초안.
- **사전 지침**: 작업 규칙을 `CLAUDE.md`에 적었다. 통과 조건(fmt·validate·tflint·trivy·conftest), 금지 사항(시크릿을 대화에 넣지 않기, 저장된 plan으로만 apply, 콘솔 수동 생성 금지), 기록 방법을 담았다. 수치 목표는 리포트 1.3에 먼저 정해 두고 그 기준으로 측정하게 했다.
- **실행 승인**: 안내서는 자동 실행·자동 승인을 끄라고 권하지만, 마감 시간 때문에 에이전트를 **자동 실행 모드**로 돌렸다(명령마다 사람이 승인하지 않음). 대신 `terraform apply`는 매번 저장된 plan 파일로만 실행했고, 그 전에 plan 요약(`evidence/policy/plan-before.txt`)과 Conftest 결과를 남겼다. plan 내용은 에이전트와 Conftest가 확인했고 사람이 한 줄씩 읽지는 않았다. 이 차이와 그로 인한 위반은 사례 10에 적었다.

### 2. AI에게 맡긴 일과 확인 방법
| 맡긴 일 | 확인 방법 | 결과 |
|---|---|---|
| Node.js 신청 API | 로컬 Docker Postgres·Redis로 신청·중복·매진·캐시 HIT를 curl로 확인 | 통과 |
| Terraform 전체(71개 자원) | fmt, validate, tflint, Trivy, plan 검토, 실제 apply와 destroy 후 재생성 | 첫 apply에서 오류 3건(경보 수식, ASG 서비스 역할 전파, systemd 순서)을 찾아 고친 뒤 통과. destroy 후 재생성 성공 |
| Trivy 지적 7건 조치 | 고친 1건(RDS IAM 인증)과 예외 6건의 사유를 하나씩 읽고 동의 여부 판단 | 0건 |
| Conftest 정책 4종 | 단위 테스트 9개 + 일부러 m5.2xlarge로 plan을 만들어 실제로 막히는지 확인 | 막힘 확인 |
| k6 부하·장애 스크립트 | 결과 CSV를 직접 집계(`scripts/error_window.py`)하고 CloudWatch 지표와 대조 | 타임아웃 집계 오류 1건 발견·수정(사례 8) |
| 리포트·포스트모템 초안 | 타임라인과 수치는 원본 로그(`scenarios/`, `evidence/`)에서 다시 맞춤 | 모든 수치에 원본 파일 경로를 붙임 |

### 3. AI가 틀린 사례
#### 사례 1. 계정 제약을 확인하지 않고 리전을 서울로 정했다
- **틀린 것**: AI는 사용자 위치만 보고 `ap-northeast-2`(서울)로 모든 코드를 썼다. 그런데 새로 만든 AWS 계정은 "프로젝트" 계정이었다. 이 계정은 조직의 서비스 제어 정책(SCP)으로 배정 리전(시드니)과 us-east-1·us-west-2만 쓸 수 있다.
- **알게 된 방법**: `terraform plan`이 `ec2:DescribeAvailabilityZones ... explicit deny in a service control policy`로 실패했다. AI는 처음에 "계정 활성화 지연"이나 "무료 플랜 제한"으로 추측해 유료 플랜 업그레이드를 권했다. 업그레이드 뒤에도 같은 오류가 났고, 내가 EC2 콘솔을 열어 보니 "프로젝트가 아시아 태평양(시드니)에 할당됨"이라는 안내가 떴다.
- **고친 것**: 리전 변수를 `ap-southeast-2`로 바꾸고 CLI로 시드니에서 EC2·RDS·ElastiCache·ELB·Secrets Manager 권한을 하나씩 확인했다. AI는 "고급 기능 활성화"도 해결책으로 제시했다. 하지만 문서를 확인해 보니 되돌릴 수 없고 지출 한도가 사라져서 하지 않았다.
- **교훈**: 오류 메시지가 가리키는 정책의 실제 내용(어떤 리전·행동을 막는지)을 확인하기 전에 원인을 추측하지 말 것.

#### 사례 2. VPC 흐름 로그 필터가 공개 서브넷까지 잡을 뻔했다
- **틀린 것**: "앱 서버의 비정상 아웃바운드" 경보 필터를 AI가 `src="10.20.1*"`로 썼다. 앱 서브넷(10.20.10.0/24, 10.20.11.0/24)만 잡으려던 것이다. 하지만 이 패턴은 공개 서브넷 10.20.1.0/24(NAT가 있는 곳)도 포함한다.
- **알게 된 방법**: `network.tf`의 `cidrsubnet` 계산 결과(공개 0·1, 앱 10·11, 데이터 20·21)와 필터를 대조하다 발견했다.
- **고친 것**: 앱 서브넷 CIDR에서 패턴을 자동 생성하게 바꿨다(`src=10.20.10.* || src=10.20.11.*`).

#### 사례 3. Windows 환경을 고려하지 않은 실행 오류
- **틀린 것**: (1) 가격 조회 스크립트가 `subprocess`로 `aws`를 불렀는데, Windows에서는 `aws.cmd`라 모든 항목이 "파일을 찾을 수 없음"이 됐다. 결과 파일에는 오류 문자열만 들어 있었다. (2) tflint를 Docker로 돌릴 때 `--init`으로 받은 플러그인이 일회용 컨테이너와 함께 사라져 "Plugin aws not found"가 났다. (3) git의 `autocrlf` 때문에 `user_data` 셸 스크립트가 CRLF로 바뀌면 리눅스에서 실행되지 않을 위험이 있었다.
- **알게 된 방법**: (1)은 결과 JSON을 직접 열어 봤고, (2)는 도구 출력, (3)은 커밋할 때 나온 LF→CRLF 경고를 보고 알았다.
- **고친 것**: `shutil.which("aws")` 사용, `TFLINT_PLUGIN_DIR`를 마운트한 폴더로 지정, `.gitattributes`로 LF 고정.

#### 사례 4. validate는 통과했지만 AWS가 거부한 경보 수식
- **틀린 것**: 5xx 비율 경보 수식을 AI가 `100 * (e5 + t5) / MAX([req, 1])`로 썼다. 0으로 나누기를 피하려던 의도였지만, CloudWatch 지표 수식에서 `MAX`는 시계열 배열에 쓰는 함수라 상수와 섞을 수 없다. `terraform validate`와 Trivy는 수식 문법을 검사하지 않아 통과했다.
- **알게 된 방법**: 첫 `apply`에서 `ValidationError: Unsupported operand type(s) for MAX`.
- **고친 것**: `IF(req > 0, 100 * (FILL(e5, 0) + FILL(t5, 0)) / req, 0)`로 바꿨다. 5xx가 하나도 없는 분에는 지표가 비어 있으므로 `FILL`로 0을 채웠다.
- **교훈**: 정적 분석은 "클라우드가 받아 주는가"까지 보장하지 않는다. 실제 apply가 마지막 검증이다.

#### 사례 5. 검증 명령이 실제 DB 비밀번호를 출력에 노출했다
- **틀린 것**: 백업 복구본을 검증하려고 AI가 SSM 명령에서 `set -a && . /run/seonchak/env`로 환경 파일을 셸에 읽어 들였다. 비밀번호에 `)` 같은 특수 문자가 있어 셸 문법 오류가 났고, 오류 메시지에 **해당 줄(비밀번호 원문)이 그대로 찍혔다.** `CLAUDE.md`의 "시크릿 값은 출력하지 않는다" 규칙을 명령 설계 단계에서 지키지 못한 것이다.
- **알게 된 방법**: SSM 실행 결과를 보던 중 바로 발견했다.
- **대응**: (1) 출력이 저장된 로컬 파일을 지웠다(커밋 대상 아님, gitleaks로 저장소에 없음을 확인). (2) RDS 관리형 시크릿을 즉시 교체(`rotate-secret`)해 노출된 값을 무효로 만들었고, 새 인스턴스는 시작할 때 새 값을 받는다. (3) 이후에는 셸 `source` 대신 node로 파일을 파싱해 값이 출력될 경로를 없앴다.
- **교훈**: 시크릿을 다루는 명령은 "성공했을 때"만이 아니라 "실패했을 때 무엇이 출력되는가"까지 봐야 한다. S4 시나리오에서 다룬 문제(시크릿이 엉뚱한 곳에 남는 것)를 AI 작업 과정에서 직접 겪은 사례다.

#### 사례 6. 존재하지 않는 GitHub Action 버전을 지어냈다
- **틀린 것**: CI 파일에 AI가 `aquasecurity/trivy-action@0.33.1`을 썼는데, 그런 버전은 없었다. 그럴듯한 버전 번호를 확인 없이 적은 것이다.
- **알게 된 방법**: 첫 push 뒤 GitHub Actions의 `terraform` 작업이 `Unable to resolve action ... unable to find version 0.33.1`로 시작조차 못 했다(`secrets` 작업은 성공).
- **고친 것**: 로컬에서 실제로 돌려 본 것과 같은 공식 Docker 이미지 `aquasec/trivy:0.77.0`을 직접 실행하게 바꿨다. Conftest·gitleaks 이미지도 `latest` 대신 로컬에서 확인한 버전으로 고정했다.
- **교훈**: 외부 의존성(액션, 이미지, 프로바이더)의 버전은 AI가 기억으로 적지 않고, 실제로 받아 본 버전을 쓴다.

#### 사례 6-2. CI의 tflint 설치도 버전을 고정하지 않았다
- **틀린 것**: 사례 6을 고친 뒤에도 tflint 단계는 AI가 쓴 `master` 브랜치 설치 스크립트(최신판 설치)를 그대로 썼고, CI에서 실패했다. 로컬은 v0.66.0 컨테이너로 검사했으니 로컬과 CI가 다른 도구로 검사하고 있었던 셈이다.
- **알게 된 방법**: 두 번째 CI 실행에서 fmt·validate는 통과하고 tflint 단계만 실패했다.
- **고친 것**: 로컬과 같은 `ghcr.io/terraform-linters/tflint:v0.66.0` 컨테이너 하나에서 `--init`과 검사를 함께 하도록 바꿨다. 로컬에서 같은 명령으로 통과(종료 코드 0)를 확인한 뒤 push했다. CI에 쓰는 도구는 전부 버전을 고정한다는 규칙을 `CLAUDE.md`에 추가했다.

#### 사례 7. systemd 실행 순서를 잘못 알아 앱이 한 번도 뜨지 않았다
- **틀린 것**: 시작할 때마다 Secrets Manager에서 시크릿을 받아 `/run/seonchak/env`를 만들려고, AI가 `ExecStartPre`(파일 생성)와 `EnvironmentFile=/run/seonchak/env`(파일 읽기)를 함께 썼다. 그런데 systemd는 환경 파일을 `ExecStartPre` 단계에도 적용하려고 먼저 읽는다. 파일이 아직 없으니 서비스가 `Failed to load environment files`로 무한 재시작했다.
- **알게 된 방법**: 첫 배포 뒤 타깃 2대가 모두 unhealthy였다. SSM으로 `journalctl -u seonchak`을 확인했다(SSH 없이). 로컬 시험은 환경 변수를 직접 줬기 때문에 이 문제를 잡지 못했다.
- **고친 것**: `EnvironmentFile=-/run/seonchak/env`(없으면 건너뜀)로 바꿨다. 환경 파일은 실행되는 명령마다 직전에 읽으므로 본 실행(`ExecStart`) 때는 파일이 있다. 먼저 한 대에 손으로 적용해 DB·Redis TLS 연결까지 확인한 뒤 Terraform으로 반영했다.

#### 사례 8. k6가 타임아웃을 "실패"로 셀 것이라고 가정했다
- **틀린 것**: S1 집계 스크립트를 AI가 `http_req_failed` 지표만으로 실패를 세게 짰다. 그런데 이 k6 버전에서는 5초 타임아웃 요청이 실패로 기록되지 않았다. 그래서 서버 1대를 멈췄는데도 "실패 0건, 성공률 100 %"가 나왔다.
- **알게 된 방법**: 결과가 상식과 맞지 않아(멈춘 서버로 간 요청이 성공할 수 없음) 초당 최대 응답 시간을 뽑아 봤다. 장애 주입 8초 뒤부터 150초 동안 매초 5,000 ms(타임아웃)가 찍혀 있었다.
- **고친 것**: 응답 시간이 4,900 ms 이상인 요청도 실패로 세도록 `error_window.py`를 고쳤다. 다시 계산하니 개선 전 788건(10.9 %), 개선 후 93건이었다. 이 일로 "서버 5xx 지표만으로는 매달림형 장애를 못 본다"는 SLI 교훈(리포트 6.2)도 얻었다.

#### 사례 9. 시퀀스 다이어그램 메시지에 세미콜론을 넣어 그림이 깨졌다
- **틀린 것**: 리포트 2.2절 Mermaid 시퀀스 다이어그램에 AI가 `BEGIN; UPDATE …; COMMIT`처럼 SQL을 세미콜론으로 적었다. Mermaid는 `;`를 줄 끝으로 읽어 다이어그램 전체가 "Syntax error"로 바뀌었다.
- **알게 된 방법**: PDF를 만들기 전 리포트 HTML을 화면으로 찍어 그림을 하나씩 확인하다가 발견했다. 마크다운 문법 검사로는 잡히지 않는 오류였다.
- **고친 것**: 세미콜론을 화살표(→)로 바꾸고, 렌더링된 문서에서 다이어그램 4개(flowchart 3, sequence 1)가 모두 그려지고 "Syntax error"가 0건인 것을 확인했다.

#### 사례 10. 자동 실행 모드에서 지침(`-auto-approve` 금지)을 어겼다
- **틀린 것**: `CLAUDE.md`에 "`-auto-approve` 금지"를 적어 두었는데, 에이전트가 재현성 시험의 destroy(21:15)와 마지막 정리 destroy(21:44)를 `terraform destroy -auto-approve`로 실행했다. apply에는 저장된 plan 파일을 써서 규칙을 지켰지만, destroy에는 같은 절차(plan 저장 → 확인 → 실행)를 적용하지 않았다. 또한 이 기록의 첫 판은 "명령 실행 전에 내용을 보여 주었다"고 적었는데, 실제로는 자동 실행 모드였으므로 사실과 달랐다.
- **알게 된 방법**: 제출 직전 안내서 원문과 제출물을 항목별로 대조하다가 "자동 실행·자동 승인을 끄고"라는 문장을 보고, 대화 기록에서 실행한 terraform 명령을 모두 뽑아 확인했다(apply는 모두 `apply tfplan`이었고, destroy 2회는 `-auto-approve`였다).
- **고친 것**: 위 "실행 승인" 항목을 사실대로 고쳤다. 다음부터 destroy도 `terraform plan -destroy -out=tfplan` → 삭제 목록 확인 → `terraform apply tfplan` 순서로 하고, 지침 파일의 금지 규칙은 사람의 승인 단계(자동 실행 끄기)와 함께 써야 실제로 지켜진다는 점을 회고에 남긴다. 덧붙여, 알림 이메일(tfvars 값)을 대화에 입력한 것도 안내서의 "실제 tfvars 값을 AI 대화에 넣지 말 것"과 맞지 않았다. 이메일은 비밀값은 아니지만 다음에는 tfvars를 사람이 직접 채운다.

## 10. 회고
- **잘된 점**: 측정을 "개선 전 → 개선 후" 한 쌍으로 설계하고, 차이를 Terraform 변수 하나로 만들었다(`cache_enabled`, `hc_*`, `insecure_*`). 그래서 모든 비교가 같은 코드·같은 환경에서 이뤄졌고, 변경 내역이 plan으로 남았다.
- **예상과 달랐던 점**
  1. 부하 시험에서 서버보다 **거리(리전)**가 병목이었다. 서버 처리는 5 ms인데 체감은 205 ms였다.
  2. S1에서 **서버 5xx 지표는 장애를 하나도 잡지 못했다.** 사용자는 타임아웃 788건을 겪었는데 ALB 5xx는 0이었다. SLI를 서버 쪽에서만 정의하면 위험하다는 것을 숫자로 확인했다.
  3. S4 대응 중 보안 그룹 변경 자체가 경보를 울렸다(오탐). 대응 조치도 관측에 흔적을 남긴다는 것을 배웠다.
- **AI와 일하는 방식**: 사전 지침(`CLAUDE.md`)과 통과 조건 덕분에 AI가 만든 코드를 매번 같은 기준으로 걸렀다. 그래도 정적 분석이 못 잡는 오류(경보 수식, systemd 순서, 리전 제약)는 실제 apply에서 드러났다. AI가 시크릿을 출력에 노출한 사고(ai-log 사례 5)도 있었다. **AI 결과물의 최종 검증은 실제 환경에서의 실행과 관측**이라는 것이 이번 과제의 가장 큰 교훈이다.
- **다음에 할 것**: 서울 리전(또는 CloudFront), HTTPS(도메인+ACM), 합성 모니터링 기반 SLI, RDS Proxy, 미리 구운 AMI+VPC 엔드포인트로 NAT 제거, 경보 필터 오탐 수정, 관리자 API 내부 전용화.

## 부록
- 오픈소스와 라이선스: `THIRD_PARTY.md`
- 증빙 캡처·출력: `evidence/`
- 시나리오 원본 기록: `scenarios/`

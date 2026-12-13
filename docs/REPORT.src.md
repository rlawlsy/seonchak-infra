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
⟦REPRO⟧

### 4.3 코드 점검: fmt·validate·정적 분석·Policy as Code·파이프라인
⟦STATIC⟧

## 5. 성능: 부하 테스트와 병목 분석
⟦LOAD⟧

## 6. 가용성: 페일오버, SLO, 백업·복구
⟦AVAIL⟧

## 7. 비용과 상용화
⟦COST⟧

## 8. 시나리오 대응
⟦SCEN⟧

## 9. AI 활용
⟦AI⟧

## 10. 회고
⟦RETRO⟧

## 부록
- 오픈소스와 라이선스: `THIRD_PARTY.md`
- 증빙 캡처·출력: `evidence/`
- 시나리오 원본 기록: `scenarios/`

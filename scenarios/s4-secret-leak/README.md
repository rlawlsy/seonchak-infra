# S4 보안 사고: 시크릿 유출과 비정상 외부 통신

## 상황 설정과 대응 목표
- **상황**: 앱 서버 한 대에 침입한 프로세스가 (1) 인스턴스 메타데이터의 user_data에서 관리자 토큰을 읽고, (2) 외부로 보낸 뒤, (3) 그 토큰으로 관리자 API(`/admin/reset`, 모든 신청 초기화)를 호출한다.
- **재현 방법**: 실제 공격 도구는 쓰지 않았다. SSM으로 서버에서 `curl` 몇 줄을 실행해 행동만 흉내 냈다(`scripts/s4-incident.sh`). "외부 목적지"는 **내 ALB의 공인 주소**(본인 자원)다. 토큰 값은 앞 4자와 길이만 출력했다.
- **사고 전 상태(일부러 만든 약점)**: `insecure_token_in_user_data=true`로 관리자 토큰이 user_data에 평문으로 들어감, `insecure_open_egress=true`로 앱 서버 아웃바운드 전부 허용.
- **대응 목표**: 10분 안에 ① 유출된 토큰 무효화 ② 외부 전송 경로 차단 ③ 재발 시 탐지, 그리고 서비스 중단 0.

## 타임라인 (2026-12-13, KST)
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

## 조치와 설계 변경 (Terraform 변경 내역)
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

## 전후 비교
| 항목 | 사고 전 | 대응 후 |
|---|---|---|
| user_data(IMDS·시작 템플릿)에 토큰 | 있음(40자 평문) | **없음** |
| 서버 → 외부:80 전송 | 성공(ACCEPT 3) | **차단(REJECT 2, HTTP 000)** |
| 훔친 토큰으로 관리자 API | 200 (신청 전체 초기화 가능) | **401** (토큰 교체로 무효) |
| 토큰이 존재하는 곳 | user_data, 시작 템플릿 버전, 인스턴스 메모리, Secrets Manager, tfstate | Secrets Manager, 인스턴스 메모리(`/run`), tfstate |
| 비정상 아웃바운드 탐지 | 없음(전부 허용이라 REJECT가 생기지 않음) | 흐름 로그 지표 필터 + 경보 |
| 대응 중 서비스 오류 | — | 0 (롤링 교체, 최소 정상 50%) |

## 포스트모템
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

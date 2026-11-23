# elderberry-onprem — 온프렘 standby (k3s)

AWS(active)에 장애가 나면 쿠폰 서비스를 이어받는 **온프렘 대기(standby) 환경**입니다.
노트북 VMware VM 1대(Rocky Linux 8.10, vCPU 4 / RAM 10GB) 위에서 k3s로 동작합니다.

> 기준일: 2026-11-23 · 상태 표시: ✅ 완료 / ⏳ 대기 / ⚠️ 확인 필요

---

## 전체 동작

```
[평소]
  사용자 → Cloudflare → AWS ALB → EKS 쿠폰 앱
  AWS CNPG Primary(coupon-db) ─(접속 경로 확정 중 → aws-router → Tailscale)─▶ 온프렘 CNPG replica  (스트리밍 복제)
  KT 모니터링 ─(Tailscale)─▶ 온프렘 node_exporter:9100, kube-state-metrics:30080, CNPG 지표:30187

[AWS 장애]
  복구 엔진(KT) → 관리자 승인 → Cloudflare API로 진입점을 ALB에서 온프렘 터널로 전환
  사용자 → Cloudflare → cloudflared(k3s 안, 온프렘이 먼저 맺어 둔 연결) → 쿠폰 앱 Service
  KT Control VM ─(Tailscale, k3s API:6443)─▶ replica 승격(replica.enabled=false)
```

## 네트워크 값

| 항목 | 값 |
|---|---|
| 온프렘 LAN | `192.168.120.0/24` (VMware NAT, 게이트웨이 `.2`), 노드 IP `192.168.120.51` |
| AWS VPC | `10.10.0.0/16` (프라이빗 `10.10.0.0/20`·`10.10.16.0/20`, 퍼블릭 `10.10.128.0/24`·`10.10.129.0/24`) |
| tailnet 기기 주소 | `100.64.0.0/10` (온프렘 `100.76.143.125`) |
| k3s Pod / Service | `10.42.0.0/16` / `10.43.0.0/16` (k3s 기본값, 위 대역과 겹치지 않음) |
| Tailscale 기기 | `onprem-k3s`(tag:onprem), `aws-router-a`·`aws-router-c`(tag:aws), KT VM(tag:kt) |

## 처음 시작

```bash
git clone git@github.com:KTCloudElderberry/elderberry-onprem.git
cd elderberry-onprem
cp 00-values.env.example 00-values.env   # 실제 값 입력. 00-values.env는 .gitignore로 Git에 올라가지 않음
```

## 구축 순서 (각 스크립트 끝에 확인 명령 포함)

| 단계 | 파일 | 하는 일 | 상태 / 선행 조건 |
|---|---|---|---|
| 0 | `00-values.env` | 값 채우기 | ⏳ AWS DB 접속 주소·PostgreSQL 이미지 태그는 AWS 담당에게 받기 (메이저 버전 18은 반영) |
| 1 | `01-tailscale.sh` | VM을 tailnet에 붙이고 LAN 대역 광고 | ✅ 완료 (11/17) |
| 2 | `02-k3s-reconfigure.sh` | 기존 k3s에 설정 추가 (tls-san, 방화벽, helm) | ✅ 11/23 적용 (ServiceLB 유지, tls-san에 Tailscale IP·이름 추가) |
| 3 | ~~`03-metallb.sh`~~ | — | 삭제 (11/17 MetalLB 제외 결정) |
| 4 | `04-cnpg-replica.sh` | CNPG 설치, AWS를 따라가는 replica 생성 | ✅ 11/23 복제 성공 (pg_basebackup 약 17초, streaming 확인, 이미지 18.7-system-trixie) |
| 5 | `05-cloudflared.yaml` | Cloudflare 터널 커넥터 | ✅ 11/23 터널 `elderberry-onprem` 연결 (커넥터 2개, `onprem.elderberry-coupon.com` → 쿠폰 앱 200 확인) |
| 6 | `06-verify.sh` | 전체 점검 (복제 지연 포함) | — |
| - | `tailscale-acl.hujson` | 필요한 포트만 허용 + 경로 자동 승인 | ⏳ `<AWS_VPC_CIDR>`=`10.10.0.0/16`, `<ONPREM_LAN_CIDR>`=`192.168.120.0/24` 채워 콘솔에 적용 |
| - | `k8s/app/coupon-app.yaml` | 쿠폰 앱 Deployment/Service | 온프렘 배포용 |

### 버전 맞추기 (AWS `elderberry-aws/scripts/bootstrap-cluster.sh`와 동일하게)

| 구성 요소 | AWS 기준 | 온프렘 현재 (11/23) |
|---|---|---|
| CloudNativePG 차트 | `0.29.2` (오퍼레이터 1.30.2) | ✅ `0.29.2` (오퍼레이터 1.30.2) |
| PostgreSQL | 오퍼레이터 기본값 (18 추정, `imageName` 미지정) | ✅ 18.6 (테스트 DB) · ⚠️ 복제 전 AWS `status.image`와 **태그까지** 맞출 것 |
| cert-manager | `v1.21.3` | ⏳ 미설치 (S3 백업·WAL 방식을 쓸 때 필요) |
| Barman Cloud 플러그인 차트 | `0.9.0` | ⏳ 미설치 (S3 백업·WAL 방식을 쓸 때 필요) |

> 이미지 태그까지 맞추는 이유: 스트리밍 복제는 데이터 파일을 그대로 복사하므로, OS(glibc) 버전이 다르면 문자열 정렬 규칙이 달라져 인덱스가 깨질 수 있음.

## 팀에 요청할 것 (막히는 지점)

**AWS 담당 (`elderberry-aws`)**
1. `bootstrap-cluster.sh`에 **AWS Load Balancer Controller 설치** 추가 (DB 생성 전). IAM 권한(Pod Identity)은 `eks.tf`에 이미 있음
2. ✅ DB 접속 경로: Tailscale Operator 프록시(`aws-coupon-db`)로 확정 — 내부 NLB·Load Balancer Controller 불필요
3. `20-cluster.yaml`에 `imageName` 지정 (PostgreSQL 버전 고정) + 현재 `status.image` 값 공유
4. 복제 인증서 Secret 2개 전달: `coupon-db-ca`, `coupon-db-replication`
5. 복제·부하 테스트 하는 날은 `destroy` 하지 않기
6. ✅ aws-router의 VPC 대역 광고 확인 완료 (`tailscale-router.sh.tftpl`의 `--advertise-routes`)

**tailnet 관리자 (팀장)**
- `tagOwners`에 `tag:aws`, `autoApprovers`에 `10.10.0.0/16 → tag:aws` 추가
- Tailscale 인증 키는 Reusable + Ephemeral로 (라우터 재생성 시 이름 뒤에 `-1`이 붙는 문제 방지)

**Cloudflare (팀장 계정)**
- 터널 생성 후 토큰을 `00-values.env`에 입력
- Public Hostname 대상: `http://<쿠폰앱 Service>.<네임스페이스>.svc.cluster.local:<포트>`

## DB 승격 (AWS 장애 시, KT Control VM에서 실행)

```bash
kubectl patch cluster coupon-db-onprem -n database --type merge -p '{"spec":{"replica":{"enabled":false}}}'
kubectl get cluster -n database -w      # Primary로 바뀌는지 확인 → 앱 replicas 늘리기
```

> ⚠️ 승격 전에 AWS Primary가 정말 멈췄는지 확인해야 합니다. 양쪽이 동시에 쓰기를 받으면 split-brain(데이터 갈라짐)이 생깁니다. 팀 설계의 "관리자 승인" 단계가 이 안전장치입니다.
>
> 네임스페이스는 AWS와 같은 `database`로 통일할 예정입니다. (현재 테스트용 DB는 `coupon` 네임스페이스에 있음)

## 설계 이유 (발표용)

- **MetalLB를 뺀 이유**: cloudflared가 쿠폰 앱 Service를 클러스터 안에서 직접 보기 때문에 고정 VIP가 필요 없음. 구성 요소를 줄여 장애 지점과 학습 부담을 줄임.
- **ServiceLB(k3s 기본 LB)를 유지한 이유**: MetalLB가 없으면 LoadBalancer 타입 Service를 처리할 주체가 필요함. 노드 IP로 노출되며 단일 노드 환경에서는 이것으로 충분함.
- **cloudflared를 쓴 이유**: 온프렘에 공인 IP가 없어서 바깥에서 들어올 수 없음. 안에서 밖으로 먼저 연결을 맺는 방식으로 해결.
- **Tailscale 사용**: 사이트 간(AWS·KT·온프렘) 연결을 키 교환·NAT 통과까지 자동으로 처리. AWS 라우터는 AZ마다 1대씩 두어 한 대가 멈춰도 다른 대로 넘어감.
- **tls-san에 Tailscale IP 추가**: KT Control VM이 Tailscale 주소로 k3s API에 접속해 DB를 승격하므로, API 인증서에 그 주소가 있어야 인증서 오류가 나지 않음.
- **`sslmode=verify-ca`** (내부 NLB를 쓸 경우): NLB 주소가 AWS DB 인증서의 이름 목록에 없어서 `verify-full`(주소 이름까지 검증)은 실패함. 암호화와 인증 기관(CA) 검증은 유지.
- **RPO(데이터 손실 허용 시간)**: 스트리밍 복제라 지연은 보통 초 단위. `06-verify.sh`의 lag 값으로 목표 1분 확인.
- **온프렘 용량**: AWS EKS 노드는 m7i-flex.large × 2대 고정(합계 vCPU 4 / 16GiB)이라 CPU 기준으로 온프렘(vCPU 4)과 비슷한 규모. 노트북 안에서 노드나 클러스터를 더 만들면 같은 장애 도메인이라 가용성은 오르지 않고 노드마다 기본 자원만 더 쓰므로 하지 않음. 실제 처리량은 부하 테스트로 확인.

## 한계 (팀에 공유할 것)

- 온프렘은 노트북 VM 1대 → 노트북 전원·디스크·네트워크가 단일 장애점
- 노트북 절전 후 VM 시계가 멈출 수 있음 → chrony로 시간 동기화 (11/23 설정). 시계가 틀리면 인증서 검증·모니터링 시각이 어긋남
- AWS를 매일 다시 만들면 DB 복제도 매일 처음부터 다시 받아야 하고, 내부 NLB를 쓸 경우 주소도 바뀜
- 장애 시 처리량은 아직 부하 테스트 전 → 목표 RPS로 측정 후 축소 운영 기준(SLO) 정리 예정
- 4단계 이후 스크립트는 실제 VM에서 단계마다 확인 명령 결과를 보고 다음으로 넘어갈 것

## 모니터링 수집 (KT → Tailscale → 온프렘 NodePort, 11/23)

| 대상 | 컨테이너 포트 | NodePort | 설치 방법 |
|---|---|---|---|
| node_exporter | 9100 | (호스트) | 노드에 직접 설치 |
| kube-state-metrics | 8080 | `30080` | 아래 helm 명령 (차트 9.1.0) |
| CNPG (coupon-db-onprem) | 9187 | `30187` | `k8s/monitoring/coupon-db-metrics.yaml` — 복제 지표: `cnpg_pg_replication_lag`·`_in_recovery`·`_is_wal_receiver_up` |
| 쿠폰 앱 | 앱 확정 후 | `30800` (예정) | — |

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm install kube-state-metrics prometheus-community/kube-state-metrics \
  --version 9.1.0 -n monitoring --create-namespace \
  --set service.type=NodePort --set service.nodePort=30080
```

- 확인은 `localhost`가 아니라 노드 IP나 Tailscale IP로 할 것 (이 k3s는 localhost NodePort를 받지 않음)
- NodePort는 방화벽 trusted 영역(`tailscale0`)으로만 들어오고, 접근 가능한 기기는 `tailscale-acl.hujson` 3번 규칙으로 제한

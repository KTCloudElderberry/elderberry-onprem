# 🏠elderberry-onprem (5팀 엘더베리 · 온프레미스 Standby)

KTCloud Tech up 클라우드 인프라 5기 심화 프로젝트 **하이브리드 클라우드 기반 장애 진단, 반자동 복구 플랫폼**의 온프레미스 대기 사이트 저장소입니다.

<br>

## 💡개요

AWS 사이트 전체가 장애일 때 쿠폰 발급 서비스를 이어받는 **대기 사이트(Standby)** 입니다.
노트북 VMware 위 Rocky Linux VM 2대로 k3s 클러스터를 구성하고, 평소에는 앱과 DB 복제본을 띄워 둔 채 사용자 트래픽은 받지 않습니다(warm standby).

| 구분 | 내용 |
| --- | --- |
| 클러스터 | k3s v1.37.2, 노드 2대 (`onprem-cp`, `onprem-w1`) |
| 데이터베이스 | CloudNativePG Replica Cluster로 AWS Primary를 **비동기 스트리밍 복제** |
| 사이트 연결 | Tailscale (AWS ↔ 온프레미스 ↔ KT Cloud 관제) |
| 사용자 진입 | Cloudflare Tunnel(cloudflared), **들어오는 포트 0개** |
| 모니터링 | Prometheus Agent → KT Cloud Prometheus (push, `remote_write`) |
| 배포 | 쿠폰 앱은 KT Cloud의 Argo CD(`coupon-onprem`), 나머지는 이 저장소의 스크립트·매니페스트 |

장애 판단과 전환 실행은 KT Cloud의 진단·복구 엔진이 맡고, 온프레미스는 **전환 즉시 서비스를 받을 수 있는 상태**를 유지합니다.

<br>

## 📑구성도

```text
[평소]
  사용자 → elderberry-coupon.com → Cloudflare → aws.elderberry-coupon.com → AWS ALB → EKS 쿠폰 앱
  AWS CNPG Primary ─(Tailscale Operator 프록시)─▶ 온프렘 CNPG Replica (스트리밍 복제)
  온프렘 Prometheus Agent(노드마다) ─(Tailscale, remote_write)─▶ KT Prometheus

[AWS 사이트 장애]
  진단 엔진 → 복구 엔진(KT) → 관리자 승인
  → 온프렘 DB 승격 (replica.enabled: false)
  → Cloudflare 메인 레코드 대상을 온프렘 터널로 변경
  사용자 → elderberry-coupon.com → Cloudflare → cloudflared(온프렘) → 같은 노드의 쿠폰 앱 → 온프렘 DB
```

| 장애 범위 | 대응 |
| --- | --- |
| AWS AZ 하나 | AWS 안에서 CNPG가 Standby를 승격 (온프레미스 관여 없음) |
| AWS 사이트 전체 | 온프레미스 DB를 Primary로 승격하고 트래픽을 온프레미스로 전환 |
| 온프렘 VM 하나 | 남은 노드의 앱·터널이 계속 처리 |

<br>

## 🌐도메인

| 도메인 | 용도 | 평소 대상 | 장애 시 대상 |
| --- | --- | --- | --- |
| `elderberry-coupon.com` | **메인** (사용자 접속) | `aws.elderberry-coupon.com` (CNAME) | `<터널 ID>.cfargotunnel.com` (온프렘 터널) |
| `aws.elderberry-coupon.com` | AWS 직접 (AWS 담당 관리) | ALB | — |
| `onprem.elderberry-coupon.com` | 온프렘 직접 확인 | 온프렘 터널 | — |

- 터널 `elderberry-onprem` 경로: `onprem.elderberry-coupon.com`, `elderberry-coupon.com` → `http://coupon.coupon.svc.cluster.local:8000`
- Cloudflare SSL/TLS: Full (strict), Always Use HTTPS
- `_aa2451f7…` CNAME(DNS only)은 ACM 인증서 자동 갱신용입니다. **삭제 금지.**

<br>

## 🖥️노드 및 워크로드

| 이름 | 역할 | LAN IP |
| --- | --- | --- |
| `onprem-cp` | k3s server(control-plane) + 워커, **DB 위치** | 192.168.120.51 |
| `onprem-w1` | k3s 워커 | 192.168.120.52 |
| `onprem-jenkins` | Jenkins VM (k3s 아님) | 192.168.120.53 |

| 항목 | 값 |
| --- | --- |
| 온프렘 LAN | `192.168.120.0/24` (VMware NAT) |
| k3s Pod / Service | `10.42.0.0/16` / `10.43.0.0/16` (flannel VXLAN) |
| AWS VPC | `10.10.0.0/16` |
| Tailscale 태그 | 온프렘 `tag:onprem`, AWS 라우터 `tag:aws`, KT `tag:kt`, AWS DB 프록시 `tag:k8s` |

| 구성 요소 | 네임스페이스 | 개수 / 배치 | 관리 위치 |
| --- | --- | --- | --- |
| 쿠폰 앱 `coupon` | `coupon` | 2 / 노드마다 1개 | gitops `apps/coupon/overlays/onprem` (Argo CD) |
| 터널 커넥터 `cloudflared` | `coupon` | 2 / 노드마다 1개 | `05-cloudflared.yaml` |
| CNPG Replica `coupon-db-onprem` | `database` | 1 / `onprem-cp` 고정 (local-path) | `04-cnpg-replica.yaml` |
| Prometheus Agent | `monitoring` | DaemonSet | `k8s/monitoring/prometheus-agent.yaml` |
| node-exporter, kube-state-metrics | `monitoring` | DaemonSet / 1 | Helm |
| 복구 엔진 읽기 전용 계정 | `database` | — | `k8s/recovery/recovery-engine-reader.yaml` |

<br>

## 📁레포 구조

번호 순서대로 실행하면 사이트 연결 → 클러스터 설정 → DB → 외부 진입 → 점검 순으로 대기 사이트가 만들어집니다.

```text
elderberry-onprem/
├── 00-values.env.example     # 환경 값 예시 (실제 00-values.env와 secrets/는 Git 제외)
├── 01-tailscale.sh           # VM을 tailnet에 연결, LAN 대역 광고
├── 02-k3s-reconfigure.sh     # tls-san(Tailscale IP), 방화벽, Helm 설정
├── 04-cnpg-replica.sh        # CNPG 오퍼레이터 설치 + AWS를 따라가는 Replica 생성
├── 04-cnpg-replica.yaml      #   Replica Cluster 정의 (smartShutdownTimeout 10초)
├── 05-cloudflared.yaml       # 터널 커넥터 (노드마다 1개, initContainer로 앱 준비 대기)
├── 06-verify.sh              # 전체 점검
├── tailscale-acl.hujson      # Tailscale 접근 규칙 (콘솔과 같은 내용 유지)
└── k8s/
    ├── monitoring/           # Prometheus Agent (→ KT Cloud)
    └── recovery/             # 복구 엔진 조회 전용 RBAC
```

<br>

## 🛠️활용한 기술

| 분류 | 기술 | 선정 이유 |
| --- | --- | --- |
| Orchestration | ![k3s](https://img.shields.io/badge/k3s-FFC61C?style=flat-square&logo=k3s&logoColor=white) | 쿠폰 서비스는 앱 하나와 DB 하나라 경량 쿠버네티스로 충분, AWS(EKS)와 같은 매니페스트로 배포 |
| Database | ![PostgreSQL](https://img.shields.io/badge/PostgreSQL-4169E1?style=flat-square&logo=postgresql&logoColor=white) ![CloudNativePG](https://img.shields.io/badge/CloudNativePG-4169E1?style=flat-square&logo=postgresql&logoColor=white) | AWS와 같은 오퍼레이터·이미지로 복제, 승격은 설정 한 줄(`replica.enabled`) |
| 외부 진입 | ![cloudflared](https://img.shields.io/badge/cloudflared-F38020?style=flat-square&logo=cloudflare&logoColor=white) | 공인 IP 없이 서비스, 들어오는 포트 0개 |
| 사이트 연결 | ![Tailscale](https://img.shields.io/badge/Tailscale-242424?style=flat-square&logo=tailscale&logoColor=white) | 키 교환·NAT 통과 자동, 태그 기반 ACL |
| Monitoring | ![Prometheus Agent](https://img.shields.io/badge/Prometheus%20Agent-E6522C?style=flat-square&logo=prometheus&logoColor=white) | push 방식으로 KT Cloud에서 AWS와 같은 대시보드·알림 사용 |
| OS | ![Rocky Linux](https://img.shields.io/badge/Rocky%20Linux-10B981?style=flat-square&logo=rockylinux&logoColor=white) | Kubernetes 1.37 kubelet이 cgroup v1을 거부해 모든 노드를 cgroup v2로 통일 |

<br>

## 🚨장애 대응

### 1. AWS 사이트 장애 시 온프레미스 전환

1. 복구 엔진이 온프레미스 API, DB Replica, 복제 지연 확인 (조회 전용 계정)
2. 관리자 승인 후 AWS Primary 쓰기 차단(Fencing) 재검증
3. 온프레미스 PostgreSQL을 Primary로 승격
   ```bash
   kubectl -n database patch cluster coupon-db-onprem --type merge \
     -p '{"spec":{"replica":{"enabled":false}}}'
   ```
4. Cloudflare 메인 레코드 대상을 온프렘 터널로 변경
5. 외부에서 메인 주소로 쿠폰 발급 요청 확인

<br>

### 2. AWS로 원복 (Failback)

현재 **수동**으로 진행합니다. 온프레미스 DB 데이터를 AWS로 되돌린 뒤, 온프레미스 Replica를 다시 만들어 평소 구조로 돌아갑니다.

<br>

### 3. 온프렘 VM 하나 장애

앱과 cloudflared를 노드마다 1개씩 두었기 때문에, VM 하나가 꺼져도 남은 노드가 요청을 처리합니다.

<br>

## 🔐보안

- **열린 포트 없음:** cloudflared가 안에서 밖으로 연결을 먼저 맺고 그 연결로 요청을 받습니다. NodePort도 모두 없앴습니다.
- **사이트 간 접근 제한:** Tailscale ACL에서 태그 단위로 필요한 포트만 허용합니다.
- **최소 권한:** 복구 엔진은 `database` 네임스페이스의 Pod·CNPG Cluster **조회만** 할 수 있습니다. 관리자 kubeconfig를 주지 않아, 엔진이 탈취돼도 클러스터 전체가 넘어가지 않습니다.
- **split-brain 방지:** "AWS 지표가 안 보인다"는 AWS가 멈췄다는 증거가 아닙니다(네트워크만 끊겨도 같음). DB 승격 전에 AWS 쪽 쓰기 차단 확인과 관리자 승인을 거칩니다.
- **비밀 값:** `00-values.env`와 `secrets/`는 Git에서 제외하고, 토큰은 `read -rs`로 입력해 화면과 기록에 남기지 않습니다.

<br>

## 🚀사용 방법

```bash
cp 00-values.env.example 00-values.env   # 실제 값 입력 (Git 제외)
bash 01-tailscale.sh                     # 모든 VM에서
bash 02-k3s-reconfigure.sh
bash 04-cnpg-replica.sh                  # CNPG 설치 + Replica 생성
kubectl apply -f 05-cloudflared.yaml
bash 06-verify.sh                        # 노드·DB 복제·터널·Agent 점검
```

평소 상태 확인

```bash
kubectl get nodes
kubectl -n database get cluster coupon-db-onprem      # Replica 상태
kubectl -n coupon get pods -o wide                    # 노드마다 1개씩인지
```

<br>

## 📊테스트 결과

| 항목 | 방법 | 결과 |
| --- | --- | --- |
| 사이트 장애 전환 | AWS 사이트를 내리고 복구 엔진으로 전환 | Replica → **Primary 승격**, 메인 주소 504 → 200 회복, 쿠폰 발급 정상·**중복 발급 차단** 확인 |
| VM 장애 | `onprem-w1` 전원 차단 | 안정화 약 1분 20초 → `internalTrafficPolicy: Local` 적용 후 **약 6초** (실패 1건) |
| 무중단 롤아웃 | 쿠폰 앱 롤아웃 3회 중 계속 요청 | 약 590건 중 **실패 0건** (`preStop` 15초) |
| 승격 시간 개선 | 승격 과정 측정 | 기존 Primary 종료 대기(`smartShutdownTimeout`) 180초 → **10초로 변경** |

전체 플랫폼 기준 MTTD·RTO·RPO는 [팀 저장소 README](https://github.com/KTCloudElderberry)를 참고하세요.

<br>

<details>
<summary><b>설계 상세</b></summary>

### 외부 연결
- **메인 도메인과 Host 헤더:** 장애 시 메인 레코드의 **대상**만 터널 주소로 바꿉니다. Host 헤더는 `elderberry-coupon.com` 그대로이므로 AWS Ingress와 온프렘 터널 경로 모두 메인 이름이 등록되어 있어야 합니다. 대상을 `onprem.` 레코드로 바꾸면 Host가 맞지 않아 404가 납니다.
- **MetalLB 제외, ServiceLB 유지:** cloudflared가 Service를 클러스터 안에서 직접 부르므로 고정 VIP가 필요 없습니다.

### 사이트 간 연결
- **tls-san에 Tailscale IP 추가:** KT가 Tailscale 주소로 k3s API에 접속하므로 API 인증서에 그 주소가 있어야 합니다.
- **같은 LAN 노드는 `--accept-routes` 끔:** 켜면 자기 LAN 대역이 Tailscale 경로로 잡혀 비대칭 라우팅이 생깁니다.

### DB 복제
- **이미지 태그까지 AWS와 일치:** 물리 복제는 데이터 파일을 그대로 복사하므로 OS(glibc) 버전이 다르면 문자열 정렬 규칙이 달라져 인덱스가 깨질 수 있습니다.
- **`sslmode=verify-ca`:** 프록시 주소가 AWS DB 인증서 이름 목록에 없어 `verify-full`은 실패합니다. 암호화와 인증 기관 검증은 유지합니다.
- **DB를 하나만 둔 이유:** AWS 안에 이미 Primary·Standby가 있고, 온프레미스 DB는 두 AZ가 모두 장애일 때만 씁니다.

### 노드 2개와 앱 배치
- **노드 2개, Pod 2개:** 노트북 하나 안이라 노트북 자체의 장애는 막지 못하지만, VM 하나의 장애(OS 문제, kubelet 장애, 재부팅)는 노드 단위로 격리합니다.
- **topologySpreadConstraints:** `maxSkew: 1`, `DoNotSchedule`로 노드마다 1개씩 강제합니다. `nodeTaintsPolicy: Honor`로 장애 노드는 계산에서 빼고, `matchLabelKeys: pod-template-hash`로 롤아웃 중 옛 Pod 때문에 배치가 꼬이지 않게 합니다.
- **`internalTrafficPolicy: Local`:** 각 cloudflared가 같은 노드의 앱으로만 보내 노드 하나를 "터널 + 앱" 한 묶음으로 만듭니다.
- **cloudflared initContainer:** 같은 노드의 앱 `/readyz`가 응답한 뒤에 터널에 붙게 합니다.
- **앱 `preStop` 15초:** 롤아웃 중 옛 Pod가 15초 더 응답하는 동안 새 Pod가 준비됩니다.

### 모니터링
- **NodePort pull 방식을 버린 이유:** 앱 Pod가 2개가 되면 NodePort 하나로는 요청마다 다른 Pod에 붙어 카운터가 섞입니다. push로 바꾸면서 NodePort를 모두 없앴습니다.
- **알림은 `absent_over_time`·`count_over_time`:** push로 받은 지표는 Agent가 죽어도 0이 되지 않고 끊기기만 하며, 마지막 값이 최대 5분간 조회됩니다.

</details>

<br>

## 📦버전 (2026-12-03 기준)

| 구성 요소 | 온프렘 | AWS |
| --- | --- | --- |
| OS | Rocky Linux 8.10 (cgroup v2) | Amazon Linux 2023 |
| Kubernetes | k3s `v1.37.2+k3s1` | EKS 1.36 |
| containerd | `2.3.7-k3s1` | — |
| CloudNativePG 차트 / 오퍼레이터 | `0.29.2` / 1.30.2 | 같음 |
| PostgreSQL 이미지 | `ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie` | 같음 |
| cloudflared | `2026.11.1` | — |
| Prometheus (Agent 모드) | `v3.13.5` | 같음 |
| Tailscale | `1.104.x` | — |

<br>

## 👤담당

| 파트 | 담당 | 주요 작업 |
| --- | --- | --- |
| 온프레미스 | [고준석](https://github.com/jsk1109) | 온프레미스 Standby 클러스터 구축, AWS → 온프렘 DB 실시간 복제, 장애 전환·원복 검증 |

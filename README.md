# elderberry-onprem — 온프렘 standby (k3s)

AWS(active)에 장애가 나면 쿠폰 서비스를 이어받는 **온프렘 대기(standby) 환경**입니다.
노트북 VMware 위의 k3s 클러스터(노드 2개)로 동작합니다.

> 기준일: 2026-11-24

---

## 동작

```
[평소]
  사용자 → elderberry-coupon.com → Cloudflare → aws.elderberry-coupon.com → AWS ALB → EKS 쿠폰 앱
  AWS CNPG Primary(coupon-db) ─(Tailscale Operator 프록시)─▶ 온프렘 CNPG replica (스트리밍 복제)
  온프렘 Prometheus Agent(노드마다) ─(Tailscale, remote_write)─▶ KT Prometheus

[AWS 장애]
  진단 엔진 → 복구 엔진(KT) → 관리자 승인
  → 온프렘 DB 승격 (replica.enabled=false)
  → Cloudflare 메인 레코드의 대상을 온프렘 터널로 변경
  사용자 → elderberry-coupon.com → Cloudflare → cloudflared(온프렘) → 같은 노드의 쿠폰 앱 → 온프렘 DB
```

- 온프렘은 평소에 **읽기 전용 DB 복제본과 앱을 띄워 둔 대기 상태(warm standby)**입니다. 앱은 떠 있지만 사용자 트래픽은 받지 않습니다.
- 장애 판단과 전환은 KT의 진단·복구 엔진이 담당하고, 온프렘은 **전환되는 즉시 받을 수 있는 상태**를 유지하는 역할입니다.

## 도메인

| 도메인 | 용도 | 평소 대상 | 장애 시 대상 |
|---|---|---|---|
| `elderberry-coupon.com` | **메인** (사용자 접속) | `aws.elderberry-coupon.com` (CNAME) | `ad9eb438-2879-4f33-be0b-53b9db2c35cf.cfargotunnel.com` (온프렘 터널) |
| `aws.elderberry-coupon.com` | AWS 직접 (AWS 담당 관리) | ALB | — |
| `onprem.elderberry-coupon.com` | 온프렘 직접 확인 | 온프렘 터널 | — |

- 터널 `elderberry-onprem`의 경로: `onprem.elderberry-coupon.com`, `elderberry-coupon.com` → `http://coupon.coupon.svc.cluster.local:8000`
- Cloudflare SSL/TLS: Full (strict), Always Use HTTPS
- `_aa2451f7…` CNAME(DNS only)은 ACM 인증서 자동 갱신용입니다. **삭제 금지.**

## 구성 요소

### 노드와 네트워크

| 이름 | 역할 | LAN IP | Tailscale IP |
|---|---|---|---|
| `onprem-cp` | k3s control-plane + 워커 (DB 위치) | 192.168.120.51 | 100.76.143.125 |
| `onprem-w1` | k3s 워커 | 192.168.120.52 | 100.95.144.94 |
| `onprem-jenkins` | Jenkins용 VM (k3s 아님) | 192.168.120.53 | 100.114.197.126 |

| 항목 | 값 |
|---|---|
| 온프렘 LAN | `192.168.120.0/24` (VMware NAT, 게이트웨이 `.2`) |
| k3s Pod / Service | `10.42.0.0/16` / `10.43.0.0/16` (flannel VXLAN) |
| AWS VPC | `10.10.0.0/16` |
| Tailscale 태그 | 온프렘 `tag:onprem`, AWS 라우터 `tag:aws`, KT `tag:kt`, AWS DB 프록시 `tag:k8s` |
| KT Prometheus | `100.96.199.122:9090` (`kt-monitoring`) |
| k3s API | `https://100.76.143.125:6443` |

### 워크로드

| 구성 요소 | 네임스페이스 | 개수 / 배치 | 파일 |
|---|---|---|---|
| 쿠폰 앱 `coupon` | `coupon` | 2 / 노드마다 1개 | gitops `apps/coupon/overlays/onprem` (Argo CD `coupon-onprem`) |
| Cloudflare 터널 커넥터 `cloudflared` | `coupon` | 2 / 노드마다 1개 | `05-cloudflared.yaml` |
| CNPG replica `coupon-db-onprem` | `database` | 1 / onprem-cp 고정 (local-path) | `04-cnpg-replica.yaml` |
| Prometheus Agent | `monitoring` | DaemonSet | `k8s/monitoring/prometheus-agent.yaml` |
| node-exporter, kube-state-metrics | `monitoring` | DaemonSet / 1 | helm |
| 복구 엔진 읽기 전용 계정 | `database` | — | `k8s/recovery/recovery-engine-reader.yaml` |

### 저장소 파일

| 파일 | 내용 |
|---|---|
| `00-values.env.example` | 환경 값 예시 (실제 값 `00-values.env`와 `secrets/`는 Git 제외) |
| `01-tailscale.sh` | VM을 tailnet에 연결, LAN 대역 광고 |
| `02-k3s-reconfigure.sh` | tls-san, 방화벽, helm 설정 |
| `04-cnpg-replica.sh` / `.yaml` | CNPG 설치, AWS를 따라가는 replica |
| `05-cloudflared.yaml` | 터널 커넥터 |
| `06-verify.sh` | 전체 점검 |
| `tailscale-acl.hujson` | Tailscale 접근 규칙 (콘솔과 같은 내용 유지) |

## 버전

| 구성 요소 | 온프렘 | AWS |
|---|---|---|
| OS | Rocky Linux 8.10 (cgroup v2) | Amazon Linux 2023 |
| Kubernetes | k3s `v1.37.2+k3s1` | EKS 1.36 |
| containerd | `2.3.7-k3s1` | — |
| CloudNativePG 차트 / 오퍼레이터 | `0.29.2` / 1.30.2 | 같음 |
| PostgreSQL 이미지 | `ghcr.io/cloudnative-pg/postgresql:18.7-system-trixie` | 같음 |
| cloudflared | `2026.11.1` | — |
| Prometheus (Agent 모드) | `v3.13.5` | 같음 |
| prometheus-node-exporter 차트 | `6.0.0` | 같음 |
| kube-state-metrics 차트 | `9.1.0` | 같음 |
| Tailscale | `1.104.x` | — |

---

## 설계 이유

### 외부 연결

- **Cloudflare Tunnel**: 온프렘에는 공인 IP가 없어 바깥에서 들어올 수 없습니다. cloudflared가 안에서 밖으로 먼저 연결을 맺어 두고 그 연결로 요청을 받으므로, 클러스터로 들어오는 포트를 하나도 열지 않습니다.
- **메인 도메인과 Host 헤더**: 장애 시 메인 레코드의 **대상**만 터널 주소로 바꿉니다. 사용자 요청의 Host 헤더는 `elderberry-coupon.com` 그대로이므로, 받는 쪽(AWS ALB의 Ingress host, 온프렘 터널 경로) 모두 메인 이름이 등록되어 있어야 합니다. 대상을 `onprem.` 레코드로 바꾸면 Host가 맞지 않아 404가 납니다.
- **MetalLB 제외, ServiceLB 유지**: cloudflared가 앱 Service를 클러스터 안에서 직접 부르므로 고정 VIP가 필요 없습니다. 구성 요소를 줄여 장애 지점을 줄였습니다.

### 사이트 간 연결 (Tailscale)

- AWS·KT·온프렘 사이 연결을 키 교환과 NAT 통과까지 자동으로 처리합니다. AWS 라우터는 AZ마다 1대씩 둡니다.
- 접근은 태그(`tag:onprem`, `tag:aws`, `tag:kt`) 기준 ACL로 필요한 포트만 허용합니다.
- **tls-san에 Tailscale IP 추가**: KT가 Tailscale 주소로 k3s API에 접속하므로 API 인증서에 그 주소가 있어야 합니다.
- **같은 LAN 노드는 `--accept-routes`를 끔**: 켜면 자기 LAN 대역이 Tailscale 경로(테이블 52)로 잡혀 응답이 엉뚱한 인터페이스로 나가는 비대칭 라우팅이 생깁니다.

### DB 복제

- **CNPG Replica Cluster**: AWS Primary를 물리 스트리밍 복제로 따라갑니다. 지연이 보통 초 단위라 RPO(데이터 손실 허용 시간)를 작게 유지합니다.
- **이미지 태그까지 AWS와 일치**: 물리 복제는 데이터 파일을 그대로 복사하므로, OS(glibc) 버전이 다르면 문자열 정렬 규칙이 달라져 인덱스가 깨질 수 있습니다.
- **`sslmode=verify-ca`**: 프록시 주소가 AWS DB 인증서의 이름 목록에 없어 `verify-full`은 실패합니다. 암호화와 인증 기관 검증은 유지합니다.

### 노드 2개와 앱 배치

- **노드 2개, Pod 2개**: 노트북 하나 안이라 노트북 자체의 장애는 막지 못하지만, VM 하나의 장애(OS 문제, kubelet 장애, 재부팅)는 노드 단위로 격리합니다.
- **topologySpreadConstraints**: Pod를 노드마다 1개씩 강제(`DoNotSchedule`)합니다. `nodeTaintsPolicy: Honor`로 장애 노드는 계산에서 빼서 남은 노드에 몰아서 배치할 수 있게 하고, `matchLabelKeys: pod-template-hash`로 롤아웃 중 옛 Pod 때문에 배치가 꼬이지 않게 합니다.
- **Service `internalTrafficPolicy: Local`**: 각 cloudflared가 같은 노드의 앱으로만 보내 노드 하나를 "터널 + 앱" 한 묶음으로 만듭니다. onprem-w1 전원 차단 시험에서 안정화까지 약 1분 20초 → 약 6초(실패 1건)로 줄었습니다.
- **cloudflared initContainer**: `Local` 정책에서는 같은 노드에 준비된 앱이 없으면 요청이 실패합니다. cloudflared는 시작하자마자 터널에 붙으므로, 같은 노드의 앱 `/readyz`가 응답한 뒤에 시작하게 했습니다.
- **앱 `preStop` 15초**: 롤아웃 중 옛 Pod가 15초 더 응답하는 동안 같은 노드의 새 Pod가 준비됩니다(Kubernetes 1.28부터 종료 중이지만 응답 가능한 엔드포인트로 대체 전달). 롤아웃 3회 측정에서 약 590건 중 실패 0건이었습니다.
- **cgroup v2**: Rocky 8은 기본이 cgroup v1인데, Kubernetes 1.37의 kubelet은 v1에서 시작을 거부합니다. 모든 노드를 부팅 옵션으로 v2로 맞췄습니다.

### 모니터링 (push 방식)

- **Prometheus Agent + remote_write**: 노드마다 Agent가 자기 노드의 Pod만 수집해 KT로 보냅니다. AWS와 같은 파일·같은 지표 이름이라 KT에서 `env` 라벨로 두 환경을 같은 대시보드·알림으로 봅니다.
- **NodePort pull 방식을 버린 이유**: 앱 Pod가 2개가 되면 NodePort 하나로는 요청마다 다른 Pod에 붙어 카운터가 섞이고, 새 노드의 지표도 빠집니다. push로 바꾸면서 NodePort를 모두 없애 들어오는 포트도 줄었습니다.
- **알림은 `absent_over_time`·`count_over_time`**: push로 받은 지표는 Agent가 죽어도 0이 되지 않고 끊기기만 하며, 마지막 값이 최대 5분간 조회됩니다.

### 보안

- **복구 엔진은 읽기 전용 계정**: database 네임스페이스의 Pod와 CNPG Cluster 조회만 허용합니다. 관리자 kubeconfig를 주지 않아 엔진이 탈취돼도 클러스터 전체가 넘어가지 않습니다(최소 권한).
- **DB 승격 전 쓰기 차단 확인**: "AWS 지표가 안 보인다"는 AWS가 멈췄다는 증거가 아닙니다(네트워크만 끊겨도 같음). 양쪽이 동시에 쓰면 split-brain이 생기므로, AWS 쪽 Fencing 확인이나 관리자 승인을 거칩니다.
- **비밀값**: `00-values.env`와 `secrets/`는 Git에서 제외하고, 토큰은 `read -rs`로 입력해 화면과 기록에 남기지 않습니다.

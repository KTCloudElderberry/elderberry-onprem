# 온프렘 standby (k3s) 구축 — B안: Cloudflare + Tailscale

## 완성되면 이렇게 동작한다
```
[평소]   AWS CNPG Primary ──(Tailscale, 내부 NLB:5432)──▶ 온프렘 CNPG replica   (실시간 복제)
         KT Prometheus ──(Tailscale)──▶ 온프렘 node_exporter:9100, Traefik VIP:80
[장애]   사용자 → Cloudflare → cloudflared(온프렘이 미리 맺어 둔 연결) → MetalLB VIP → Traefik → 쿠폰 앱
         KT Control VM ──(Tailscale, k3s API:6443)──▶ replica.enabled=false 로 DB 승격
```

## 순서 (각 단계 끝에 확인 명령이 들어 있음)
| 단계 | 파일 | 하는 일 | 선행 조건 |
|---|---|---|---|
| 0 | `00-values.env` | `<...>` 값 채우기 | AWS VPC 대역·NLB 주소는 AWS 담당에게 받기 |
| 1 | `01-tailscale.sh` | VM을 Tailscale에 붙이고 LAN 대역 광고 | Tailscale auth key |
| 2 | `02-k3s-reconfigure.sh` | 기존 k3s에 설정만 추가 (ServiceLB 끄기, tls-san, 방화벽, helm) | 1단계 (Tailscale IP를 인증서에 넣기 때문) |
| 3 | `03-metallb.sh` | MetalLB 설치, Traefik에 고정 VIP | LAN에서 안 쓰는 IP 확보 |
| 4 | `04-cnpg-replica.sh` | CNPG 설치, AWS를 따라가는 replica 생성 | AWS가 `for-aws-team/` 적용 + 인증서 2개 전달 |
| 5 | `05-cloudflared.yaml` | Cloudflare 터널 커넥터 | Cloudflare에서 터널 생성 |
| 6 | `06-verify.sh` | 전체 점검 | — |
| - | `tailscale-acl.hujson` | 필요한 포트만 허용 | 1단계 직후 콘솔에 적용 |

실행: `chmod +x *.sh && ./01-tailscale.sh` … 순서대로.

## 팀원에게 받아야 할 것 (막히는 지점)
1. **AWS 담당**: `for-aws-team/cnpg-rw-internal-nlb.yaml` 적용 → 내부 NLB 주소, VPC 대역, CNPG 버전·PG 메이저 버전, 복제 인증서 secret 2개
2. **AWS 담당**: AWS Tailscale subnet router가 VPC 대역을 광고하고 있는지 (`--advertise-routes=<VPC_CIDR>`)
3. **Cloudflare 담당**: 터널 토큰, Public Hostname을 `http://<TRAEFIK_VIP>:80` 으로 설정

## DB 승격 (AWS 장애 시, KT Control VM에서 실행)
```bash
kubectl patch cluster coupon-db-onprem -n db --type merge -p '{"spec":{"replica":{"enabled":false}}}'
kubectl get cluster -n db -w      # Primary 로 바뀌는지 확인 → 앱 replicas 늘리기
```
※ 승격 전에 AWS Primary가 정말 죽었는지 확인해야 함 (둘 다 쓰기를 받으면 split-brain).
   팀 설계의 "관리자 승인" 단계가 이 안전장치 역할.

## 알아 둘 설계 이유 (발표용)
- **ServiceLB를 끈 이유**: k3s 기본 LB(Klipper)와 MetalLB가 같은 서비스를 동시에 처리하면 충돌. MetalLB 공식 문서에서 끄라고 명시.
- **MetalLB의 역할**: 트래픽 분산이 아니라 **고정 진입 IP**. KT 헬스체크와 cloudflared가 같은 주소를 계속 보게 함.
- **cloudflared를 쓴 이유**: 온프렘에 공인 IP가 없어서 Cloudflare가 들어올 수 없음. 안에서 밖으로 먼저 연결을 맺는 방식.
- **sslmode=verify-ca**: NLB 주소가 AWS DB 인증서의 이름 목록에 없어서 verify-full은 실패함. 암호화와 CA 검증은 유지.
- **RPO**: 스트리밍 복제라 지연은 보통 초 단위. `06-verify.sh`의 lag 값으로 1분 목표 확인.

## 한계 (팀에 공유할 것)
- 온프렘은 노트북 VM 1대 → 노트북 디스크·전원이 단일 장애점
- Cloudflare 경로는 MetalLB가 없어도 동작함 (cloudflared가 Traefik을 직접 볼 수 있음). MetalLB는 KT·LAN에서 접근할 고정 주소를 위한 것
- 스크립트는 공식 문서 기준으로 작성했지만 실제 VM에서는 아직 실행 전 → 단계마다 확인 명령 결과를 보고 다음으로 넘어갈 것

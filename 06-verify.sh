#!/usr/bin/env bash
# 6단계: 전체 점검 — 발표 전, 장애 훈련 전에 매번 돌린다
source "$(dirname "$0")/00-values.env"
ok(){ echo "  [OK] $1"; }; ng(){ echo "  [실패] $1"; }

echo "1) Tailscale"
tailscale status >/dev/null 2>&1 && ok "tailscaled 동작" || ng "tailscaled 꺼짐"
echo "   AWS 쪽 연결 방식 (direct 여야 함, 'via DERP'면 RPO 위험):"
tailscale status | grep -i -E "aws|kt" || true

echo "2) k3s"
kubectl get nodes --no-headers | grep -q " Ready" && ok "노드 Ready" || ng "노드 NotReady"
kubectl get pods -n kube-system | grep -q svclb && ng "ServiceLB가 아직 켜져 있음" || ok "ServiceLB 꺼짐"

echo "3) MetalLB"
IP=$(kubectl get svc -n kube-system traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
[ "$IP" = "$TRAEFIK_VIP" ] && ok "Traefik VIP = $IP" || ng "Traefik VIP 이상 (현재: ${IP:-없음})"
curl -s -o /dev/null -w "   VIP HTTP 응답 코드: %{http_code}\n" "http://${TRAEFIK_VIP}/" || true

echo "4) DB 복제 (CNPG)"
kubectl get cluster -n db coupon-db-onprem
echo "   복제 지연 (replica에서 마지막 반영 시각과의 차이):"
kubectl exec -n db coupon-db-onprem-1 -c postgres -- \
  psql -U postgres -tAc "SELECT pg_is_in_recovery() AS replica, now() - pg_last_xact_replay_timestamp() AS lag;" \
  || ng "DB 접속 실패"

echo "5) cloudflared"
kubectl get pods -n cloudflare -l app=cloudflared --no-headers | grep -q Running \
  && ok "cloudflared 실행 중" || ng "cloudflared 미실행"

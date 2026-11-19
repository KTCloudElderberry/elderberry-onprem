#!/usr/bin/env bash
# 1단계: 온프렘 VM을 Tailscale 망에 붙이고 subnet router로 만든다
# 왜: AWS(DB 복제)와 KT(모니터링·승격 명령)가 온프렘에 닿는 유일한 길이기 때문
set -euo pipefail
source "$(dirname "$0")/00-values.env"

# 1) 설치 (Rocky 8 지원, 공식 설치 스크립트)
curl -fsSL https://tailscale.com/install.sh | sh
sudo systemctl enable --now tailscaled

# 2) subnet router는 패킷을 다른 대역으로 넘겨야 하므로 IP 포워딩을 켠다
echo 'net.ipv4.ip_forward = 1' | sudo tee /etc/sysctl.d/99-tailscale.conf
sudo sysctl -p /etc/sysctl.d/99-tailscale.conf

# 3) Rocky 기본 방화벽(firewalld)에서 Tailscale 인터페이스를 신뢰 구역에 넣는다
sudo firewall-cmd --permanent --zone=trusted --add-interface=tailscale0
sudo firewall-cmd --reload

# 4) 접속
#   --advertise-routes : 온프렘 LAN(=MetalLB VIP 포함)을 다른 사이트에 알린다
#   --accept-routes    : AWS subnet router가 알린 VPC 대역으로 가는 길을 받는다 (리눅스는 기본이 꺼져 있음)
sudo tailscale up \
  --authkey="${TS_AUTHKEY}" \
  --hostname="${TS_HOSTNAME}" \
  --advertise-routes="${ONPREM_LAN_CIDR}" \
  --accept-routes

echo
echo "[다음 할 일] Tailscale 관리 콘솔에서"
echo "  1) ${TS_HOSTNAME} 의 Edit route settings 에서 ${ONPREM_LAN_CIDR} 승인"
echo "  2) ${TS_HOSTNAME} 의 Disable key expiry 켜기 (발표 전에 연결이 끊기지 않게)"
tailscale ip -4

#!/usr/bin/env bash
# 2단계(수정판): k3s가 이미 설치되어 있으므로 재설치하지 않고 설정만 추가한다
# 확인된 현재 상태: k3s v1.37.2 단일 노드, ServiceLB 켜짐(svclb-traefik), config.yaml 없음
# 반드시 01-tailscale.sh 실행 후에 실행 (Tailscale IP를 API 인증서에 넣기 때문)
set -euo pipefail
source "$(dirname "$0")/00-values.env"
K="/usr/local/bin/k3s kubectl"   # Rocky의 sudo는 /usr/local/bin을 못 찾으므로 전체 경로 사용

TS_IP="$(tailscale ip -4)"
echo "Tailscale IP: ${TS_IP}"

# 0) 현재 설정 백업 (문제 생기면 되돌리기용)
sudo cp /etc/systemd/system/k3s.service ~/k3s.service.bak
echo "백업: ~/k3s.service.bak"

# 1) 방화벽: Pod·Service 대역 신뢰 + Traefik 80/443 (k3s 공식 요구사항)
sudo firewall-cmd --permanent --zone=trusted --add-source=10.42.0.0/16
sudo firewall-cmd --permanent --zone=trusted --add-source=10.43.0.0/16
sudo firewall-cmd --permanent --add-port=80/tcp --add-port=443/tcp
sudo firewall-cmd --reload

# 2) 설정 파일 추가 (기존 ExecStart의 cidr 옵션과 합쳐져서 적용됨)
sudo mkdir -p /etc/rancher/k3s
sudo tee /etc/rancher/k3s/config.yaml > /dev/null <<EOF
write-kubeconfig-mode: "0644"   # sudo 없이 kubectl 쓰기
tls-san:
  - "${TS_IP}"                  # KT가 Tailscale IP로 API 접속
  - "${TS_HOSTNAME}"
  - "onprem-k3s.tail9ff448.ts.net"
EOF

# 3) 재시작 — 실행 중인 Pod는 유지되고, ServiceLB(svclb) Pod만 제거됨
#    이 순간부터 MetalLB 설치 전까지 traefik EXTERNAL-IP 는 <pending> (standby라 영향 없음)
sudo systemctl restart k3s
sleep 20

# 4) sudo 없이 kubectl 쓰도록 설정
mkdir -p ~/.kube && cp /etc/rancher/k3s/k3s.yaml ~/.kube/config
grep -q 'alias kubectl=' ~/.bashrc || echo "alias kubectl='/usr/local/bin/k3s kubectl'" >> ~/.bashrc

# 5) helm 설치 (MetalLB·CNPG용)
if ! command -v helm >/dev/null; then
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
fi

# 6) 확인
echo "--- svclb Pod (없어야 정상) ---"
$K get pods -n kube-system | grep svclb || echo "  없음 (정상)"
echo "--- traefik (EXTERNAL-IP가 <pending>이면 정상, 다음 단계에서 MetalLB가 채움) ---"
$K get svc -n kube-system traefik
echo "--- API 인증서에 Tailscale IP 포함 여부 ---"
echo | openssl s_client -connect 127.0.0.1:6443 2>/dev/null | openssl x509 -noout -text | grep -A1 "Subject Alternative Name"

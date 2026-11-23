#!/usr/bin/env bash
# 4단계: CloudNativePG 설치 + AWS Primary를 따라가는 replica cluster 생성
# 왜: 평소에는 AWS DB를 실시간 복제(RPO 1분 목표)하고, AWS 장애 때 승격해서 쓰기 위함
set -euo pipefail
source "$(dirname "$0")/00-values.env"
DIR="$(dirname "$0")"

# 0) 사전 조건 확인: Tailscale로 AWS DB에 닿는지 먼저 본다 (안 되면 아래는 전부 실패함)
echo "[사전 확인] AWS DB 포트 연결 테스트"
timeout 5 bash -c "</dev/tcp/${AWS_PG_HOST}/5432" \
  && echo "  OK: ${AWS_PG_HOST}:5432 연결됨" \
  || { echo "  실패: Tailscale 경로·ACL·Operator 프록시를 먼저 확인하세요"; exit 1; }

# 1) 오퍼레이터 설치 (EKS와 같은 CNPG 버전을 쓰는 것이 안전 → 김태현 님과 맞추기)
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo update
helm upgrade --install cnpg cnpg/cloudnative-pg \
  --version 0.29.2 --namespace cnpg-system --create-namespace --wait   # AWS와 같은 버전 고정

kubectl create namespace database --dry-run=client -o yaml | kubectl apply -f -

# 2) AWS 클러스터의 복제용 인증서 2개를 받아서 넣는다
#    AWS 쪽에서 아래 명령으로 JSON 파일을 만들어 안전한 경로(예: scp over Tailscale)로 전달받기
#    kubectl get secret ${AWS_PG_CLUSTER}-replication -n database -o json > replication.json
#    kubectl get secret ${AWS_PG_CLUSTER}-ca          -n database -o json > ca.json
#    ※ 개인키가 들어 있으므로 Git·메신저에 올리지 말 것
command -v jq >/dev/null || sudo dnf install -y jq
for f in replication.json ca.json; do
  [ -f "${DIR}/secrets/${f}" ] || { echo "secrets/${f} 가 없습니다. AWS 쪽에서 받아 넣으세요"; exit 1; }
  # AWS 고유 메타데이터를 지우고 db 네임스페이스로 넣는다
  jq 'del(.metadata.namespace, .metadata.resourceVersion, .metadata.uid,
          .metadata.creationTimestamp, .metadata.ownerReferences, .metadata.managedFields,
          .metadata.labels, .metadata.annotations)' \
     "${DIR}/secrets/${f}" | kubectl apply -n database -f -
done

# 3) replica cluster 생성
sed -e "s|__AWS_PG_HOST__|${AWS_PG_HOST}|g" \
    -e "s|__AWS_PG_CLUSTER__|${AWS_PG_CLUSTER}|g" \
    -e "s|__PG_IMAGE__|${PG_IMAGE}|g" \
    "${DIR}/04-cnpg-replica.yaml" | kubectl apply -f -

echo "[확인] 몇 분 뒤 Ready 확인:  kubectl get cluster -n database"

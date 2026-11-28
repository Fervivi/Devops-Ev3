# Comandos rápidos

## Local

```bash
mvn -f backend/pom.xml clean verify
APP_VERSION=local APP_PORT=8088 docker compose up -d --build
docker compose ps
curl http://127.0.0.1:8088/api/health
curl http://127.0.0.1:8088/api/libros
APP_VERSION=local APP_PORT=8088 docker compose down
bash deploy/audit-k8s.sh
```

## Amazon EKS

```bash
# Estado de la aplicación (cada pod debe mostrar 2/2: aplicación + proxy de Istio)
kubectl get pods,svc -n minibiblioteca
kubectl logs deploy/backend -c backend -n minibiblioteca --tail=100
kubectl logs deploy/frontend -c frontend -n minibiblioteca --tail=100

# URL pública del frontend
kubectl get svc frontend -n minibiblioteca -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'

# Historial de versiones desplegadas (commit de cada una) y vuelta atrás
kubectl rollout history deployment/backend -n minibiblioteca
kubectl rollout undo deployment/backend -n minibiblioteca

# Validar la configuración de Istio
istioctl analyze -n minibiblioteca

# Kiali y Prometheus desde el equipo local
kubectl port-forward svc/kiali 20001:20001 -n istio-system --address 127.0.0.1
kubectl port-forward svc/prometheus 9090:9090 -n istio-system --address 127.0.0.1
```

Kiali: http://localhost:20001/kiali/ · Prometheus: http://localhost:9090

Consultas útiles en Prometheus:

```promql
process_cpu_usage{application="minibiblioteca-backend"}
sum(jvm_memory_used_bytes{application="minibiblioteca-backend",area="heap"})
sum(rate(istio_requests_total{destination_workload_namespace="minibiblioteca"}[5m])) by (destination_workload, response_code)
```

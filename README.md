# MiniBiblioteca DevSecOps - Observabilidad en Amazon EKS

Evaluación Parcial N°3 - Ingeniería DevOps (DOY0101) - Observabilidad y entornos reales en DevOps

Integrantes: Fernando Villalobos, Tomás Peña

Extensión del pipeline CI/CD de MiniBiblioteca para desplegar los microservicios en Kubernetes (Amazon EKS) e incorporar observabilidad con Istio, Prometheus y Kiali, un dashboard de métricas en Amazon CloudWatch y políticas de cumplimiento automatizadas.

## Arquitectura

```
                    GitHub Actions (CI/CD)
                            │  imágenes etiquetadas con el SHA
                            ▼
                     Amazon ECR ──────────────┐
                                              ▼
Internet ──► LoadBalancer AWS ──► ┌──────── Amazon EKS (2 nodos t3.medium) ────────┐
                                  │  namespace minibiblioteca (istio-injection)    │
                                  │   frontend (Nginx + Envoy) ──► backend         │
                                  │                               (Spring Boot     │
                                  │                                + Envoy)        │
                                  │  namespace istio-system                        │
                                  │   istiod · Prometheus · Kiali                  │
                                  └────────────────────────────────────────────────┘
                                              │
                     Amazon CloudWatch ◄──────┘  métricas de nodos, LoadBalancer y pipeline
```

- **frontend**: HTML/CSS/JavaScript servido por Nginx. Se expone a Internet con un Service `LoadBalancer` (puerto 80).
- **backend**: Spring Boot 4.1.2 + Java 21. Service `ClusterIP` (puerto 8080), accesible solo dentro del clúster.
- **persistencia**: repositorio en memoria para evitar un contenedor de base de datos.
- **orquestación**: Kubernetes en Amazon EKS (`istio-kiali-lab1`). Docker Compose se mantiene solo para desarrollo local.
- **service mesh**: Istio inyecta un proxy Envoy en cada pod, que gestiona el tráfico y genera métricas sin modificar el código.
- **observabilidad**: Prometheus recolecta las métricas, Kiali visualiza la malla y CloudWatch reúne las métricas clave en un dashboard.
- **registro de imágenes**: Amazon ECR.
- **CI/CD**: GitHub Actions.

El navegador accede al frontend por el DNS del LoadBalancer. Nginx reenvía las rutas `/api/` al Service `backend` usando el DNS interno de Kubernetes.

## Contenedores y Kubernetes

- `backend/Dockerfile`: multi-stage. La primera etapa compila con Maven y la segunda solo contiene el JRE y el JAR, con un usuario sin privilegios.
- `frontend/Dockerfile`: imagen `nginx:alpine` con los archivos estáticos y el proxy hacia el backend.
- `k8s/`: manifiestos de Kubernetes.
  - `namespace.yaml`: namespace `minibiblioteca` con la etiqueta `istio-injection=enabled`.
  - `backend.yaml` y `frontend.yaml`: Deployment y Service de cada microservicio, con probes de salud, límites de CPU/memoria y puertos con nombre `http-` para que Istio reconozca el tráfico HTTP.
- `docker-compose.yml`: levanta los mismos contenedores en el equipo local para desarrollo y pruebas.

## Observabilidad y monitoreo

| Herramienta | Qué muestra | Dónde se ve |
|---|---|---|
| **Prometheus** | Solicitudes por segundo, errores (4xx/5xx) y latencia de cada servicio, a partir de los proxies Envoy. Métricas del backend vía Spring Boot Actuator (`/actuator/prometheus`): CPU, memoria JVM y solicitudes HTTP | Interfaz de Prometheus en el clúster |
| **Kiali** | Topología de la malla (frontend → backend), salud de cada servicio, tasa de errores, latencia, estado de mTLS, logs de los pods y validación de la configuración de Istio | `http://localhost:20001/kiali/` mediante `kubectl port-forward` |
| **Amazon CloudWatch** | Dashboard con cobertura de pruebas, cantidad de pruebas, tiempo de despliegue, CPU/memoria de los nodos y errores 5xx del LoadBalancer | Consola de CloudWatch → Dashboards → `MiniBiblioteca` |
| **kubectl** | Estado de los pods, eventos y logs de cada contenedor | `kubectl get pods`, `kubectl logs` |

Las métricas de cobertura, cantidad de pruebas y tiempo de despliegue las publica el propio pipeline en CloudWatch en cada despliegue, por lo que el dashboard muestra su evolución en el tiempo.

## Pipeline CI/CD

Archivo: `.github/workflows/ci-cd.yml`. Los jobs se encadenan con `needs`, por lo que si uno falla los siguientes no se ejecutan.

| Job | Qué hace | Se detiene si... |
|---|---|---|
| 1. Snyk - Dependencias | Analiza las dependencias Maven y publica `snyk-report.json` | Hay una vulnerabilidad Critical |
| 2. JUnit Mockito y JaCoCo | Ejecuta las pruebas unitarias y genera el reporte de cobertura | Falla una prueba o la cobertura baja del 80% |
| 3. SonarQube Cloud | Analiza calidad del código, importa la cobertura y espera el Quality Gate | El Quality Gate falla |
| 4. Docker Compose y Smoke Test | Construye las imágenes, levanta el stack y prueba `/api/health` y `/api/libros` | La aplicación no responde |
| 5. Auditoría de cumplimiento | Revisa los manifiestos de Kubernetes con `deploy/audit-k8s.sh` | Un contenedor corre como root, no tiene límites de recursos o probes, o usa la etiqueta `latest` |
| 6. Deploy Amazon EKS | Solo en push a `main`: publica las imágenes en ECR, aplica los manifiestos, espera el rollout, ejecuta `istioctl analyze`, hace un smoke test y envía las métricas del despliegue a CloudWatch | El rollout falla, Istio reporta errores de configuración o la aplicación no responde |

Flujo de trabajo: se trabaja en la rama `dev`, se crea un Pull Request hacia `main` (se ejecutan los jobs 1 al 5 y el deploy queda Skipped) y al hacer merge se ejecuta todo y se despliega.

El deploy solo se ejecuta cuando la variable `EKS_CLUSTER_NAME` está configurada. Así el pipeline no falla cuando el clúster está apagado o eliminado.

Además, **Dependabot** (`.github/dependabot.yml`) revisa cada semana las dependencias de Maven, GitHub Actions y las imágenes Docker, y abre Pull Requests que pasan por el mismo pipeline.

## Políticas de cumplimiento y bloqueos

- **Snyk** bloquea el pipeline si encuentra una vulnerabilidad Critical. El reporte se publica igual como artifact para revisarlo.
- **SonarQube Cloud** bloquea si el Quality Gate falla (`sonar.qualitygate.wait=true`).
- **JaCoCo** hace fallar el build si la cobertura de líneas es menor al 80%.
- **Auditoría de manifiestos** (`deploy/audit-k8s.sh`): exige contenedores sin root, límites de CPU/memoria, probes de salud y versiones de imagen fijas.
- **Istio**: `istioctl analyze` valida la configuración de la malla durante el despliegue.
- **Branch protection**: la rama `main` exige Pull Request y que todos los checks estén en verde antes del merge.
- Las credenciales (Snyk, Sonar y AWS) se guardan como GitHub Secrets, nunca en el código.
- El backend no se publica a Internet; solo el frontend queda expuesto por el LoadBalancer.

## Calidad

- Pruebas unitarias con JUnit 5 y Mockito para el servicio, el controller (MockMvc) y el repositorio.
- JaCoCo genera la cobertura y el build falla si la cobertura de líneas es menor al 80% (regla en `backend/pom.xml`).
- SonarQube Cloud evalúa bugs, vulnerabilidades, code smells, duplicación y cobertura.
- El smoke test valida que la aplicación funciona antes de desplegar, y se repite en EKS después del despliegue.

## Trazabilidad

- Cada ejecución del pipeline queda asociada a un commit y a su Pull Request o push.
- Las imágenes se publican en ECR etiquetadas con el SHA del commit, y los Deployments de Kubernetes usan esa etiqueta, por lo que se puede saber exactamente qué commit está desplegado (`kubectl rollout history`).
- Los reportes de Snyk y JaCoCo quedan como artifacts de cada ejecución.
- Las métricas de cada despliegue (cobertura, pruebas y duración) quedan registradas en CloudWatch.
- EKS no compila nada: despliega las mismas imágenes que se probaron en el pipeline.

## Cómo apoyan la toma de decisiones

| Situación | Herramienta | Decisión que permite |
|---|---|---|
| Aumenta la tasa de errores después de un despliegue | Kiali / Prometheus | Identificar qué servicio falla y volver a la versión anterior (`kubectl rollout undo`) |
| La latencia del backend sube | Kiali / Prometheus | Revisar los logs del pod y evaluar más réplicas o más recursos |
| CPU o memoria cerca del límite | CloudWatch / Actuator | Ajustar los `requests` y `limits` o el tamaño de los nodos |
| Baja la cobertura de pruebas | CloudWatch / JaCoCo | Agregar pruebas antes de nuevas funcionalidades; el pipeline ya bloquea bajo el 80% |
| El tiempo de despliegue crece | CloudWatch | Revisar qué etapa del pipeline se demora y optimizarla |
| Vulnerabilidad o Quality Gate fallido | Snyk / SonarQube | El cambio no llega a producción hasta corregirlo |

## Por qué este diseño

- **EKS** entrega Kubernetes administrado: AWS gestiona el plano de control y los nodos, sin instalar ni configurar servidores a mano.
- **Istio** agrega observabilidad y seguridad (mTLS) a la comunicación entre servicios sin modificar el código de la aplicación.
- **Prometheus y Kiali** se instalan dentro del clúster con los addons oficiales de Istio, por lo que el monitoreo queda listo junto con la malla.
- **CloudWatch** reúne en un solo dashboard las métricas de infraestructura y las del pipeline.
- El trabajo pesado (compilar, probar y construir imágenes) sigue ocurriendo en GitHub Actions; EKS solo ejecuta las imágenes ya validadas.

## Configuración en GitHub

Settings → Secrets and variables → Actions:

| Tipo | Nombre | Uso |
|---|---|---|
| Secret | `SNYK_TOKEN` | Análisis de dependencias |
| Secret | `SONAR_TOKEN` | Análisis de SonarQube Cloud |
| Secret | `AWS_ACCESS_KEY_ID` | Credencial temporal de Learner Lab |
| Secret | `AWS_SECRET_ACCESS_KEY` | Credencial temporal de Learner Lab |
| Secret | `AWS_SESSION_TOKEN` | Credencial temporal de Learner Lab |
| Variable | `SONAR_PROJECT_KEY` | Proyecto en SonarQube Cloud |
| Variable | `SONAR_ORGANIZATION` | Organización en SonarQube Cloud |
| Variable | `EKS_CLUSTER_NAME` | Nombre del clúster; si no existe, el deploy se omite |

Las credenciales de Learner Lab vencen al terminar cada sesión, por lo que deben actualizarse antes de desplegar.

## Comandos locales

```bash
# Pruebas y cobertura
mvn -B -f backend/pom.xml clean verify

# Levantar la aplicación con Docker Compose
APP_VERSION=local APP_PORT=8088 docker compose up -d --build
curl http://127.0.0.1:8088/api/health
curl http://127.0.0.1:8088/api/libros

# Auditoría de los manifiestos de Kubernetes
bash deploy/audit-k8s.sh
```

## Preparación de Amazon EKS

Se sigue la guía del curso (Learner Lab, región `us-east-1`):

1. Crear el clúster `istio-kiali-lab1` con el rol `LabEksClusterRole` y el grupo de nodos `istio-kiali-nodes1` (2 × `t3.medium`) con el rol `LabEksNodeRole`.
2. En AWS CloudShell, conectar `kubectl` e instalar Istio con el perfil demo:

```bash
aws eks update-kubeconfig --region us-east-1 --name istio-kiali-lab1
istioctl install --set profile=demo -y
kubectl apply -f ~/istio-1.32.0/samples/addons/prometheus.yaml
kubectl apply -f ~/istio-1.32.0/samples/addons/kiali.yaml
```

3. Configurar en GitHub los secrets de AWS y la variable `EKS_CLUSTER_NAME` (`istio-kiali-lab1`). El pipeline se encarga del resto: crea el repositorio ECR `minibiblioteca` la primera vez, publica las imágenes, despliega, valida la malla y actualiza el dashboard `MiniBiblioteca` en CloudWatch.
4. Abrir Kiali desde el equipo local:

```bash
kubectl port-forward svc/kiali 20001:20001 -n istio-system --address 127.0.0.1
```

Al terminar, eliminar el LoadBalancer, el grupo de nodos y el clúster para no consumir el presupuesto de Learner Lab.

## Evidencias

Capturas tomadas durante el despliegue en Amazon EKS (Learner Lab, 28-11-2026). El clúster se eliminó después para no consumir presupuesto; el código y el pipeline permiten volver a levantarlo.

### Despliegue en Kubernetes (IE2)

Aplicación accesible por el LoadBalancer de AWS y pods con el proxy de Istio (`2/2`). El historial muestra el commit que generó cada versión y `istioctl analyze` no reporta problemas.

![Aplicación en EKS](docs/evidencias/01-app-en-eks.jpg)
![Pods, servicios e historial de versiones](docs/evidencias/02-kubectl-pods-y-versiones.png)

### Monitoreo con Kiali y Prometheus (IE1)

Topología de la malla con tasa de solicitudes y porcentaje de error por conexión, y salud de cada aplicación.

![Kiali - grafo de tráfico](docs/evidencias/03-kiali-grafo-trafico.jpg)
![Kiali - salud de las aplicaciones](docs/evidencias/04-kiali-salud-aplicaciones.jpg)

Métricas en Prometheus: solicitudes por servicio y código de respuesta, CPU y memoria heap de cada pod del backend.

![Prometheus - solicitudes por código](docs/evidencias/05-prometheus-solicitudes.jpg)
![Prometheus - CPU del backend](docs/evidencias/06-prometheus-cpu-backend.jpg)
![Prometheus - memoria del backend](docs/evidencias/07-prometheus-memoria-backend.jpg)

### Dashboard de métricas clave (IE3)

Dashboard `MiniBiblioteca` en CloudWatch, creado y actualizado por el pipeline: cobertura, tiempo de despliegue, despliegues, CPU, memoria, solicitudes y errores, más métricas continuas de los nodos y del LoadBalancer.

![CloudWatch - pipeline y microservicio](docs/evidencias/08-cloudwatch-dashboard-pipeline-y-app.jpg)
![CloudWatch - infraestructura](docs/evidencias/09-cloudwatch-dashboard-infraestructura.jpg)

### Pipeline y cumplimiento (IE5 e IE6)

Pipeline completo con la auditoría de cumplimiento aprobada y el despliegue en EKS:

![Pipeline exitoso](docs/evidencias/10-pipeline-deploy-eks-exitoso.jpg)

Pipeline detenido: en el primer análisis de `main` el Quality Gate de SonarQube Cloud no entregó un resultado OK, el job 3 falló y los jobs de Docker, auditoría y despliegue no se ejecutaron, por lo que nada llegó al clúster.

![Pipeline detenido por el Quality Gate](docs/evidencias/11-pipeline-detenido-quality-gate.jpg)

## Conclusiones

El proyecto MiniBiblioteca integra contenedores, pruebas automatizadas y análisis de seguridad en un mismo flujo de GitHub Actions. Las etapas están conectadas para detener el proceso cuando una validación falla, lo que permite detectar problemas antes de llegar al despliegue. Las 12 pruebas y la regla de cobertura mínima del 80% establecen una base verificable para controlar la calidad del backend.

Docker Compose permite coordinar el frontend y el backend mediante una red compartida y un healthcheck. La construcción de imágenes en GitHub Actions reduce el trabajo que debe realizar la EC2, mientras que los límites de memoria y CPU mantienen el diseño cercano a los recursos de una instancia pequeña. El uso del SHA del commit como versión permite relacionar las imágenes con el código que las originó.

La configuración del pipeline debe acompañarse de evidencia de su ejecución: análisis aprobados, pruebas exitosas y comprobación de la aplicación desplegada. El repositorio en memoria simplifica este laboratorio, pero los datos no persisten al reiniciar el backend. Estas condiciones delimitan el alcance académico de la solución y los aspectos que habría que revisar para un uso más amplio.

### Reflexión personal - Fernando Villalobos

Al trabajar en MiniBiblioteca pude relacionar las pruebas, la seguridad y los contenedores con el proceso de entrega de una aplicación. La revisión del pipeline me ayudó a comprender la función de cada etapa y por qué un error debe impedir que continúen las siguientes. También pude distinguir entre una prueba que falla, una vulnerabilidad detectada y un problema de configuración, como la ausencia de un token.

Mi participación se centró en revisar y ajustar el pipeline, incorporar pruebas y comprobar el funcionamiento local con Docker. Este trabajo me permitió comprender mejor cómo los reportes de cobertura y los logs sirven para revisar resultados y encontrar la causa de un fallo. Como aspecto por mejorar, considero necesario registrar las evidencias de cada validación y comprobar el recorrido completo hasta EC2, para respaldar con resultados lo que describe la documentación.

### Reflexión personal - Tomás Peña

Durante el proyecto MiniBiblioteca pude reforzar mis conocimientos sobre Docker y GitHub Actions, principalmente en la organización de los contenedores y la automatización del pipeline CI/CD. Al revisar la estructura y configuración de la aplicación, pude comprender mejor cómo se comunican el frontend y el backend, además de la importancia de realizar pruebas y validaciones antes de desplegar los cambios.

También pude analizar el funcionamiento de herramientas como Snyk, SonarQube y JaCoCo, comprendiendo cómo ayudan a detectar vulnerabilidades y evaluar la calidad del código. Esta experiencia me permitió entender mejor la relación entre las pruebas automatizadas, la seguridad y el despliegue en AWS EC2.

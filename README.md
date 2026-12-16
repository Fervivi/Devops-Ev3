# MiniBiblioteca DevSecOps - Observabilidad en Amazon EKS

Examen Final Transversal - Ingeniería DevOps (DOY0101)

Proyecto trabajado durante el semestre: estrategia de ramas (EP1), pipeline CI/CD con Docker y seguridad (EP2) y despliegue observable en Kubernetes (EP3), integrados y ampliados para el examen.

Integrantes: Fernando Villalobos, Tomás Peña

Pipeline CI/CD de MiniBiblioteca con estrategia de ramas Git Flow simplificada, pruebas unitarias dentro de contenedores, análisis de seguridad (Snyk, Gitleaks, SonarQube, Dependabot), pruebas de aceptación, publicación en Docker Hub y despliegue con aprobación manual en Kubernetes (Amazon EKS), con observabilidad mediante Istio, Prometheus, Kiali y Amazon CloudWatch.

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
- **registro de imágenes**: Docker Hub (`fervivi/minibiblioteca-backend` y `fervivi/minibiblioteca-frontend`, públicas) y Amazon ECR (desde donde EKS descarga las imágenes).
- **CI/CD**: GitHub Actions.

El navegador accede al frontend por el DNS del LoadBalancer. Nginx reenvía las rutas `/api/` al Service `backend` usando el DNS interno de Kubernetes.

## Contenedores y Kubernetes

- `backend/Dockerfile`: multi-stage. La primera etapa compila con Maven y la segunda solo contiene el JRE y el JAR, con un usuario sin privilegios.
- `frontend/Dockerfile`: imagen `nginxinc/nginx-unprivileged:alpine`, ejecutada sin root en el puerto 8080, con los archivos estáticos y el proxy hacia el backend.
- `k8s/`: manifiestos de Kubernetes.
  - `namespace.yaml`: namespace `minibiblioteca` con la etiqueta `istio-injection=enabled`.
  - `backend.yaml` y `frontend.yaml`: Deployment y Service de cada microservicio, con probes de salud, límites de CPU/memoria y puertos con nombre `http-` para que Istio reconozca el tráfico HTTP.
- `docker-compose.yml`: levanta los mismos contenedores en el equipo local para desarrollo y pruebas.

## Observabilidad y monitoreo

| Herramienta | Qué muestra | Dónde se ve |
|---|---|---|
| **Prometheus** | Solicitudes por segundo, errores (4xx/5xx) y latencia de cada servicio, a partir de los proxies Envoy. Métricas del backend vía Spring Boot Actuator (`/actuator/prometheus`): CPU, memoria JVM y solicitudes HTTP | Interfaz de Prometheus en el clúster |
| **Kiali** | Topología de la malla (frontend → backend), salud de cada servicio, tasa de errores, latencia, estado de mTLS, logs de los pods y validación de la configuración de Istio | `http://localhost:20001/kiali/` mediante `kubectl port-forward` |
| **Amazon CloudWatch** | Dashboard con cobertura de pruebas, tiempo de despliegue, CPU de los nodos, CPU y memoria heap del backend y errores 5xx del LoadBalancer | Consola de CloudWatch → Dashboards → `MiniBiblioteca` |
| **kubectl** | Estado de los pods, eventos y logs de cada contenedor | `kubectl get pods`, `kubectl logs` |

Las métricas de cobertura y tiempo de despliegue las publica el propio pipeline en CloudWatch en cada despliegue, por lo que el dashboard muestra su evolución en el tiempo.

## Estrategia de ramas

Se usa **Git Flow simplificado**. El detalle, la justificación frente a GitHub Flow, trunk-based y Git Flow completo, y las convenciones de commits y pull requests están en [`docs/ESTRATEGIA_RAMAS.md`](docs/ESTRATEGIA_RAMAS.md).

| Rama | Propósito |
|---|---|
| `main` | Producción. Cada merge despliega en EKS (con aprobación) y publica `latest` en Docker Hub |
| `develop` | Integración. Cada push ejecuta todas las validaciones y publica en Docker Hub |
| `feature/*` | Una funcionalidad. Nace de `develop` y vuelve a `develop` por pull request |
| `hotfix/*` | Corrección urgente. Nace de `main`, vuelve a `main` por pull request y luego se integra en `develop` |

Ninguna de las dos ramas permanentes acepta push directo. Los pull requests a `main` además requieren la aprobación de la otra persona del equipo.

## Pipeline CI/CD

Archivo: `.github/workflows/ci-cd.yml`. Se ejecuta en cada **push a `develop` o `main`** y en cada **pull request hacia `develop` o `main`**. Los jobs se encadenan con `needs`, por lo que si uno falla los siguientes no se ejecutan.

| Job | Qué hace | Se detiene si... |
|---|---|---|
| 1. Snyk - Dependencias | Analiza las dependencias Maven y publica `snyk-report.json` | Hay una vulnerabilidad Critical |
| 6. Gitleaks - Secretos | Corre en paralelo desde el inicio y revisa el historial de commits buscando tokens, claves o contraseñas | Encuentra un secreto expuesto |
| 2. JUnit Mockito y JaCoCo | Ejecuta las pruebas unitarias **dentro de un contenedor** `maven:3.10-eclipse-temurin-21-alpine` (la misma imagen de la etapa de build del Dockerfile) y genera la cobertura | Falla una prueba o la cobertura baja del 80% |
| 3. SonarQube Cloud | Analiza calidad del código, importa la cobertura y espera el Quality Gate (en pull requests y en `main`) | El Quality Gate falla |
| 4. Docker Compose y Smoke Test | Construye las imágenes, levanta el stack y prueba `/api/health` y `/api/libros` | La aplicación no responde |
| 5. Auditoría de cumplimiento | Revisa los manifiestos de Kubernetes con `deploy/audit-k8s.sh` | Un contenedor corre como root, no tiene límites de recursos o probes, o usa la etiqueta `latest` |
| 7. Pruebas de aceptación | Levanta la aplicación con las mismas imágenes del job 4 y valida 7 criterios de aceptación (`tests/aceptacion.sh`) | Falla un criterio de aceptación |
| 8. Publicar en Docker Hub | Solo en push: publica las imágenes probadas con las etiquetas `<sha>` y `<rama>` (y `latest` en `main`) | Faltan las credenciales o falla la publicación |
| 9. Deploy Amazon EKS | Solo en push a `main` y **después de la aprobación manual** del environment `production`: publica en ECR, aplica los manifiestos, espera el rollout, ejecuta `istioctl analyze`, hace un smoke test y envía las métricas a CloudWatch (con rollback automático si falla) | El rollout falla, Istio reporta errores de configuración o la aplicación no responde |

Los números de los jobs 1 a 5 se mantienen desde la evaluación anterior porque la protección de ramas exige los checks por su nombre; los jobs nuevos se agregaron como 6 a 9.

El deploy solo se ejecuta cuando la variable `EKS_CLUSTER_NAME` está configurada. Así el pipeline no falla cuando el clúster está apagado o eliminado.

Además, **Dependabot** (`.github/dependabot.yml`) revisa cada semana las dependencias de Maven, GitHub Actions y las imágenes Docker, y abre Pull Requests que pasan por el mismo pipeline.

Maven descarga las dependencias desde el espejo oficial de Maven Central en Google Cloud (`backend/.mvn/settings.xml`), porque Maven Central responde con error 429 (demasiadas solicitudes) a las IP compartidas de GitHub Actions. Por el mismo motivo, los jobs que descargan imágenes base (2 y 4) inician sesión en Docker Hub antes de hacerlo: así el límite de descargas es por cuenta y no por IP.

## Políticas de cumplimiento y bloqueos

- **Snyk** bloquea el pipeline si encuentra una vulnerabilidad Critical. El reporte se publica igual como artifact para revisarlo.
- **SonarQube Cloud** bloquea si el Quality Gate falla (`sonar.qualitygate.wait=true`).
- **JaCoCo** hace fallar el build si la cobertura de líneas es menor al 80%.
- **Auditoría de manifiestos** (`deploy/audit-k8s.sh`): exige contenedores sin root, límites de CPU/memoria, probes de salud y versiones de imagen fijas.
- **Istio**: `istioctl analyze` valida la configuración de la malla durante el despliegue.
- **Gitleaks** bloquea la construcción de imágenes si encuentra un secreto en el historial de commits.
- **Pruebas de aceptación**: el deploy depende de que se cumplan los 7 criterios de aceptación.
- **Branch protection**: `main` y `develop` exigen pull request y los 7 checks en verde (Snyk, Gitleaks, pruebas, SonarQube, Docker, auditoría y aceptación). `main` exige además 1 aprobación, y las reglas también se aplican a los administradores.
- **Environment `production`**: el deploy queda en espera hasta que un revisor autorizado lo apruebe, y solo la rama `main` puede desplegar en él.
- Las credenciales (Snyk, Sonar, Docker Hub y AWS) se guardan como GitHub Secrets, nunca en el código.
- El backend no se publica a Internet; solo el frontend queda expuesto por el LoadBalancer.

## Calidad

- Pruebas unitarias con JUnit 5 y Mockito para el servicio, el controller (MockMvc) y el repositorio, ejecutadas dentro de un contenedor.
- JaCoCo genera la cobertura y el build falla si la cobertura de líneas es menor al 80% (regla en `backend/pom.xml`).
- SonarQube Cloud evalúa bugs, vulnerabilidades, code smells, duplicación y cobertura.
- El smoke test valida que la aplicación funciona antes de desplegar, y se repite en EKS después del despliegue.
- Las pruebas de aceptación (`tests/aceptacion.sh`) prueban la aplicación completa como un usuario: portada, health, catálogo, detalle, error 404 controlado, resumen coherente y que las métricas internas no queden expuestas.

## Trazabilidad

- Cada ejecución del pipeline queda asociada a un commit y a su Pull Request o push.
- Las imágenes se publican en Docker Hub y en ECR etiquetadas con el SHA del commit, y los Deployments de Kubernetes usan esa etiqueta, por lo que se puede saber exactamente qué commit está desplegado (`kubectl rollout history`).
- Los reportes de Snyk y JaCoCo quedan como artifacts de cada ejecución.
- Las métricas de cada despliegue (cobertura, pruebas y duración) quedan registradas en CloudWatch.
- EKS no compila nada: despliega las mismas imágenes que se probaron en el pipeline.
- Cada cambio entra por una rama `feature/*` o `hotfix/*` y un pull request, por lo que el historial muestra qué se cambió, por qué (mensaje del commit) y quién lo aprobó.

## Cómo apoyan la toma de decisiones

| Situación | Herramienta | Decisión que permite |
|---|---|---|
| Aumenta la tasa de errores después de un despliegue | Kiali / Prometheus | Identificar qué servicio falla y volver a la versión anterior (`kubectl rollout undo`) |
| La latencia del backend sube | Kiali / Prometheus | Revisar los logs del pod y evaluar más réplicas o más recursos |
| CPU o memoria cerca del límite | CloudWatch / Actuator | Ajustar los `requests` y `limits` o el tamaño de los nodos |
| Baja la cobertura de pruebas | CloudWatch / JaCoCo | Agregar pruebas antes de nuevas funcionalidades; el pipeline ya bloquea bajo el 80% |
| El tiempo de despliegue crece | CloudWatch | Revisar qué etapa del pipeline se demora y optimizarla |
| Vulnerabilidad o Quality Gate fallido | Snyk / SonarQube | El cambio no llega a producción hasta corregirlo |
| Secreto expuesto en un commit | Gitleaks | Revocar la credencial y quitarla del historial antes de continuar |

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
| Secret | `DOCKERHUB_USERNAME` | Usuario de Docker Hub |
| Secret | `DOCKERHUB_TOKEN` | Token de acceso de Docker Hub (Read & Write) |
| Variable | `SONAR_PROJECT_KEY` | Proyecto en SonarQube Cloud |
| Variable | `SONAR_ORGANIZATION` | Organización en SonarQube Cloud |
| Variable | `EKS_CLUSTER_NAME` | Nombre del clúster; si no existe, el deploy se omite |

Las credenciales de Learner Lab vencen al terminar cada sesión, por lo que deben actualizarse antes de desplegar.

Settings → Environments → `production`: revisores requeridos (Fervivi y Tom-P22), solo la rama `main` puede desplegar y los administradores no pueden saltarse la regla.

Settings → Branches: reglas de protección para `main` y `develop` (ver [Políticas de cumplimiento y bloqueos](#políticas-de-cumplimiento-y-bloqueos)).

## Comandos locales

```bash
# Pruebas y cobertura dentro de un contenedor (igual que en el pipeline)
docker run --rm -v "$PWD/backend:/app" -w /app maven:3.10-eclipse-temurin-21-alpine mvn -B clean verify

# Levantar la aplicación con Docker Compose
APP_VERSION=local APP_PORT=8088 docker compose up -d --build
curl http://127.0.0.1:8088/api/health
curl http://127.0.0.1:8088/api/libros

# Pruebas de aceptación contra la aplicación levantada (requiere curl y jq)
bash tests/aceptacion.sh http://127.0.0.1:8088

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

La Evaluación 3 permitió extender MiniBiblioteca desde un pipeline de construcción y pruebas hacia un despliegue en Amazon EKS con observabilidad y controles de cumplimiento. Las imágenes conservan la etiqueta del commit que las originó y Kubernetes mantiene el historial de despliegues, lo que permite relacionar el código con la versión ejecutada en el clúster.

Istio, Prometheus y Kiali permiten observar la comunicación entre el frontend y el backend, revisar la salud de las aplicaciones y consultar métricas de tráfico, CPU y memoria. El dashboard de CloudWatch reúne la cobertura de pruebas, la duración del despliegue y muestras del comportamiento del backend. Esta información ayuda a identificar errores y a evaluar ajustes de recursos a partir de mediciones.

Los controles de Snyk, SonarQube Cloud, JaCoCo y la auditoría de manifiestos establecen condiciones antes del despliegue. Las evidencias muestran tanto una ejecución exitosa como una ejecución detenida en la etapa de Sonar. El laboratorio demuestra la importancia de acompañar la automatización con resultados verificables y de distinguir entre una aplicación disponible y una aplicación cuyo comportamiento se puede observar. La solución conserva un alcance académico: utiliza datos en memoria y requiere preparar nuevamente la infraestructura para repetir la práctica.

### Reflexión personal - Fernando Villalobos

En esta evaluación profundicé en la relación entre el pipeline y el funcionamiento de la aplicación después del despliegue. Trabajar con EKS, Istio, Prometheus y Kiali me ayudó a comprender cómo se conectan los servicios y cómo las métricas permiten revisar su comportamiento. También pude relacionar el SHA del commit con las imágenes y las revisiones de Kubernetes, entendiendo mejor la trazabilidad de cada cambio.

La revisión de las evidencias me permitió distinguir entre comprobar que los pods están disponibles y analizar el tráfico, los errores y el consumo de recursos. El pipeline detenido en Sonar muestra por qué las validaciones deben completarse antes de desplegar. Como aspecto por mejorar, considero necesario documentar con más detalle las causas de los fallos y conservar los logs junto con las capturas, para que los resultados puedan revisarse incluso después de eliminar el clúster del laboratorio.

### Reflexión personal - Tomás Peña

Con MiniBiblioteca entendí el despliegue como un proceso completo. Ver cómo SonarQube frenó el pipeline me hizo ver para qué sirven los filtros de calidad antes de publicar un cambio, y comprendí que el SHA del commit no es solo un código más en GitHub, sino la forma de saber qué versión exacta quedó corriendo en AWS.

También aprendí a leer mejor Kubernetes: cuando los pods salían en 2/2, entendí que tanto la app como el proxy Envoy estaban listos. Luego, al mirar la comunicación entre frontend y backend en Kiali y las solicitudes o errores en Prometheus, pude conectar todo eso con lo que realmente pasaba al usar la aplicación.

Como punto a mejorar, me gustaría soltarme más leyendo esas métricas. En una próxima ocasión haría varias consultas al listado de libros y miraría cómo se refleja ese tráfico en Kiali y Prometheus. Así podría entender mejor qué me muestra cada herramienta.

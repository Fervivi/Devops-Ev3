# Estrategia de ramas y convenciones

## Modelo elegido: Git Flow simplificado

```
hotfix/*  ──────────────●─────────────┐
                        │ PR          │ merge de vuelta
main      ●─────────────●─────────────┼──────●──── (deploy a EKS)
           \                          │     ↑ PR develop → main
develop     ●──────●──────────●───────●─────●
                  ↑ PR        ↑ PR
feature/*   ●─────●   ●───────●
```

| Rama | Propósito | Se crea desde | Se integra en | ¿Qué ejecuta el pipeline? |
|---|---|---|---|---|
| `main` | Código en producción. Solo recibe PR revisados. | — | — | Validaciones de CI + **deploy a EKS** |
| `develop` | Integración de funcionalidades terminadas. Siempre debe compilar y pasar las pruebas. | `main` | `main` (por PR) | Validaciones de CI (sin deploy). SonarQube no se repite: ya se validó en el PR* |
| `feature/<descripcion>` | Una funcionalidad o mejora. Vida corta. | `develop` | `develop` (por PR) | Validaciones de CI en el PR |
| `hotfix/<descripcion>` | Corrección urgente de algo que ya está en producción. | `main` | `main` (por PR) y luego `develop` | Validaciones de CI en el PR; deploy al llegar a `main` |

\* El plan gratuito de SonarQube Cloud solo entrega el Quality Gate de `main` y de los pull requests.
Como todo cambio entra a `develop` por un PR que ya pasó el Quality Gate, en el push a `develop`
el job de SonarQube omite el análisis en vez de fallar.

Ninguna rama permanente (`main`, `develop`) acepta push directo: los cambios entran solo por pull request
con los checks obligatorios en verde (Snyk, Gitleaks, pruebas con cobertura, SonarQube, Docker y auditoría).

| Protección en GitHub | `develop` | `main` |
|---|---|---|
| PR obligatorio y sin push directo | ✅ | ✅ |
| Checks de CI obligatorios | ✅ | ✅ |
| 1 aprobación de la otra persona del equipo | — | ✅ |
| Reglas aplican también a administradores | ✅ | ✅ |

Además, el job de deploy usa el environment **`production`**: solo la rama `main` puede desplegar
en él, y el despliegue queda **en espera hasta que un revisor (Fervivi o Tom-P22) lo apruebe**.

## Por qué este modelo y no otro

| Estrategia | Ventaja | Por qué no la elegimos |
|---|---|---|
| **GitHub Flow** (solo `main` + ramas cortas) | Muy simple | Cada merge a `main` va directo a producción. No hay una etapa de integración donde juntar varias features y validarlas antes de desplegar. |
| **Trunk-based** (todos integran en `main` varias veces al día) | Integración continua real, menos conflictos | Necesita *feature flags* y una suite de pruebas muy madura para no romper producción. Es excesivo para un equipo de 2 personas y un proyecto académico. |
| **Git Flow completo** (con `release/*`) | Control total de versiones | Las ramas `release/*` agregan trabajo sin aportar valor: no publicamos versiones numeradas, cada merge a `main` es una entrega. |
| **Git Flow simplificado** ✅ | Separa producción (`main`) de integración (`develop`) y permite corregir producción sin esperar a `develop` (`hotfix/*`) | Es la que usamos |

Así el despliegue a EKS (que cuesta tiempo y presupuesto del Learner Lab) solo ocurre desde `main`,
mientras que `develop` recibe la validación completa de calidad y seguridad en cada push.

## Flujo de trabajo

**Nueva funcionalidad**

```bash
git checkout develop && git pull
git checkout -b feature/escaneo-secretos
# ... cambios y commits ...
git push -u origin feature/escaneo-secretos
# PR: feature/escaneo-secretos → develop
```

**Entrega a producción**: PR `develop → main`. Al hacer merge se ejecuta el deploy.

**Hotfix**

```bash
git checkout main && git pull
git checkout -b hotfix/texto-portada
# ... corrección y commit ...
git push -u origin hotfix/texto-portada
# PR: hotfix/texto-portada → main
# Después: PR main → develop, para que develop no pierda la corrección
```

## Convención de commits

Usamos [Conventional Commits](https://www.conventionalcommits.org/):

```
<tipo>(<alcance opcional>): <resumen en imperativo>

<cuerpo: qué se cambió, por qué y qué decisión se tomó>
```

| Tipo | Uso |
|---|---|
| `feat` | Nueva funcionalidad |
| `fix` | Corrección de un error |
| `ci` | Cambios en el pipeline de GitHub Actions |
| `docs` | Documentación |
| `test` | Pruebas |
| `build` | Dockerfile, Maven, dependencias |
| `refactor` | Cambio interno sin alterar el comportamiento |

Ejemplo:

```
ci: ejecutar pipeline en develop

Se agrega develop a los triggers de push y pull_request.
Decisión: el deploy sigue restringido a main para no gastar
recursos del Learner Lab con código aún no aprobado.
```

## Convención de pull requests

- **Título**: igual que un commit (`feat: publicar imagen en Docker Hub`).
- **Descripción**: qué cambia, por qué y cómo se probó.
- **Requisitos para el merge**: todos los checks en verde. Los PR a `main` necesitan además
  la aprobación de la otra persona del equipo (GitHub no permite aprobar el PR propio).
- **Merge**: *merge commit*, para conservar en el historial de qué rama vino cada cambio.
- Después del merge se borra la rama `feature/*` o `hotfix/*`.

# Electronics Store (English below)

🇪🇸 Español · 🇬🇧 [English below](#english)

![Arquitectura de Electronics Store](assets/01Diagram_eStore_ES.png)

🎬 **Video de la prueba en AWS real** (catálogo, login con Cognito, pedido e historial):

[![Video: Electronics Store funcionando en AWS real](assets/06VideoPoster.png)](https://youtu.be/TtEgKp5rehM)

Tienda online ficticia de electrónica, construida como proyecto de portfolio de seguridad y cloud. No procesa pagos reales: es la excusa para mostrar un ciclo completo de **construcción segura** (Fase 1), sobre el que después se apoya un proyecto de monitoreo, detección y respuesta (Fase 2).

> **Transparencia:** diseñé la arquitectura y tomé las decisiones, pero soy nuevo escribiendo código e infraestructura. Usé Claude (IA) para generar código y comandos, y yo los ejecuté, probé y depuré. Cada cambio pasa por una rama, un pull request y un CI en verde, y cada herramienta elegida tiene documentadas las alternativas descartadas y el motivo.

## Estado actual

| Estado | Qué |
|---|---|
| ✅ **Funciona en local** | Frontend con Nginx, API de Productos, API de Pedidos, PostgreSQL, login con Amazon Cognito (sobre el emulador Floci) con MFA opcional por TOTP, e historial de pedidos por usuario |
| ☁️ **Probado en AWS real (us-east-2)** | El 30 de diciembre de 2026 la tienda completa corrió en AWS real: Kubernetes en EKS 1.35 con el frontend, Productos y Pedidos, base RDS PostgreSQL 18.7 y login con Cognito. Desde una dirección pública con HTTPS se vio el catálogo, se inició sesión, se hizo un pedido y se abrió el historial. El acceso estaba restringido a una sola IP. Al terminar la sesión se destruyó todo con Terraform y se verificó que no quedara nada con costo |
| ✅ **Automatizado en CI** | Tests unitarios y de integración (PostgreSQL real, seguridad por filas y validación de tokens contra Floci), análisis estático con Semgrep, escaneo con Trivy (dependencias, secretos, configuración e imágenes), búsqueda de secretos con gitleaks, revisión de los Dockerfiles con hadolint, SBOM con Syft, revisión de las políticas IAM de Terraform con Checkov, DAST pasivo con OWASP ZAP sobre el frontend, validación de los manifiestos de Kubernetes (kubeconform y kube-linter) y un escaneo semanal programado |
| ✅ **Infraestructura como código** | Un solo código de Terraform para Floci y AWS real, con una guarda que frena si la cuenta no es la esperada. Cubre Cognito, repositorios ECR, RDS, roles IAM, Secrets Manager, AWS Budgets, el cluster EKS, el certificado de ACM y el balanceador público. Las capas con costo (EKS, balanceador, endpoints) se encienden con variables y se destruyen al terminar cada sesión |
| ✅ **Probado en kind** | Manifiestos de Kubernetes con Gateway API como entrada, políticas de red, el secreto de la base montado como archivo y el estándar Pod Security «restricted» (17 de 17 controles en verde). En EKS la entrada es un Ingress de clase `alb` administrado por el AWS Load Balancer Controller |
| 📐 **Planificado** | Fase 2 (monitoreo, detección y respuesta) sobre este mismo despliegue, HSTS, verificación completa del certificado de la base y Docker Compose leyendo de Secrets Manager |

**La aplicación corre en AWS real solo mientras dura una sesión de prueba.** Hoy está apagada: lo que queda entre sesiones, sin costo relevante, es el certificado de ACM, Cognito, los 4 repositorios ECR, la red y los presupuestos. La dirección pública responde únicamente durante una sesión y solo desde una IP autorizada.

## Arquitectura

- **Entrada pública (AWS real):** un Application Load Balancer con HTTPS (certificado de ACM validado por DNS) que crea el AWS Load Balancer Controller a partir de un Ingress de clase `alb`. Solo escucha en el puerto 443, y su grupo de seguridad admite una única IP.
- **Frontend:** plantilla Electro (HTML/Bootstrap, sin React), servida por Nginx sin root, que es el único punto de entrada de las APIs (`/api/products` y `/api/orders`). En local también reenvía el login (`/idp`) al emulador; en AWS real el navegador usa el endpoint oficial de Cognito.
- **Productos:** API en Python (FastAPI) con un catálogo de 5 categorías y 21 productos de ejemplo.
- **Pedidos:** API en Python (FastAPI). Cada usuario ve solo sus pedidos, y el precio y el total se calculan siempre en el servidor.
- **Usuarios:** delegado a Amazon Cognito (registro, login y verificación en dos pasos opcional con TOTP). No hay un servicio propio.
- **Datos:** PostgreSQL con un rol de base distinto para cada servicio: local en Compose y Amazon RDS (PostgreSQL 18.7) en subredes privadas en AWS real.
- **Local:** un solo `docker-compose.yml` levanta todo, incluido Floci.
- **Infraestructura:** Terraform, con un único código para el emulador y para AWS real; cada entorno se elige con su archivo de valores.
- **Kubernetes:** manifiestos en `k8s/` y valores del controlador en `helm/`. En EKS la entrada es un Ingress de clase `alb`; en kind se probó con Gateway API. Incluyen políticas de red y el secreto de la base como archivo.

## Seguridad aplicada

**Aplicación**
- Validación de cada token en el servidor (firma, emisor, tipo, cliente y vencimiento). Al probarlo contra el Cognito real se corrigió la validación de los identificadores de clave, y quedó cubierto con tests.
- Permisos mínimos por servicio en la base y seguridad por filas (Row-Level Security) para aislar los pedidos de cada usuario.
- Límites de uso: 10 pedidos por hora por usuario y 30 solicitudes por minuto por IP en Nginx.
- Nginx sin versión visible y con cabeceras de seguridad (CSP, nosniff, Referrer-Policy, Permissions-Policy, COOP y CORP). En AWS real, CORS admite solo el origen de la dirección pública.
- Nada sensible en el navegador: el frontend nunca decide precios ni totales, y los datos externos se insertan como texto, nunca como HTML.

**Contenedores y dependencias**
- Contenedores sin root, con sistema de archivos de solo lectura y sin capacidades innecesarias; imágenes con versión fija.
- Dependencias de Python fijadas con hashes; librerías de CDN con `integrity`.
- Las imágenes se escanean con Trivy en cada cambio, y el CI falla si aparece una vulnerabilidad alta o crítica con corrección disponible.
- Repositorios ECR con etiquetas inmutables y escaneo al subir cada imagen.

**Pipeline y repositorio**
- `main` está protegida: nada entra sin pull request y sin que pasen las comprobaciones del CI. Se probó que un push directo es rechazado.
- Trivy se instala con un binario de versión fija y SHA256 verificado, sin acciones de terceros; las acciones de GitHub están fijadas por commit.
- Checkov revisa las políticas IAM de Terraform en cada cambio (controles CKV_AWS_109, CKV_AWS_49 y CKV_AWS_63) y ZAP baseline revisa el frontend, ambos dentro del CI. Los manifiestos de la entrada pública también pasan por kubeconform y kube-linter.
- Sin credenciales en el código: todo sale de variables de entorno o de Secrets Manager.

**Infraestructura**
- Una guarda de Terraform compara la cuenta en uso con la esperada y frena el plan si no coinciden (probada en ambos sentidos).
- Dos roles con AssumeRole: uno de solo lectura permanente y otro de mayor privilegio para uso puntual, con MFA obligatorio y sesión de 1 hora.
- En AWS real la red es propia: una VPC con subredes privadas para el cluster y la base, y subredes públicas solo para el balanceador; el grupo de seguridad por defecto no tiene reglas.
- El balanceador solo acepta HTTPS en el puerto 443 desde la IP autorizada (el puerto 80 está cerrado) y usa una política TLS que exige TLS 1.2 o superior.
- Base de datos cifrada y no pública; claves generadas por Terraform y guardadas en Secrets Manager; cada servicio lee su secreto con permiso de solo lectura sobre ese secreto.
- Todo lo que cuesta se destruye al terminar cada sesión y se verifica que no quede nada prendido.

![Recursos que Terraform creó en AWS real](assets/03TF_StateList.png)

![Checkov: 19 chequeos aprobados y 0 fallidos](assets/04Checkov.png)

![CI completo en verde en el merge del PR #22](assets/05PR22.png)

## Lo que encontró una revisión

Antes de dar por buena una etapa, se revisa. En una de esas revisiones apareció un fallo real: el rol de administración temporal podía modificar su propia política y darse permisos de administrador total. Se corrigió quitándole todas las acciones de escritura de IAM, y quedó documentado. También se detectaron vulnerabilidades en las imágenes base, que se actualizaron, y una regla de Semgrep que marcaba un falso positivo, que se silenció solo en esa línea y con el motivo escrito. Desde entonces, Checkov revisa las políticas IAM en cada cambio.

La prueba en AWS real encontró otro: con el Cognito verdadero, el servicio de Pedidos respondía 401 a todos los tokens válidos, porque su validación rechazaba los identificadores de clave reales, que pueden incluir los caracteres `+`, `/` y `=`. Contra el emulador pasaba. Se corrigió, se agregaron tests (uno con un identificador con formato real y otro que confirma que los valores peligrosos siguen rechazados) y se volvió a probar.

## AWS real: qué se hizo y qué sigue

El destino es una cuenta de AWS dedicada, con presupuestos y avisos de costo, donde los recursos con costo existen solo mientras se trabaja. Ya se hizo, en una sesión de prueba el 30 de diciembre de 2026:

1. Red propia, EKS, RDS, Cognito y el balanceador público con certificado, creados con Terraform.
2. La aplicación completa corriendo: catálogo, login, pedido e historial desde una dirección con HTTPS.
3. Cabeceras de seguridad, CORS y reglas de red comprobadas desde afuera.
4. Destrucción de todo al terminar y verificación de que no quedaba nada prendido.

Falta: la Fase 2, HSTS (hoy el balanceador termina TLS y no lo envía), verificar el certificado de la base en cada conexión y sumar logs de acceso y WAF al balanceador.

El vínculo con la Fase 2 será ese rol de solo lectura permanente y el de mayor privilegio de uso puntual, mediante AWS STS AssumeRole.

## Límites declarados

1. La aplicación corre en AWS real solo durante sesiones de prueba y hoy está apagada. La dirección pública admite una única IP autorizada: no es un sitio abierto al público.
2. El emulador no evalúa las políticas de IAM ni la condición de MFA. En la cuenta real, el rol de administración temporal exige MFA y no se pudo asumir con la sesión de la línea de comandos; quedó sin usar antes que debilitar el control. Además, la cuenta no permite contraseñas para usuarios IAM.
3. Docker Compose sigue leyendo las claves de la base desde un archivo `.env` local; Secrets Manager se usa desde el código de los servicios y desde Terraform.
4. ZAP (DAST) es pasivo y solo revisa el frontend dentro del CI: las APIs y la base no participan en ese escaneo, ni se lo corrió contra AWS real.
5. El balanceador no envía HSTS, y no tiene WAF ni logs de acceso configurados.
6. La conexión a la base usa el modo definido en `DB_SSLMODE`; la verificación completa del certificado de RDS (`verify-full`) está pendiente.
7. No hay pagos: la tienda no procesa transacciones reales.
8. Las imágenes de los productos son provisorias y se van a reemplazar.

## Estructura

- `frontend/`: sitio estático (plantilla Electro) y configuración de Nginx.
- `services/productos/` y `services/pedidos/`: APIs y sus tests.
- `terraform/`: infraestructura como código.
- `k8s/` y `helm/`: manifiestos de Kubernetes y valores del controlador del balanceador.
- `.github/workflows/`: pipeline de CI y escaneo programado.

## Licencias

El código propio se rige por la licencia del repositorio (`LICENSE`). La plantilla Electro conserva su licencia en `frontend/LICENSE.txt` y mantiene el enlace «Designed By HTML Codex» que ella exige.

Los archivos `.github/crd-schemas/secrets-store.csi.x-k8s.io/secretproviderclass_v1.json` y `.github/crd-schemas/gateway.networking.k8s.io/gatewayclass_v1.json`, `gateway_v1.json` y `httproute_v1.json` son copias locales de esquemas del repositorio `datreeio/CRDs-catalog` (commit `04af58d`), con licencia MIT, Copyright (c) 2022 datree.io. Solo los usa la validación de manifiestos del CI (kubeconform).

---

<a id="english"></a>

# Electronics Store — English

![Electronics Store architecture](assets/02Diagram_eStore_EN.png)

🎬 **Real AWS test video** (catalog, Cognito login, order and order history):

[![Video: Electronics Store running on real AWS](assets/06VideoPoster.png)](https://youtu.be/TtEgKp5rehM)

A fictional online electronics store built as a security and cloud portfolio project. It processes no real payments: it is the excuse to show a full **secure build** cycle (Phase 1), on top of which a monitoring, detection and response project (Phase 2) will be built.

> **Transparency:** I designed the architecture and made the decisions, but I am new to writing code and infrastructure. I used Claude (AI) to generate code and commands, and I ran, tested and debugged them. Every change goes through a branch, a pull request and a green CI, and every tool I picked has its discarded alternatives and the reason documented.

## Current status

| Status | What |
|---|---|
| ✅ **Works locally** | Nginx frontend, Products API, Orders API, PostgreSQL, Amazon Cognito login (on the Floci emulator) with optional TOTP MFA, and per-user order history |
| ☁️ **Tested on real AWS (us-east-2)** | On 30 December 2026 the full store ran on real AWS: Kubernetes on EKS 1.35 with the frontend, Products and Orders, an RDS PostgreSQL 18.7 database and Cognito login. From a public HTTPS address I browsed the catalog, signed in, placed an order and opened the order history. Access was restricted to a single IP. When the session ended everything was destroyed with Terraform and I verified that nothing that costs money was left running |
| ✅ **Automated in CI** | Unit and integration tests (real PostgreSQL, row-level security and token validation against Floci), static analysis with Semgrep, Trivy scans (dependencies, secrets, configuration and images), secret detection with gitleaks, Dockerfile linting with hadolint, an SBOM with Syft, Terraform IAM policy review with Checkov, passive DAST with OWASP ZAP on the frontend, Kubernetes manifest validation (kubeconform and kube-linter) and a scheduled weekly scan |
| ✅ **Infrastructure as code** | One Terraform codebase for Floci and real AWS, with a guard that stops if the account is not the expected one. It covers Cognito, ECR repositories, RDS, IAM roles, Secrets Manager, AWS Budgets, the EKS cluster, the ACM certificate and the public load balancer. The layers that cost money (EKS, load balancer, endpoints) are switched on with variables and destroyed at the end of each session |
| ✅ **Tested on kind** | Kubernetes manifests with Gateway API as the entry point, network policies, the database secret mounted as a file and the Pod Security "restricted" standard (17 of 17 controls passing). On EKS the entry point is an `alb` class Ingress managed by the AWS Load Balancer Controller |
| 📐 **Planned** | Phase 2 (monitoring, detection and response) on this same deployment, HSTS, full verification of the database certificate and Docker Compose reading from Secrets Manager |

**The application runs on real AWS only for the length of a test session.** Today it is switched off: what stays between sessions, at no relevant cost, is the ACM certificate, Cognito, the 4 ECR repositories, the network and the budgets. The public address answers only during a session and only from an authorized IP.

## Architecture

- **Public entry point (real AWS):** an Application Load Balancer with HTTPS (ACM certificate validated through DNS), created by the AWS Load Balancer Controller from an `alb` class Ingress. It listens only on port 443, and its security group admits a single IP.
- **Frontend:** Electro template (HTML/Bootstrap, no React) served by a non-root Nginx, the single entry point to the APIs (`/api/products` and `/api/orders`). Locally it also forwards login (`/idp`) to the emulator; on real AWS the browser uses the official Cognito endpoint.
- **Products:** Python API (FastAPI) with a catalog of 5 categories and 21 sample products.
- **Orders:** Python API (FastAPI). Each user sees only their own orders, and price and total are always computed on the server.
- **Users:** delegated to Amazon Cognito (sign-up, login and optional TOTP two-step verification). There is no custom service.
- **Data:** PostgreSQL with a different database role for each service: local in Compose and Amazon RDS (PostgreSQL 18.7) in private subnets on real AWS.
- **Local:** a single `docker-compose.yml` starts everything, Floci included.
- **Infrastructure:** Terraform, one codebase for the emulator and for real AWS; each environment is chosen with its own values file.
- **Kubernetes:** manifests in `k8s/` and controller values in `helm/`. On EKS the entry point is an `alb` class Ingress; on kind it was tested with Gateway API. They include network policies and the database secret as a file.

## Security applied

**Application**
- Every token is validated on the server (signature, issuer, type, client and expiry). Testing against the real Cognito exposed a flaw in the key id validation; it was fixed and is covered by tests.
- Least-privilege database roles per service and Row-Level Security to isolate each user's orders.
- Rate limits: 10 orders per hour per user and 30 requests per minute per IP in Nginx.
- Nginx hides its version and sends security headers (CSP, nosniff, Referrer-Policy, Permissions-Policy, COOP and CORP). On real AWS, CORS admits only the origin of the public address.
- Nothing sensitive in the browser: the frontend never decides prices or totals, and external data is inserted as text, never as HTML.

**Containers and dependencies**
- Containers run without root, with a read-only filesystem and no unnecessary capabilities; images use pinned versions.
- Python dependencies are pinned with hashes; CDN libraries carry `integrity`.
- Images are scanned with Trivy on every change, and CI fails on any high or critical vulnerability that has a fix.
- ECR repositories with immutable tags and scanning on every image push.

**Pipeline and repository**
- `main` is protected: nothing is merged without a pull request and the CI checks passing. A direct push was tested and rejected.
- Trivy is installed from a pinned binary with a verified SHA256, with no third-party actions; GitHub Actions are pinned by commit.
- Checkov reviews the Terraform IAM policies on every change (controls CKV_AWS_109, CKV_AWS_49 and CKV_AWS_63) and ZAP baseline scans the frontend, both inside CI. The public entry point manifests also go through kubeconform and kube-linter.
- No credentials in the code: everything comes from environment variables or Secrets Manager.

**Infrastructure**
- A Terraform guard compares the account in use with the expected one and stops the plan if they differ (tested both ways).
- Two roles with AssumeRole: a permanent read-only one and a higher-privilege one for one-off use, with mandatory MFA and a 1-hour session.
- On real AWS the network is dedicated: a VPC with private subnets for the cluster and the database, and public subnets only for the load balancer; the default security group has no rules.
- The load balancer accepts HTTPS only on port 443 from the authorized IP (port 80 is closed) and uses a TLS policy that requires TLS 1.2 or higher.
- The database is encrypted and not public; passwords are generated by Terraform and stored in Secrets Manager; each service reads its own secret with read-only permission on it.
- Everything that costs money is destroyed at the end of each session, and I verify that nothing is left running.

![Resources Terraform created on real AWS](assets/03TF_StateList.png)

![Checkov: 19 checks passed and 0 failed](assets/04Checkov.png)

![Full CI green on the merge of PR #22](assets/05PR22.png)

## What a review found

Before accepting a stage, it is reviewed. One of those reviews found a real flaw: the temporary admin role could edit its own policy and grant itself full administrator rights. It was fixed by removing every IAM write action from that role, and documented. The reviews also found vulnerabilities in the base images, which were updated, and a Semgrep false positive, which was silenced only on that line with the reason written next to it. Since then, Checkov reviews the IAM policies on every change.

The test on real AWS found another one: with the real Cognito, the Orders service answered 401 to every valid token, because its validation rejected the real key ids, which can contain the characters `+`, `/` and `=`. It passed against the emulator. It was fixed, tests were added (one with a real-format key id and another confirming that dangerous values are still rejected) and it was tested again.

## Real AWS: what was done and what is next

The target is a dedicated AWS account, with budgets and cost alerts, where resources that cost money exist only while I work. Already done, in a test session on 30 December 2026:

1. A dedicated network, EKS, RDS, Cognito and the public load balancer with a certificate, all created with Terraform.
2. The full application running: catalog, login, order and history from an HTTPS address.
3. Security headers, CORS and network rules checked from the outside.
4. Everything destroyed at the end, and a check that nothing was left running.

Still to do: Phase 2, HSTS (today the load balancer terminates TLS and does not send it), verifying the database certificate on every connection, and adding access logs and a WAF to the load balancer.

The link with Phase 2 will be that permanent read-only role and the higher-privilege one for one-off use, through AWS STS AssumeRole.

## Declared limits

1. The application runs on real AWS only during test sessions and is switched off today. The public address admits a single authorized IP: it is not a site open to the public.
2. The emulator does not evaluate IAM policies or the MFA condition. In the real account, the temporary admin role requires MFA and could not be assumed with the command-line session; it was left unused rather than weaken the control. The account also does not allow passwords for IAM users.
3. Docker Compose still reads the database passwords from a local `.env` file; Secrets Manager is used from the services' code and from Terraform.
4. ZAP (DAST) is passive and scans only the frontend inside CI: the APIs and the database are not part of that scan, and it was not run against real AWS.
5. The load balancer does not send HSTS, and has no WAF or access logs configured.
6. The database connection uses the mode set in `DB_SSLMODE`; full verification of the RDS certificate (`verify-full`) is pending.
7. There are no payments: the store processes no real transactions.
8. Product images are temporary and will be replaced.

## Structure

- `frontend/`: static site (Electro template) and Nginx configuration.
- `services/productos/` and `services/pedidos/`: APIs and their tests.
- `terraform/`: infrastructure as code.
- `k8s/` and `helm/`: Kubernetes manifests and load balancer controller values.
- `.github/workflows/`: CI pipeline and scheduled scan.

## Licenses

The project's own code is covered by the repository license (`LICENSE`). The Electro template keeps its license in `frontend/LICENSE.txt` and keeps the "Designed By HTML Codex" link that it requires.

The files `.github/crd-schemas/secrets-store.csi.x-k8s.io/secretproviderclass_v1.json` and `.github/crd-schemas/gateway.networking.k8s.io/gatewayclass_v1.json`, `gateway_v1.json` and `httproute_v1.json` are local copies of schemas from the `datreeio/CRDs-catalog` repository (commit `04af58d`), MIT License, Copyright (c) 2022 datree.io. They are used only by the CI manifest validation (kubeconform).

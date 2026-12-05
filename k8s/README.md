# DearVoice Kubernetes 인프라

로컬 클러스터(Docker Desktop Kubernetes)에서 먼저 띄우고, 나중에 클라우드로 옮길 수 있도록
특정 환경에 묶이지 않는 기본 YAML 로 작성했습니다.

## 폴더 구조

```
k8s/
├── kustomization.yaml          # kubectl apply -k k8s 로 한 번에 적용
├── namespace.yaml              # dearvoice 네임스페이스
├── backend-deployment.yaml     # Django(gunicorn) + Service(backend-service.yaml)
├── backend-migrate-job.yaml    # DB 마이그레이션 Job (배포 때 한 번 실행)
├── frontend-deployment.yaml    # nginx + React 빌드 + Service(frontend-service.yaml)
├── celery-worker-deployment.yaml
├── celery-beat-deployment.yaml
├── config/
│   ├── backend-configmap.yaml       # 비밀이 아닌 backend 설정
│   ├── backend-secret.example.yaml  # backend 비밀 값 예시 (복사해서 사용)
│   └── mysql-secret.example.yaml    # MySQL 계정 예시 (복사해서 사용)
├── scripts/
│   ├── create-secrets.ps1      # backend/.env 로 실제 Secret 만들기 (Windows · Mac)
│   └── create-secrets.sh       # 같은 기능의 bash 버전 (Linux)
├── mysql/                      # MySQL 8.0 StatefulSet + Service (PVC 5Gi)
├── redis/                      # Redis 7 StatefulSet + Service (PVC 1Gi)
├── ingress/
│   └── ingress.yaml            # 경로별 라우팅 규칙 (/api 등 → backend, / → frontend)
├── ingress-controller/
│   └── traefik.yaml            # Traefik Ingress Controller (클러스터에 한 번만 설치)
└── examples/
    └── dummy-apps.yaml         # [테스트용] 라우팅 확인용 임시 backend / frontend
```

## 용어 한 줄 정리

| 용어 | 뜻 |
| --- | --- |
| Namespace | 클러스터 안의 폴더. DearVoice 리소스는 모두 `dearvoice` 에 둡니다. |
| StatefulSet | 데이터를 가진 앱(DB)용 배포 방식. 파드 이름(`mysql-0`)과 디스크가 고정됩니다. |
| PVC | 디스크 요청서. 파드가 다시 떠도 데이터가 남습니다. |
| Service | 파드에 붙는 고정 주소. 클러스터 안에서 `mysql`, `redis` 라는 이름으로 접속합니다. |
| ConfigMap / Secret | 환경변수 묶음. 비밀이 아닌 값은 ConfigMap, 비밀 값은 Secret 에 둡니다. |
| Ingress | 외부 요청을 경로(`/api` 등)에 따라 알맞은 Service 로 보내는 규칙입니다. |

## 처음 한 번: 로컬 클러스터 준비

1. 관리자 PowerShell 에서 `wsl --install --no-distribution` 실행 후 재부팅
2. `winget install -e --id Docker.DockerDesktop`
3. Docker Desktop → Settings → Kubernetes → Enable Kubernetes → Apply
4. 확인: `kubectl config use-context docker-desktop` → `kubectl get nodes` 에서 `Ready`

## 배포 순서

이미지는 Jenkins 가 develop·main merge 때 Docker Hub 에 올린 `dearvoice/dearvoice-backend:latest`,
`dearvoice/dearvoice-frontend:latest` 를 씁니다.

```powershell
# 0) Ingress Controller(Traefik) 설치 (클러스터마다 처음 한 번만)
kubectl apply -f k8s/ingress-controller/traefik.yaml

# 1) 네임스페이스를 먼저 만들고 backend/.env 로 실제 Secret 만들기 (mysql-secret, backend-secret, google-tts-key)
kubectl apply -f k8s/namespace.yaml
powershell -ExecutionPolicy Bypass -File k8s/scripts/create-secrets.ps1
#    (Linux 는 bash k8s/scripts/create-secrets.sh 를 씁니다. 아래 "Secret 만들기 스크립트" 참고)

# 2) 임시 앱을 띄운 적이 있으면 먼저 지우기 (selector 가 달라 실제 Deployment 적용이 막힙니다)
kubectl -n dearvoice delete deployment,service -l dearvoice/dummy=true

# 3) 미리 확인 후 전체 적용 (MySQL, Redis, backend, frontend, Celery, migrate Job, Ingress)
kubectl apply -k k8s --dry-run=server
kubectl apply -k k8s

# 4) 마이그레이션 Job 완료 기다리기 (MySQL 이 뜨기 전 1~2번 실패한 뒤 성공하는 것은 정상)
kubectl -n dearvoice wait --for=condition=complete job/backend-migrate --timeout=180s

# 5) 상태 확인 (모든 파드가 Running, READY 1/1 이면 성공)
kubectl -n dearvoice get pods,jobs,pvc,svc
```

> Secret 은 `kubectl apply -k k8s` 보다 먼저 만듭니다. 늦게 만들면 파드가 `CreateContainerConfigError` 로 기다리고
> migrate Job 은 재시도 횟수(6번)를 다 써서 실패할 수 있습니다.

### migrate Job 다시 실행하기

완료된 Job 은 같은 YAML 을 다시 apply 해도 다시 실행되지 않습니다.
새 마이그레이션이 생겼거나 이미지를 바꿨으면 Job 을 지우고 다시 적용합니다.

```powershell
kubectl -n dearvoice delete job backend-migrate
kubectl apply -k k8s
```

### 실제 앱 동작 확인

```powershell
curl.exe -s -o NUL -w "%{http_code}" http://localhost/                 # 200 (프론트 화면)
curl.exe -s -o NUL -w "%{http_code}" http://localhost/api/auth/me/     # 401 (토큰 없음)
curl.exe -s -o NUL -w "%{http_code}" http://localhost/admin/login/     # 200
```

- 회원가입 `POST /api/auth/signup/` (`user_id`, `email`, `password`, `nickname`) → 201
- 로그인 `POST /api/auth/login/` (`user_id`, `password`) → 200, access 토큰 발급
- 토큰으로 `/api/auth/me/`, `/api/letters/list/`, `/skyvoice/letters/list/` → 200
- `/health/` 는 Ingress 규칙에 없어서 밖에서 부르면 프론트 화면이 나옵니다. backend 상태는 `kubectl get pods` 로 봅니다.

### Secret 만들기 스크립트 (`scripts/create-secrets.ps1` · `scripts/create-secrets.sh`)

`backend/.env` 를 읽어서 Secret 3개를 만듭니다. 비밀 값은 화면에 출력하지 않고 파일로도 남기지 않습니다.
두 스크립트는 똑같이 동작합니다. 실행 환경에 맞는 것을 고르면 됩니다.

```bash
# Windows (PowerShell)
powershell -ExecutionPolicy Bypass -File k8s/scripts/create-secrets.ps1

# Mac (PowerShell 설치 후 실행)
brew install --cask powershell
pwsh -File k8s/scripts/create-secrets.ps1

# Linux (bash)
bash k8s/scripts/create-secrets.sh

# .env 위치를 직접 지정
bash k8s/scripts/create-secrets.sh -EnvFile "$BACKEND_ENV_FILE"
```

- 옵션은 두 스크립트가 같습니다. `-EnvFile` (기본 `backend/.env`) · `-Namespace` (기본 `dearvoice`) · `-MysqlUser` (기본 `dearvoice_dev`)

| Secret | 내용 |
| --- | --- |
| `mysql-secret` | MySQL 계정. **이미 있으면 그대로 둡니다.** 없으면 비밀번호를 무작위로 만듭니다. |
| `backend-secret` | `.env` 의 비밀 값 + `mysql-secret` 의 DB 계정 (`DB_USER`, `DB_PASSWORD`) |
| `google-tts-key` | `.env` 의 `GOOGLE_APPLICATION_CREDENTIALS` 경로에 있는 키 파일. 상대 경로면 `.env` 가 있는 폴더(`backend/`) 기준으로 찾습니다. |

- `.env` 의 `DB_USER` / `DB_PASSWORD` 는 내 PC 의 MySQL 용이라 쓰지 않습니다.
  클러스터 안 MySQL 계정은 `mysql-secret` 이 기준입니다.
- 다시 실행해도 안전합니다. `.env` 를 고쳤으면 다시 실행한 뒤 backend 를 재시작합니다.
  `kubectl -n dearvoice rollout restart deployment/backend`
- 예시 값(`your-...`, `change-me`) 그대로이거나 빠진 키는 `[경고]` 로 알려줍니다.
- MySQL 은 **처음 시작할 때만** 계정을 만듭니다. `mysql-secret` 을 지우고 새로 만들면
  DB 안의 비밀번호와 달라져 접속이 안 됩니다. 처음부터 다시 하려면 PVC 까지 지워야 합니다.
- 스크립트 없이 직접 만들고 싶으면 `config/*-secret.example.yaml` 을 복사해서 값을 채운 뒤
  `kubectl apply -f` 로 적용해도 됩니다. (복사본은 git 에 올라가지 않음)

## 연결 확인

```powershell
# Redis: PONG 이 나오면 성공
kubectl -n dearvoice exec redis-0 -- redis-cli ping

# MySQL: 클러스터 안에서 임시 클라이언트 파드로 접속 (비밀번호를 물어봅니다)
kubectl -n dearvoice run mysql-client --rm -it --image=mysql:8.0 --restart=Never -- mysql -h mysql -u dearvoice_dev -p dearvoice_db

# 내 PC 에서 접속하고 싶을 때: 로컬 MySQL80 이 3306 을 쓰므로 13306 으로 연결
kubectl -n dearvoice port-forward svc/mysql 13306:3306
```

## backend 가 받을 환경변수 (backend/.env 기준)

| 키 | 위치 | 비고 |
| --- | --- | --- |
| DEBUG, ALLOWED_HOSTS, FRONTEND_BASE_URL, CORS_ALLOWED_ORIGINS | backend-config | |
| DB_HOST, DB_PORT, DB_NAME | backend-config | `DB_HOST=mysql` |
| CELERY_BROKER_URL, CELERY_RESULT_BACKEND | backend-config | `redis://redis:6379/0` |
| AWS_S3_REGION_NAME, AWS_STORAGE_BUCKET_NAME, GOOGLE_CLIENT_ID | backend-config | 공개 값 |
| GOOGLE_APPLICATION_CREDENTIALS | backend-config | 파일 경로 `/var/secrets/google/google-tts.json` |
| SECRET_KEY, DB_USER, DB_PASSWORD | backend-secret | |
| AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY | backend-secret | |
| CLOVA_SPEECH_SECRET_KEY, CLOVA_SPEECH_INVOKE_URL, OPENAI_API_KEY | backend-secret | |
| EMAIL_HOST_USER, EMAIL_HOST_PASSWORD | backend-secret | |

CD 담당 backend Deployment 에서는 아래처럼 연결하면 됩니다.

```yaml
envFrom:
  - configMapRef: { name: backend-config }
  - secretRef: { name: backend-secret }
volumeMounts:
  - { name: google-tts-key, mountPath: /var/secrets/google, readOnly: true }
volumes:
  - name: google-tts-key
    secret: { secretName: google-tts-key }
```

## Ingress 라우팅

```
브라우저 ── http://localhost ──▶ Ingress Controller
                                   ├─ /api/*       ─▶ Service backend:8000  (Django REST API)
                                   ├─ /skyvoice/*  ─▶ Service backend:8000  (하늘편지 API)
                                   ├─ /admin/*     ─▶ Service backend:8000  (Django 관리자)
                                   └─ /*           ─▶ Service frontend:80   (nginx + React 빌드)
```

- 프론트와 API 가 같은 주소(origin)를 쓰므로 CORS 설정이 거의 필요 없고,
  프론트의 `VITE_SERVER_API_URL` 은 같은 주소(로컬: `http://localhost`)로 두면 됩니다.
- Django `urls.py` 가 `/api/`, `/skyvoice/`, `/admin/` 로 시작하므로 경로를 잘라내지(rewrite) 않습니다.
- 정적 파일·미디어는 S3 에서 바로 내려주므로 Ingress 경로가 필요 없습니다.
- Ingress Controller 는 **Traefik** 을 씁니다. 많이 쓰이던 ingress-nginx 는 2026년 3월에
  유지보수가 종료되었기 때문입니다. Ingress YAML 은 표준이라 Controller 를 바꿔도
  `ingressClassName` 한 줄만 고치면 됩니다.
- Docker Desktop 에서는 Traefik 의 LoadBalancer Service 가 내 PC 의 `localhost:80` 으로 열립니다.
  80 번 포트를 다른 프로그램이 쓰고 있으면 열리지 않으니 먼저 꺼 주세요.
- Traefik 은 Prefix 를 글자 기준으로 비교해서 `/apix` 같은 경로도 backend 로 갑니다.
  프론트에 `/api`, `/skyvoice`, `/admin` 으로 시작하는 화면 경로만 만들지 않으면 문제없습니다.
- 로컬은 `host` · `tls` 없이 `http://localhost` 로 씁니다. GKE 의 `host`(도메인) · `tls` · 인증서 설정은 `k8s-gke/kustomization.yaml` 에서 덮어씁니다. (아래 "GKE 배포" 참고)
- `backend`, `frontend` Service 이름과 포트는 `k8s/backend-service.yaml` · `frontend-service.yaml` 과 맞춰야 합니다.

### 임시 앱으로 라우팅 확인하기

실제 backend / frontend 이미지가 없어도 요청 정보를 보여주는 임시 앱으로 라우팅을 확인할 수 있습니다.

```powershell
kubectl apply -f k8s/examples/dummy-apps.yaml
curl.exe http://localhost/            # Name: dummy-frontend
curl.exe http://localhost/api/        # Name: dummy-backend
curl.exe http://localhost/skyvoice/   # Name: dummy-backend
curl.exe http://localhost/admin/      # Name: dummy-backend

# 실제 Deployment 를 배포하기 전에 꼭 지웁니다. (같은 이름이라 겹칩니다)
# 실제 앱을 이미 apply 한 뒤라면 이 명령 대신 배포 순서 2) 의 라벨 삭제 명령을 씁니다.
kubectl delete -f k8s/examples/dummy-apps.yaml
```

## GKE 배포 (GCP)

클러스터는 GCP 프로젝트 `opensource-510410` 의 `asia-northeast3-a` 에 있는 `dearvoice` 입니다. (e2-standard-2 노드 1대)
GKE 전용 값은 저장소 최상위 `k8s-gke/kustomization.yaml` 에서 덮어씁니다. (`k8s/` 안에 두면 kustomize 순환 참조 오류가 납니다)

- ConfigMap `ALLOWED_HOSTS` · `FRONTEND_BASE_URL` · `CSRF_TRUSTED_ORIGINS` 를 도메인(`https://dearvoice.duckdns.org`)으로 변경
- Ingress 에 도메인(host) · TLS · Let's Encrypt 인증서 발급(`certresolver: le`) 추가
- 노드 1대에 모두 올라가도록 backend · celery-worker · mysql · migrate Job 의 CPU 요청만 100m 으로 낮춤

```powershell
# 처음 한 번: gcloud 설치 · 로그인 · GKE 플러그인
winget install --id Google.CloudSDK -e
gcloud auth login
gcloud config set project opensource-510410
gcloud components install gke-gcloud-auth-plugin

# 클러스터 만들기 (이미 있으면 건너뜁니다) · 접속 정보 받기
gcloud container clusters create dearvoice --zone asia-northeast3-a --machine-type e2-standard-2 --num-nodes 1 --disk-size 30 --release-channel regular
gcloud container clusters get-credentials dearvoice --zone asia-northeast3-a
kubectl config current-context   # gke_opensource-510410_asia-northeast3-a_dearvoice 인지 꼭 확인

# 고정 IP 만들기 (이미 있으면 건너뜁니다)
gcloud compute addresses create dearvoice-ip --region asia-northeast3
gcloud compute addresses describe dearvoice-ip --region asia-northeast3 --format="value(address)"

# 0) Traefik 설치 (고정 IP 34.22.72.212 연결 + HTTPS · Let's Encrypt 자동 발급)
kubectl apply -k k8s-gke/traefik
kubectl -n traefik get svc traefik   # EXTERNAL-IP 가 34.22.72.212, PORT 에 80 · 443 이 있는지 확인

# 1) 고정 IP 를 새로 만들었다면 k8s-gke/traefik/kustomization.yaml 의 IP 와 DuckDNS 의 IP 를 바꿉니다.

# 2) Secret 만들기 (로컬과 같음)
kubectl apply -f k8s/namespace.yaml
powershell -ExecutionPolicy Bypass -File k8s/scripts/create-secrets.ps1

# 3) 적용 · 확인
kubectl apply -k k8s-gke
kubectl -n dearvoice wait --for=condition=complete job/backend-migrate --timeout=300s
kubectl -n dearvoice get pods,jobs,pvc,svc

# 4) 이미지 변경 없이 ConfigMap(backend-config) 값만 바꿨다면 backend 계열 파드를 재시작해야 반영됩니다
#    (환경변수는 파드가 시작될 때만 읽음. Jenkins CD 배포는 이미지 태그가 바뀌어 파드가 새로 뜨므로 자동 반영)
kubectl -n dearvoice rollout restart deployment/backend deployment/celery-worker deployment/celery-beat
kubectl -n dearvoice rollout status deployment/backend
```

접속 주소는 `https://dearvoice.duckdns.org` 입니다. (마이크 녹음은 브라우저가 HTTPS 에서만 허용)

- 도메인: DuckDNS 무료 도메인 `dearvoice.duckdns.org` → 고정 IP `34.22.72.212`
- 인증서: Traefik 이 Let's Encrypt 에서 자동으로 발급 · 갱신하고 `traefik-acme` 디스크에 저장합니다.
  처음 접속 전 1~2분 정도 발급 시간이 걸릴 수 있습니다. (`kubectl -n traefik logs deploy/traefik` 로 확인)
- http 로 접속하면 https 로 자동 이동합니다. IP 주소(`http://34.22.72.212`)로는 접속되지 않습니다.
- Google 로그인을 쓰려면 Google Cloud 콘솔 OAuth 클라이언트의 승인된 JavaScript 원본에 `https://dearvoice.duckdns.org` 가 있어야 합니다.

로컬로 돌아갈 때는 `kubectl config use-context docker-desktop` 을 실행합니다.

### Jenkins CD 연결 (우진 · 윤서)

- Jenkins VM `dearvoice-jenkins` 는 같은 프로젝트 · 같은 존에 있어서 키 파일 없이 VM 서비스 계정으로 접속합니다.
- Jenkins VM 은 Compute Engine 기본 서비스 계정 (프로젝트 편집자 · `cloud-platform` 범위) 을 써서 추가 권한 설정 없이 배포할 수 있습니다.
- 편집자 권한으로는 ClusterRole 을 만들 수 없어서 Traefik 설치는 Jenkins 가 아니라 직접 합니다. (클러스터마다 한 번)
- Jenkins 이미지에 `kubectl` 과 `gke-gcloud-auth-plugin` 이 필요합니다. (google-cloud-cli 패키지)
- Jenkins 는 Secret 을 만들지 않고 `backend-config` · `backend-secret` 이 있는지만 확인합니다.
  Secret 은 처음 설치할 때와 값이 바뀔 때 위 "Secret 만들기 스크립트" 로 직접 만듭니다.
- 배포 순서는 `Jenkinsfile` 의 `Deploy to GKE` 단계에 있습니다.
  `kubectl kustomize k8s-gke` 로 만든 매니페스트의 `latest` 이미지를 이번 빌드 태그(`빌드번호-커밋`)로 바꾼 뒤
  migrate Job 을 먼저 끝내고 나머지를 적용합니다.

### Jenkins 배포 후 직접 적용할 때

`kubectl apply -k k8s-gke` 전체를 다시 적용하면 안 됩니다.
backend · celery-worker · celery-beat · frontend 이미지가 Jenkins 태그에서 `latest` 로 되돌아가고 migrate Job 은 수정할 수 없다는 오류가 납니다.

인프라(Namespace · ConfigMap · Ingress · MySQL · Redis)에는 `app.kubernetes.io/part-of: dearvoice` 라벨이 있고 앱 Deployment · Service · Job 에는 없습니다.
라벨로 골라서 인프라만 적용합니다. 앱 변경은 develop 에 merge 해서 Jenkins 가 배포하게 합니다.

```powershell
# 바뀌는 것 미리 보기 → 적용
kubectl diff -k k8s-gke -l app.kubernetes.io/part-of=dearvoice
kubectl apply -k k8s-gke -l app.kubernetes.io/part-of=dearvoice

# 일부만 적용할 때 (예: MySQL · Redis)
kubectl apply -k k8s-gke -l "app.kubernetes.io/name in (mysql,redis)"
```

### 비용 줄이기

```powershell
# 안 쓸 때: 노드 0대 (사이트는 멈추고 디스크 데이터와 고정 IP 는 남음)
gcloud container clusters resize dearvoice --node-pool default-pool --num-nodes 0 --zone asia-northeast3-a

# 다시 쓸 때: 노드 1대
gcloud container clusters resize dearvoice --node-pool default-pool --num-nodes 1 --zone asia-northeast3-a

# 프로젝트 종료 후: 클러스터 삭제 · 고정 IP 삭제 · 남은 디스크 확인 후 삭제
gcloud container clusters delete dearvoice --zone asia-northeast3-a
gcloud compute addresses delete dearvoice-ip --region asia-northeast3
gcloud compute disks list
```

## 정리(삭제)

```powershell
kubectl delete -k k8s                       # 리소스 삭제 (PVC 는 남음)
kubectl delete -f k8s/ingress-controller/traefik.yaml   # Traefik 삭제
kubectl -n dearvoice delete pvc --all       # DB 데이터까지 지우려면 (되돌릴 수 없음)
```

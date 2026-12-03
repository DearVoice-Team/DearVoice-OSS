// 빌드한 이미지를 Push 단계에서 다시 쓰려고 밖에 선언
def frontendImage
def backendImage

pipeline {
  agent any

  environment {
    DOCKERHUB_USER = 'dearvoice'
    DOCKERHUB_CREDENTIALS = 'dearvoice-dockerhub'
    FRONTEND_IMAGE = "${DOCKERHUB_USER}/dearvoice-frontend"
    BACKEND_IMAGE = "${DOCKERHUB_USER}/dearvoice-backend"
    VITE_GOOGLE_CLIENT_ID = '528904608748-9hq03fpn83ohs4v6qroojb99nbpor1ql.apps.googleusercontent.com'

    // GKE 접속 정보
    GCP_PROJECT = 'opensource-510410'
    GKE_CLUSTER = 'dearvoice'
    GKE_ZONE = 'asia-northeast3-a'
    K8S_NAMESPACE = 'dearvoice'
  }

  options {
    // VM 사양이 넉넉하지 않아서 빌드는 한 번에 하나씩만
    disableConcurrentBuilds()
    buildDiscarder(logRotator(numToKeepStr: '20'))
  }

  stages {
    stage('Prepare') {
      steps {
        script {
          // 빌드 번호만 쓰면 브랜치마다 번호가 겹쳐서 커밋 해시를 붙임
          env.SHORT_COMMIT = sh(
            script: 'git rev-parse --short=7 HEAD',
            returnStdout: true
          ).trim()

          env.IMAGE_TAG = "${env.BUILD_NUMBER}-${env.SHORT_COMMIT}"
        }

        echo "Branch: ${env.BRANCH_NAME}, Image tag: ${env.IMAGE_TAG}"
      }
    }

    stage('Test frontend') {
      // 프론트 테스트는 이미지 없어도 돌아가서 먼저 해봄 (여기서 깨지면 빌드까지 안 감)
      steps {
        script {
          docker.image('node:26').inside {
            dir('frontend/dearvoice') {
              // 컨테이너 안에선 홈 폴더에 못 써서 npm 캐시를 작업 폴더에 둠
              withEnv(["npm_config_cache=${env.WORKSPACE}/.npm-cache"]) {
                sh 'rm -rf test-reports'
                sh 'npm ci'
                sh 'npm run test:ci'
              }
            }
          }
        }
      }
      post {
        always {
          junit allowEmptyResults: true, testResults: 'frontend/dearvoice/test-reports/*.xml'
        }
      }
    }

    stage('Build frontend image') {
      steps {
        script {
          // API 요청은 Ingress가 /api로 넘겨주니까 주소는 비워둠
          frontendImage = docker.build(
            "${FRONTEND_IMAGE}:${IMAGE_TAG}",
            "--build-arg VITE_SERVER_API_URL= --build-arg VITE_GOOGLE_CLIENT_ID=${VITE_GOOGLE_CLIENT_ID} ./frontend/dearvoice"
          )
        }
      }
    }

    stage('Build backend image') {
      steps {
        script {
          backendImage = docker.build(
            "${BACKEND_IMAGE}:${IMAGE_TAG}",
            "./backend"
          )
        }
      }
    }

    stage('Test backend') {
      // 실제로 배포될 이미지 안에서 돌려봐야 파이썬 버전이나 ffmpeg 같은 것까지 똑같이 확인됨
      steps {
        script {
          backendImage.inside {
            dir('backend') {
              // 리포트 뽑는 패키지는 운영 이미지에 없어서 테스트할 때만 잠깐 설치
              // 작업 폴더에 깔면 다음 빌드 이미지에 섞여 들어가서 컨테이너 /tmp에 설치
              sh 'rm -rf test-reports'
              sh 'pip install --no-cache-dir --quiet --target /tmp/pydeps unittest-xml-reporting==3.2.0'
              // DB는 메모리 SQLite, 외부 API는 mock이라 MySQL이랑 Redis 없어도 됨
              sh 'PYTHONPATH=/tmp/pydeps python manage.py test --settings=config.settings_test --buffer --testrunner xmlrunner.extra.djangotestrunner.XMLTestRunner'
            }
          }
        }
      }
      post {
        always {
          junit allowEmptyResults: true, testResults: 'backend/test-reports/*.xml'
        }
      }
    }

    stage('Push images') {
      // PR은 빌드만 확인하고 리뷰 끝나서 merge된 것만 Docker Hub에 올림
      when {
        anyOf {
          branch 'develop'
          branch 'main'
        }
      }
      steps {
        script {
          docker.withRegistry(
            'https://registry.hub.docker.com',
            DOCKERHUB_CREDENTIALS
          ) {
            frontendImage.push(IMAGE_TAG)
            frontendImage.push('latest')

            backendImage.push(IMAGE_TAG)
            backendImage.push('latest')
          }
        }
      }
    }

    // GKE 자동 배포 Stage
    stage('Deploy to GKE') {
      when {
        anyOf {
          branch 'develop'
          branch 'main'
        }
      }
      steps {
        sh '''
          set -e

          echo "Connecting to GKE..."

          gcloud container clusters get-credentials "$GKE_CLUSTER" \
            --zone "$GKE_ZONE" \
            --project "$GCP_PROJECT"

          echo "Checking GKE connection..."

          kubectl get nodes

          echo "Preparing versioned Kubernetes manifests..."

          RENDERED_MANIFEST="$(mktemp)"
          trap 'rm -f "$RENDERED_MANIFEST"' EXIT

          # GKE Overlay 설정을 포함한 전체 Manifest 생성
          kubectl kustomize k8s-gke > "$RENDERED_MANIFEST"

          # latest 대신 이번 빌드에서 생성한 이미지 태그 적용
          sed -i \
            -e "s|image: dearvoice/dearvoice-backend:latest|image: ${BACKEND_IMAGE}:${IMAGE_TAG}|g" \
            -e "s|image: dearvoice/dearvoice-frontend:latest|image: ${FRONTEND_IMAGE}:${IMAGE_TAG}|g" \
            "$RENDERED_MANIFEST"

          echo "Checking migration dependencies..."

          kubectl -n "$K8S_NAMESPACE" get configmap backend-config
          kubectl -n "$K8S_NAMESPACE" get secret backend-secret

          echo "Deleting previous migration job..."

          kubectl -n "$K8S_NAMESPACE" delete job backend-migrate \
            --ignore-not-found=true

          echo "Applying migration job only..."

          # backend-migrate 라벨이 붙은 Job만 먼저 적용
          kubectl apply \
            --selector='app=backend-migrate' \
            -f "$RENDERED_MANIFEST"

          echo "Waiting for database migration..."

          # Migration이 성공적으로 끝날 때까지 대기
          kubectl -n "$K8S_NAMESPACE" wait \
            --for=condition=complete \
            job/backend-migrate \
            --timeout=300s

          echo "Database migration completed successfully."

          echo "Applying all Kubernetes resources..."

          # Migration 성공 후 나머지 리소스를 포함한 전체 Manifest 적용
          kubectl apply -f "$RENDERED_MANIFEST"

          echo "Checking deployment rollout status..."

          kubectl -n "$K8S_NAMESPACE" rollout status \
            deployment/backend \
            --timeout=300s

          kubectl -n "$K8S_NAMESPACE" rollout status \
            deployment/celery-worker \
            --timeout=300s

          kubectl -n "$K8S_NAMESPACE" rollout status \
            deployment/celery-beat \
            --timeout=300s

          kubectl -n "$K8S_NAMESPACE" rollout status \
            deployment/frontend \
            --timeout=300s

          echo "Checking final deployment status..."

          kubectl -n "$K8S_NAMESPACE" get deployments,pods,jobs

          echo "GKE deployment completed."
        '''
      }
    }
  }

  post {
    always {
      // 빌드할 때마다 남는 중간 이미지 때문에 디스크 차는 거 방지
      sh 'docker image prune -f'
    }
  }
}

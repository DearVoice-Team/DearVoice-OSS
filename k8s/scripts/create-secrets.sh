#!/usr/bin/env bash
#
# backend/.env 를 읽어서 dearvoice 네임스페이스에 실제 Kubernetes Secret 을 만듭니다.
# create-secrets.ps1 의 bash 버전입니다. (Jenkins 같은 Linux 환경용)
#
# 만드는 Secret
#   - mysql-secret   : MySQL 계정. 이미 있으면 그대로 둡니다. 없으면 비밀번호를 무작위로 만듭니다.
#   - backend-secret : backend 비밀 값. .env 에서 읽고 DB_USER / DB_PASSWORD 는 mysql-secret 에서 가져옵니다.
#   - google-tts-key : .env 의 GOOGLE_APPLICATION_CREDENTIALS 경로에 있는 키 파일.
#                      상대 경로면 .env 파일이 있는 폴더 기준으로 찾습니다.
#
# - 비밀 값은 화면에 출력하지 않고 파일로도 저장하지 않습니다. (kubectl 에 바로 전달)
# - 다시 실행해도 안전합니다. .env 값이 바뀌었으면 Secret 만 새 값으로 바뀝니다.
# - .env 의 DB_USER / DB_PASSWORD / DB_HOST 는 내 PC 의 MySQL 용이라 쓰지 않습니다.
#
# 사용법
#   bash k8s/scripts/create-secrets.sh
#   bash k8s/scripts/create-secrets.sh -EnvFile /path/to/.env
#
# 옵션 (ps1 과 같은 이름도 됩니다)
#   -EnvFile,   --env-file   PATH  .env 파일 경로 (기본: backend/.env)
#   -Namespace, --namespace  NAME  네임스페이스 (기본: dearvoice)
#   -MysqlUser, --mysql-user NAME  새로 만들 MySQL 계정 이름 (기본: dearvoice_dev)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/../../backend/.env"
NAMESPACE="dearvoice"
MYSQL_USER_NAME="dearvoice_dev"

# backend-secret 에 넣을 키 (backend/config/settings.py 가 읽는 비밀 값)
BACKEND_SECRET_KEYS=(
    SECRET_KEY
    AWS_ACCESS_KEY_ID
    AWS_SECRET_ACCESS_KEY
    CLOVA_SPEECH_SECRET_KEY
    CLOVA_SPEECH_INVOKE_URL
    OPENAI_API_KEY
    EMAIL_HOST_USER
    EMAIL_HOST_PASSWORD
)
# 꼭 있어야 하는 키 (없으면 Django 가 시작하지 않음)
REQUIRED_KEYS=(SECRET_KEY)

if [ -t 1 ]; then
    C_STEP=$'\033[36m'; C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_OFF=$'\033[0m'
else
    C_STEP=""; C_WARN=""; C_ERR=""; C_OFF=""
fi
step() { printf '%s==> %s%s\n' "$C_STEP" "$1" "$C_OFF"; }
warn() { printf '%s  [경고] %s%s\n' "$C_WARN" "$1" "$C_OFF"; }
die()  { printf '%s[오류] %s%s\n' "$C_ERR" "$1" "$C_OFF" >&2; exit 1; }

usage() { sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
    case "$1" in
        -EnvFile|--env-file)     [ $# -ge 2 ] || die "$1 에 값이 필요합니다."; ENV_FILE="$2"; shift 2 ;;
        -Namespace|--namespace)  [ $# -ge 2 ] || die "$1 에 값이 필요합니다."; NAMESPACE="$2"; shift 2 ;;
        -MysqlUser|--mysql-user) [ $# -ge 2 ] || die "$1 에 값이 필요합니다."; MYSQL_USER_NAME="$2"; shift 2 ;;
        -h|--help)               usage; exit 0 ;;
        *)                       die "알 수 없는 옵션입니다: $1 (--help 로 사용법 확인)" ;;
    esac
done

# ---------------------------------------------------------------- 도우미 함수

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# .env 를 읽어 ENV_KEYS / ENV_VALUES 배열에 넣습니다. (같은 키가 또 나오면 뒤의 값이 이깁니다)
ENV_KEYS=()
ENV_VALUES=()
read_env_file() {
    local line trimmed key value i first=1
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "$first" -eq 1 ]; then line="${line#$'\xEF\xBB\xBF'}"; first=0; fi  # UTF-8 BOM
        trimmed="$(trim "$line")"
        [ -z "$trimmed" ] && continue
        [ "${trimmed:0:1}" = "#" ] && continue
        case "$trimmed" in *=*) ;; *) continue ;; esac
        key="${trimmed%%=*}"
        [ -z "$key" ] && continue
        key="$(trim "$key")"
        value="$(trim "${trimmed#*=}")"
        if [ "${#value}" -ge 2 ]; then
            case "$value" in
                \"*\"|\'*\') value="${value:1:${#value}-2}" ;;
            esac
        fi
        for i in "${!ENV_KEYS[@]}"; do
            if [ "${ENV_KEYS[$i]}" = "$key" ]; then unset 'ENV_KEYS[i]' 'ENV_VALUES[i]'; fi
        done
        ENV_KEYS+=("$key")
        ENV_VALUES+=("$value")
    done < "$1"
}

# env_has KEY : .env 에 키가 있으면 성공
env_has() {
    local i
    for i in "${!ENV_KEYS[@]}"; do [ "${ENV_KEYS[$i]}" = "$1" ] && return 0; done
    return 1
}

# env_get KEY : 값 출력 (없으면 빈 문자열)
env_get() {
    local i
    for i in "${!ENV_KEYS[@]}"; do
        if [ "${ENV_KEYS[$i]}" = "$1" ]; then printf '%s' "${ENV_VALUES[$i]}"; return 0; fi
    done
    return 0
}

is_placeholder() {
    local v="$1" rc=1
    shopt -s nocasematch
    if [ -z "$v" ] || [[ "$v" =~ ^(your-|change-me) ]] || [[ "$v" =~ example\.com ]]; then rc=0; fi
    shopt -u nocasematch
    return "$rc"
}

random_password() {
    local len="${1:-24}" pw=""
    pw="$(LC_ALL=C tr -dc 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789' < /dev/urandom 2>/dev/null | head -c "$len" || true)"
    [ "${#pw}" -eq "$len" ] || die "무작위 비밀번호를 만들지 못했습니다."
    printf '%s' "$pw"
}

to_b64()   { printf '%s' "$1" | base64 | tr -d '\n'; }
file_b64() { base64 < "$1" | tr -d '\n'; }

# set_k8s_secret NAME KEY B64 [KEY B64 ...]
# 값을 base64 로 바꿔 kubectl 표준입력으로 바로 넘깁니다. (디스크/화면에 남기지 않음)
set_k8s_secret() {
    local name="$1"; shift
    local data="" sep=""
    while [ $# -ge 2 ]; do
        data="$data$sep\"$1\":\"$2\""
        sep=","
        shift 2
    done
    local json
    json="{\"apiVersion\":\"v1\",\"kind\":\"Secret\",\"type\":\"Opaque\",\"metadata\":{\"name\":\"$name\",\"namespace\":\"$NAMESPACE\",\"labels\":{\"app.kubernetes.io/part-of\":\"dearvoice\",\"app.kubernetes.io/managed-by\":\"create-secrets-script\"}},\"data\":{$data}}"
    # --server-side: 값이 last-applied 주석에 한 번 더 복사되지 않도록 합니다.
    printf '%s' "$json" | kubectl apply --server-side --force-conflicts --field-manager=create-secrets -f - > /dev/null \
        || die "$name 적용에 실패했습니다."
}

# get_secret_value NAME KEY : Secret 값 출력 (없으면 빈 문자열)
get_secret_value() {
    local b64
    b64="$(kubectl -n "$NAMESPACE" get secret "$1" -o "jsonpath={.data.$2}" --ignore-not-found 2>/dev/null || true)"
    [ -n "$b64" ] && printf '%s' "$b64" | base64 -d
    return 0
}

# ---------------------------------------------------------------- 사전 확인
step "사전 확인"
command -v kubectl > /dev/null 2>&1 \
    || die "kubectl 을 찾을 수 없습니다. kubectl 이 설치되어 있고 PATH 에 있는지 확인해 주세요."
[ -f "$ENV_FILE" ] \
    || die ".env 파일이 없습니다: $ENV_FILE (backend/.env.example 을 복사해서 만들어 주세요)"
kubectl get namespace "$NAMESPACE" > /dev/null 2>&1 \
    || die "'$NAMESPACE' 네임스페이스가 없습니다. 먼저 'kubectl apply -f k8s/namespace.yaml' 을 실행해 주세요."
ENV_DIR="$(cd "$(dirname "$ENV_FILE")" && pwd)"
ENV_FILE="$ENV_DIR/$(basename "$ENV_FILE")"
echo "  클러스터: $(kubectl config current-context 2>/dev/null || echo '(알 수 없음)')"
echo "  .env    : $ENV_FILE"
read_env_file "$ENV_FILE"

# ---------------------------------------------------------------- mysql-secret
step "mysql-secret"
MYSQL_USER_VALUE="$(get_secret_value mysql-secret MYSQL_USER)"
MYSQL_PASSWORD_VALUE="$(get_secret_value mysql-secret MYSQL_PASSWORD)"
if [ -n "$MYSQL_USER_VALUE" ] && [ -n "$MYSQL_PASSWORD_VALUE" ]; then
    echo "  이미 있어서 그대로 둡니다. (MySQL 은 처음 시작할 때만 계정을 만들기 때문에 바꾸지 않습니다)"
else
    DB_NAME="$(env_get DB_NAME)"
    [ -n "$DB_NAME" ] || DB_NAME="dearvoice_db"
    MYSQL_USER_VALUE="$MYSQL_USER_NAME"
    MYSQL_PASSWORD_VALUE="$(random_password)"
    set_k8s_secret mysql-secret \
        MYSQL_ROOT_PASSWORD "$(to_b64 "$(random_password)")" \
        MYSQL_DATABASE      "$(to_b64 "$DB_NAME")" \
        MYSQL_USER          "$(to_b64 "$MYSQL_USER_VALUE")" \
        MYSQL_PASSWORD      "$(to_b64 "$MYSQL_PASSWORD_VALUE")"
    echo "  새로 만들었습니다. (비밀번호는 무작위로 생성)"
fi

# ---------------------------------------------------------------- backend-secret
step "backend-secret"
BACKEND_ARGS=(
    DB_USER     "$(to_b64 "$MYSQL_USER_VALUE")"
    DB_PASSWORD "$(to_b64 "$MYSQL_PASSWORD_VALUE")"
)
PUT_KEYS=(DB_USER DB_PASSWORD)
MISSING=()
PLACEHOLDERS=()
for k in "${BACKEND_SECRET_KEYS[@]}"; do
    if ! env_has "$k"; then MISSING+=("$k"); continue; fi
    v="$(env_get "$k")"
    if is_placeholder "$v"; then PLACEHOLDERS+=("$k"); fi
    BACKEND_ARGS+=("$k" "$(to_b64 "$v")")
    PUT_KEYS+=("$k")
done
for k in "${REQUIRED_KEYS[@]}"; do
    for m in ${MISSING[@]+"${MISSING[@]}"}; do
        [ "$m" = "$k" ] && die ".env 에 $k 가 없습니다. backend 가 시작하지 못하니 채워 주세요."
    done
done
set_k8s_secret backend-secret "${BACKEND_ARGS[@]}"

join_by() { local sep="$1" out="" s=""; shift; for x in "$@"; do out="$out$s$x"; s="$sep"; done; printf '%s' "$out"; }
echo "  넣은 키: $(printf '%s\n' "${PUT_KEYS[@]}" | LC_ALL=C sort | paste -sd ',' - | sed 's/,/, /g')"
[ "${#MISSING[@]}" -gt 0 ] && warn ".env 에 없어서 빠진 키: $(join_by ', ' "${MISSING[@]}")"
[ "${#PLACEHOLDERS[@]}" -gt 0 ] && warn "예시 값 그대로인 키 (해당 기능이 동작하지 않음): $(join_by ', ' "${PLACEHOLDERS[@]}")"

# ---------------------------------------------------------------- google-tts-key
step "google-tts-key"
KEY_PATH="$(env_get GOOGLE_APPLICATION_CREDENTIALS)"
case "$KEY_PATH" in
    ""|/*|[A-Za-z]:[\\/]*) ;;              # 비어 있음 · 절대 경로 (Linux /... · Windows C:/... C:\...)
    *) KEY_PATH="$ENV_DIR/$KEY_PATH" ;;     # 상대 경로는 .env 파일이 있는 폴더 기준
esac
if [ -n "$KEY_PATH" ] && [ -f "$KEY_PATH" ]; then
    set_k8s_secret google-tts-key "google-tts.json" "$(file_b64 "$KEY_PATH")"
    echo "  키 파일을 google-tts.json 으로 넣었습니다."
else
    warn "GOOGLE_APPLICATION_CREDENTIALS 경로에 파일이 없어 건너뜁니다. (TTS 기능만 동작하지 않음)"
fi

# ---------------------------------------------------------------- 마무리
step "완료"
kubectl -n "$NAMESPACE" get secret mysql-secret backend-secret google-tts-key --ignore-not-found
echo ""
echo "Secret 을 바꾼 뒤에는 backend 를 다시 시작해야 새 값이 적용됩니다:"
echo "  kubectl -n $NAMESPACE rollout restart deployment/backend"

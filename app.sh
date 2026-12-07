#!/usr/bin/env bash
# ==============================================================================
# AskDrive 管理・運用スクリプト (app.sh)
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNTIME_DIR="${SCRIPT_DIR}/.runtime"
RUNTIME_BIN="${RUNTIME_DIR}/bin"
RUNTIME_BREW="${RUNTIME_DIR}/homebrew"

# PATH の優先順位設定
export PATH="${RUNTIME_BIN}:${RUNTIME_BREW}/bin:/opt/homebrew/bin:/usr/local/bin:${HOME}/.local/bin:${HOME}/.asdf/shims:${HOME}/.asdf/bin:${HOME}/.local/share/mise/shims:${HOME}/.local/share/mise/bin:${PATH}"

# macOS / Linux の差異（OS 判定、sed -i、Ollama・sqlite-vec の取得等）は platform.sh に集約
# shellcheck source=scripts/lib/platform.sh
source "${SCRIPT_DIR}/scripts/lib/platform.sh"

APP_NAME="ask_drive"
# 常駐サービス: macOS は launchd (システムデーモン)、Linux は systemd (システムサービス)
SERVICE_NAME="com.askdrive.server"
PLIST_FILE="/Library/LaunchDaemons/${SERVICE_NAME}.plist"
LAUNCHD_TARGET="system/${SERVICE_NAME}"
LEGACY_PLIST_FILE="${HOME}/Library/LaunchAgents/${SERVICE_NAME}.plist"
SYSTEMD_UNIT="askdrive.service"
SYSTEMD_UNIT_FILE="/etc/systemd/system/${SYSTEMD_UNIT}"
SUDOERS_FILE="/etc/sudoers.d/askdrive"
PID_FILE="${SCRIPT_DIR}/tmp/pids/app.pid"
ENV_FILE="${SCRIPT_DIR}/.env.prod"

# 色設定
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# ヘルプ表示
show_help() {
  cat << EOF
AskDrive 管理スクリプト

使用方法:
  ./app.sh <command> [subcommand]

コマンド一覧:
  start              フォアグラウンドでアプリケーションを起動 (開発/直接実行)
  stop               起動中のプロセスを停止
  restart            アプリケーションを再起動
  status             アプリケーションおよび依存サービスの稼働状態を確認
  setup              初回セットアップを実行 (依存ツール確認、DB初期化、ビルド)
  deploy             最新コードを取得し、マイグレーションと再ビルド・再起動を実行
  update [options]   Git/Release から自己アップデート (--yes, --ver <version>, --build-only: ビルドのみ・再起動なし)
  repair-ollama      .runtime に Ollama をインストール / 再インストール (あとで Ollama に切り替えるとき・llama-server 欠落の修復)
  install-ollama     .runtime に Ollama をインストールするだけ (デプロイしない。管理画面の「インストールとアップデート」から実行される)
  install-pandoc     .runtime に pandoc（Office 文書の本文抽出）をインストールする (同上)
  admin grant <mail> 指定メールアドレスを全体管理者にする (ロックアウト時の復旧)
  auth status        ログイン認証・LDAP・管理者アカウントの状態
  auth disable       ログイン認証を無効に戻す (ゲスト・POC。締め出されたときの復旧)
  auth enable [mail…] ログイン認証を有効にする (mail = 管理者に昇格できるアカウント、複数可)
  auth ldap on|off   LDAP でのログインを有効 / 無効にする
  auth oauth on|off  Google ログイン（OAuth）を有効 / 無効にする
  mtls status        端末の電子証明書によるアクセス制限の状態
  mtls off           電子証明書によるアクセス制限を無効にする (締め出されたときの復旧)
  mtls issue <group> <file.p12> [--expires YYYY-MM-DD] [--label メモ] [--password パスワード]
                     サーバー上で証明書を発行 (パスワードを表示)
  network status     待ち受けポートと、HTTP を受け付けるリバースプロキシの状態
  network proxy-off  リバースプロキシの指定を解除 (HTTP はすべて HTTPS へ転送。締め出されたときの復旧)
  network ports-reset ポートを既定 (HTTP 4000 / HTTPS 4443) に戻して再起動
  network gateway-off API ゲートウェイの秘密ヘッダーの確認をやめる (締め出されたときの復旧)
  ollama <args>      アプリ専用の Ollama を操作 (例: ./app.sh ollama pull <model> / ./app.sh ollama list)
  backup [dir]       SQLite データベースのオンラインバックアップ (VACUUM INTO) を作成
  backup status      SQLite DB と WAL ファイルの容量・健全性を確認
  backup checkpoint  WAL の変更内容をメインデータベースへ即時反映 (TRUNCATE)
  drive service-account [key.json] [--subject user@example.com]
                     Drive 同期をサービスアカウント認証に設定 (Web 管理画面を使わずに設定)
                     --subject: ドメイン全体の委任でなりすます社内ユーザー (社内限定の共有ドライブ用)

サービス管理 (macOS: launchd / Linux: systemd):
  service install    常駐サービスを登録 (OS 起動時に自動起動。sudo が必要)
  service uninstall  常駐サービスを解除 (sudo が必要)
  service start      サービスを開始
  service stop       サービスを停止
  service restart    サービスを再起動
  service status     サービスの稼働状況・ログ確認

ヘルプ:
  --help, -h         このヘルプメッセージを表示
EOF
}

# アプリの URL（ヘルスチェック用）。HTTPS が既定（自己署名証明書のため curl は -k で使う）
app_url() {
  case "${ASK_DRIVE_SSL:-true}" in
    false|0|no|off) echo "http://localhost:$(askdrive_port http)/" ;;
    *) echo "https://localhost:$(askdrive_port https)/" ;;
  esac
}

# 環境変数の読み込み
load_env() {
  local file=""
  if [[ -f "${ENV_FILE}" ]]; then
    file="${ENV_FILE}"
  elif [[ -f "${SCRIPT_DIR}/.env" ]]; then
    file="${SCRIPT_DIR}/.env"
  fi
  [[ -n "${file}" ]] || return 0

  set -a
  # shellcheck disable=SC1090
  source "${file}"
  set +a

  # 以前の .env.prod は HTTP ポートを汎用の PORT で書いていた。AskDrive は ASK_DRIVE_HTTP_PORT
  # だけを読む（同じ Mac の別の Web アプリ向けの PORT=5000 などに引きずられないため）ので、
  # 設定ファイルに書かれた PORT に限って引き継ぐ。シェルから来た PORT は使わない。
  if [[ -z "${ASK_DRIVE_HTTP_PORT:-}" ]]; then
    local legacy
    legacy="$(sed -n 's/^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}PORT=["'"'"']\{0,1\}\([0-9][0-9]*\).*/\2/p' "${file}" | tail -n 1)"
    if [[ -n "${legacy}" ]]; then
      export ASK_DRIVE_HTTP_PORT="${legacy}"
    fi
  fi
}

# ディレクトリ準備
ensure_dirs() {
  mkdir -p "${SCRIPT_DIR}/tmp/pids"
  mkdir -p "${SCRIPT_DIR}/log"
}

# 旧バージョンのセットアップは .runtime/bin に ollama 本体だけを置いていた。推論ランナー
# llama-server が無いとモデルのロード時に "llama-server binary not found" で失敗するため、
# 起動のたびに確認し、欠けていれば公式のスタンドアロン tarball を丸ごと展開して補う
# (scripts/initial-setup.sh の install_ollama_runtime と同じ手順)。
repair_ollama_runtime() {
  [[ "$(command -v ollama || true)" == "${RUNTIME_BIN}/ollama" ]] || return 0
  ollama_runtime_complete && return 0

  echo -e "${YELLOW}ollama の推論ランナーが欠落しています。Ollama を再取得します...${NC}"
  if install_ollama_runtime; then
    # 欠落した状態で起動済みの ollama serve は古いバイナリのままなので止めて起動し直させる。
    # cmd_start は PATH 経由で起動するため、argv は "ollama serve" になる。
    pkill -f "^(${RUNTIME_BIN}/)?ollama serve" 2>/dev/null || true
    sleep 1
    echo -e "${GREEN}ollama と推論ランナーを ${RUNTIME_DIR} に配置しました。${NC}"
  else
    echo -e "${RED}Ollama の再取得に失敗しました。ローカル推論は動作しません。${NC}"
  fi
}

# ollama serve は起動直後(特に再取得した直後の初回起動)に数秒〜十数秒応答しないことがある。
# 固定の sleep で済ませると AskDrive の起動時ヘルスチェックやモデルのプリウォームが
# タイムアウトするため、/api/version が応答するまで最大 60 秒待つ。
wait_for_ollama() {
  local host="$1" i
  for ((i = 0; i < 60; i++)); do
    if curl -s --max-time 2 "${host}/api/version" >/dev/null 2>&1; then
      echo "Ollama の応答を確認しました (${i} 秒)。"
      return 0
    fi
    sleep 1
  done
  echo -e "${YELLOW}Ollama が 60 秒以内に応答しませんでした。${SCRIPT_DIR}/log/ollama.log を確認してください:${NC}"
  tail -n 20 "${SCRIPT_DIR}/log/ollama.log" 2>/dev/null || true
}

# Ollama を使うか（F-829）。アプリが DB の隣に書く ollama_needed（yes / no）に従う。
# まだない（初回起動）ときは .env.prod の生成・埋め込みのプロバイダで判断する。
# どの窓口も外部 API（Gemini など）なら Ollama は起動しない。あとで Ollama に切り替えた場合は、
# アプリが ollama serve を起動する。
ollama_needed() {
  local flag
  flag="$(dirname "${DATABASE_PATH:-${SCRIPT_DIR}/ask_drive_prod.db}")/ollama_needed"
  if [[ -f "${flag}" ]]; then
    [[ "$(tr -d '[:space:]' < "${flag}")" == "yes" ]]
  else
    [[ "${ASK_DRIVE_LLM_PROVIDER:-ollama}" == "ollama" || "${ASK_DRIVE_EMBED_PROVIDER:-ollama}" == "ollama" ]]
  fi
}

# --- アプリケーション制御 ---

cmd_start() {
  ensure_dirs
  load_env
  echo -e "${GREEN}==> AskDrive をフォアグラウンドで起動します...${NC}"
  
  # Ollama 実行時環境変数の最適化設定 (9-5)
  export OLLAMA_MAX_LOADED_MODELS="${OLLAMA_MAX_LOADED_MODELS:-1}"
  export OLLAMA_NUM_PARALLEL="${OLLAMA_NUM_PARALLEL:-1}"
  export OLLAMA_FLASH_ATTENTION="${OLLAMA_FLASH_ATTENTION:-1}"
  export OLLAMA_KV_CACHE_TYPE="${OLLAMA_KV_CACHE_TYPE:-q8_0}"

  # Ollama サーバーの稼働確認と自動起動（使う設定のときだけ）
  if ollama_needed; then
    repair_ollama_runtime

    local ollama_host="${OLLAMA_HOST:-http://localhost:11434}"
    if ! curl -s "${ollama_host}/api/tags" >/dev/null 2>&1; then
      if command -v ollama >/dev/null 2>&1; then
        echo "Ollama サービスが停止しているため、バックグラウンド起動します..."
        ollama serve > "${SCRIPT_DIR}/log/ollama.log" 2>&1 &
        wait_for_ollama "${ollama_host}"
      fi
    fi
  else
    echo "Ollama は使わない設定のため起動しません（外部 API のみ）。"
  fi

  promote_built_release

  if [[ -f "${SCRIPT_DIR}/_build/prod/rel/ask_drive/bin/ask_drive" ]]; then
    export MIX_ENV=prod
    export PHX_SERVER=true
    # Erlang の分散（epmd の 4369 と毎回変わるポート）は使わないので開かない。
    # AskDrive が待ち受けるのは管理画面で設定した HTTP / HTTPS のポートだけにする。
    export RELEASE_DISTRIBUTION=none
    "${SCRIPT_DIR}/_build/prod/rel/ask_drive/bin/ask_drive" start
  else
    mix phx.server
  fi
}

# 管理画面からのアップデート（F-1502）は、稼働中のリリースに触れずに隣（ask_drive.next）へビルドする。
# 起動時にそれがあれば切り替える（直前のリリースは ask_drive.prev に残す）。
promote_built_release() {
  local rel="${SCRIPT_DIR}/_build/prod/rel"
  [[ -x "${rel}/ask_drive.next/bin/ask_drive" ]] || return 0
  echo "新しいリリース（管理画面からのアップデート）に切り替えます..."
  rm -rf "${rel}/ask_drive.prev"
  if [[ -d "${rel}/ask_drive" ]]; then
    mv "${rel}/ask_drive" "${rel}/ask_drive.prev"
  fi
  if ! mv "${rel}/ask_drive.next" "${rel}/ask_drive"; then
    echo -e "${RED}新しいリリースに切り替えられませんでした。直前のリリースで起動します。${NC}"
    [[ -d "${rel}/ask_drive.prev" && ! -d "${rel}/ask_drive" ]] && mv "${rel}/ask_drive.prev" "${rel}/ask_drive"
  fi
}

cmd_stop() {
  echo -e "${YELLOW}==> AskDrive プロセスを停止します...${NC}"
  
  # PID ファイルの確認
  if [[ -f "${PID_FILE}" ]]; then
    PID="$(cat "${PID_FILE}")"
    if ps -p "${PID}" > /dev/null 2>&1; then
      kill -TERM "${PID}" || true
      echo -e "${GREEN}PID ${PID} を停止しました。${NC}"
      rm -f "${PID_FILE}"
      return 0
    fi
    rm -f "${PID_FILE}"
  fi

  # Release / Phoenix プロセス検索による停止
  local pids
  pids="$(pgrep -f "beam.*ask_drive" || true)"
  if [[ -n "${pids}" ]]; then
    echo "該当プロセス (PID: ${pids}) を停止中..."
    kill -TERM ${pids} 2>/dev/null || kill -9 ${pids} 2>/dev/null || true
    echo -e "${GREEN}停止完了しました。${NC}"
  else
    echo "稼働中のプロセスは見つかりませんでした。"
  fi
}

cmd_restart() {
  cmd_stop
  sleep 2
  cmd_start
}

cmd_status() {
  load_env
  echo -e "${BLUE}=== AskDrive システムステータス ===${NC}"
  echo "インストール済みバージョン: v$(sed -n 's/^[[:space:]]*version: "\([^"]*\)".*/\1/p' "${SCRIPT_DIR}/mix.exs" | head -n 1)（稼働中のバージョンは管理画面の見出し横に表示）"
  
  # 1. Ollama の確認
  echo -n "Ollama 状態: "
  if curl -s http://localhost:11434/api/version > /dev/null 2>&1; then
    local ollama_version
    ollama_version="$(curl -s http://localhost:11434/api/version | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')"
    echo -e "${GREEN}稼働中 (v${ollama_version})${NC}"
  elif ! ollama_needed; then
    echo "停止中（使わない設定のため起動していません。外部 API のみ）"
  else
    echo -e "${RED}停止中 または 未応答 (http://localhost:11434)${NC}"
  fi

  # 2. AskDrive プロセス状態
  echo -n "AskDrive プロセス: "
  local pids
  pids="$(pgrep -f "beam.*ask_drive" || true)"
  if [[ -n "${pids}" ]]; then
    echo -e "${GREEN}稼働中 (PID: ${pids})${NC}"
  else
    echo -e "${YELLOW}停止中${NC}"
  fi

  # 3. 常駐サービスの状態（macOS: launchd / Linux: systemd）
  if is_linux; then
    echo -n "systemd サービス (${SYSTEMD_UNIT}): "
    if systemd_registered; then
      local state pid
      state="$(systemctl is-active "${SYSTEMD_UNIT}" 2>/dev/null || true)"
      pid="$(systemctl show -p MainPID --value "${SYSTEMD_UNIT}" 2>/dev/null || echo 0)"
      if [[ "${state}" == "active" ]]; then
        echo -e "${GREEN}常駐稼働中 (PID: ${pid})${NC}"
      else
        echo -e "${YELLOW}登録済み (${state:-停止中})${NC}"
      fi
    else
      echo -e "${BLUE}未登録${NC}"
    fi
  else
    echo -n "launchd サービス (${SERVICE_NAME}): "
    local print_out
    if print_out="$(launchctl print "${LAUNCHD_TARGET}" 2>/dev/null)"; then
      local pid status_code
      pid="$(echo "${print_out}" | awk '/^[[:space:]]*pid = / {print $3; exit}')"
      status_code="$(echo "${print_out}" | sed -n 's/^[[:space:]]*last exit code = //p' | head -n 1)"
      if [[ -n "${pid}" && "${pid}" != "0" ]]; then
        echo -e "${GREEN}常駐稼働中 (PID: ${pid})${NC}"
      else
        echo -e "${YELLOW}登録済み (停止中 / 最終終了コード: ${status_code:-0})${NC}"
      fi
    elif launchd_legacy_registered; then
      echo -e "${YELLOW}旧方式で登録済み (LaunchAgent: ./app.sh service install で LaunchDaemon に移行してください)${NC}"
    else
      echo -e "${BLUE}未登録${NC}"
    fi
  fi

  # 5. 初回セットアップ（spec 6.12）: 未完了ならセットアップコードを表示する
  local setup_code_file
  setup_code_file="$(dirname "${DATABASE_PATH:-${SCRIPT_DIR}/ask_drive_prod.db}")/setup_code"
  if [[ -f "${setup_code_file}" ]]; then
    echo -e "${YELLOW}初回セットアップ: 未完了です。ブラウザで AskDrive を開き、次のセットアップコードを入力してください。${NC}"
    echo -e "  セットアップコード: ${GREEN}$(cat "${setup_code_file}")${NC}"
  fi

  # 4. HTTP(S) ヘルスチェック。既定は HTTPS（4443）。ASK_DRIVE_SSL=false のときは HTTP（PORT）
  local url
  url="$(app_url)"
  echo -n "Web エンドポイント: "
  if curl -sk -o /dev/null "${url}" > /dev/null 2>&1; then
    echo -e "${GREEN}応答あり (${url})${NC}"
  else
    echo -e "${YELLOW}接続不可 (${url})${NC}"
  fi
}

cmd_setup() {
  if [[ -f "${SCRIPT_DIR}/scripts/initial-setup.sh" ]]; then
    bash "${SCRIPT_DIR}/scripts/initial-setup.sh"
  else
    echo -e "${RED}scripts/initial-setup.sh が見つかりません。${NC}"
    exit 1
  fi
}

# .runtime の Ollama には ollama 本体だけでなく推論ランナー llama-server と
# ggml/llama の dylib 群が必要。旧セットアップは本体のみを配置していたため、
# モデルのロード時に "llama-server binary not found" で失敗する。
cmd_repair_ollama() {
  echo -e "${YELLOW}.runtime の Ollama を再インストールします...${NC}"
  if ! install_ollama_runtime; then
    echo -e "${RED}Ollama の再インストールに失敗しました。${NC}"
    exit 1
  fi
  echo -e "${GREEN}ollama と推論ランナーを ${RUNTIME_DIR} に再インストールしました。${NC}"
  echo "稼働中の Ollama があれば再起動してください: ./app.sh restart"
  cmd_deploy
}

# 管理画面の全体設定「Ollama（ローカル推論）」から実行する（F-837）。Ollama の本体と推論
# ランナーを .runtime に置くだけで、repair-ollama と違ってデプロイ（再ビルド・再起動）はしない。
# 稼働中の古い ollama serve は止める（アプリが新しいもので起動し直す）。
cmd_install_ollama() {
  echo "Ollama をダウンロードしています（数百 MB〜1 GB 以上。回線によって数分かかります）..."
  if ! install_ollama_runtime; then
    echo "Ollama のインストールに失敗しました。" >&2
    exit 1
  fi
  pkill -f "^(${RUNTIME_BIN}/)?ollama serve" 2>/dev/null || true
  echo "Ollama を ${RUNTIME_DIR} にインストールしました。"
}

# 管理画面の「インストールとアップデート」から実行する（F-839）。pandoc の公式の
# スタンドアロン版を .runtime/bin に置く（初回セットアップと同じ手順。sudo 不要）。
cmd_install_pandoc() {
  echo "pandoc をダウンロードしています..."
  if ! install_pandoc; then
    echo "pandoc のインストールに失敗しました。" >&2
    exit 1
  fi
  echo "pandoc を ${RUNTIME_BIN}/pandoc にインストールしました（$("${RUNTIME_BIN}/pandoc" --version | head -n 1)）。"
}

cmd_admin() {
  local sub="${1:-}"
  shift || true

  load_env
  cd "${SCRIPT_DIR}"

  case "${sub}" in
    grant)
      local email="${1:-}"
      if [[ -z "${email}" ]]; then
        echo -e "${RED}使用方法: ./app.sh admin grant <email>${NC}"
        exit 1
      fi
      MIX_ENV="${MIX_ENV:-prod}" mix ask_drive.grant_admin "${email}"
      ;;
    *)
      echo -e "${RED}使用方法: ./app.sh admin grant <email>${NC}"
      exit 1
      ;;
  esac
}

# 端末の電子証明書によるアクセス制限（6.14 節）: 締め出されたときの復旧用
cmd_mtls() {
  load_env
  cd "${SCRIPT_DIR}"

  case "${1:-}" in
    status|off|monitor|enforce|issue)
      MIX_ENV="${MIX_ENV:-prod}" mix ask_drive.mtls "$@"
      ;;
    *)
      echo -e "${RED}使用方法: ./app.sh mtls status | off${NC}"
      exit 1
      ;;
  esac
}

# 待ち受けポートとリバースプロキシ（F-1013）: 管理画面で変えた設定を戻すための復旧用。
# 設定は ssl/listen.json。プロキシの解除は再起動なしで反映、ポートは再起動で反映する。
cmd_network() {
  load_env
  cd "${SCRIPT_DIR}"

  case "${1:-}" in
    status|proxy-off|gateway-off)
      MIX_ENV="${MIX_ENV:-prod}" mix ask_drive.network "$@"
      ;;
    ports-reset)
      MIX_ENV="${MIX_ENV:-prod}" mix ask_drive.network ports-reset
      echo "再起動して反映します..."
      if service_registered; then service_restart; else cmd_restart; fi
      ;;
    *)
      echo -e "${RED}使用方法: ./app.sh network status | proxy-off | ports-reset | gateway-off${NC}"
      exit 1
      ;;
  esac
}

# ログイン認証（F-1308）: 管理画面に入れなくなったときの復旧用。稼働中のサービスは
# リクエストごとに設定を読むため、再起動なしで反映される。
cmd_auth() {
  load_env
  cd "${SCRIPT_DIR}"

  case "${1:-}" in
    status|disable|enable|ldap|oauth)
      MIX_ENV="${MIX_ENV:-prod}" mix ask_drive.auth "$@"
      ;;
    *)
      echo -e "${RED}使用方法: ./app.sh auth status | disable | enable [email ...] | ldap on|off | oauth on|off${NC}"
      exit 1
      ;;
  esac
}

# Drive 同期の認証設定は管理画面（ログイン + 昇格が必要）からだけでなく、
# CLI からも直接できるようにする。初回セットアップ直後や、社員ログインの
# OAuth がまだ通っていない状況でも Drive 同期だけは先に設定できる。
cmd_drive() {
  local sub="${1:-}"
  shift || true

  load_env
  cd "${SCRIPT_DIR}"

  case "${sub}" in
    service-account)
      # 引数なし、またはファイルが無い場合は JSON を対話的に貼り付けるモードへ
      # 自動的にフォールバックする（mix タスク側で処理する）。--subject もそのまま渡す。
      MIX_ENV="${MIX_ENV:-prod}" mix ask_drive.set_drive_service_account "$@"
      ;;
    *)
      echo -e "${RED}使用方法: ./app.sh drive service-account [path-to-key.json] [--subject user@example.com]${NC}"
      echo "  パスを省略すると、JSON の中身を貼り付けて設定できます。"
      exit 1
      ;;
  esac
}

cmd_backup() {
  load_env
  cd "${SCRIPT_DIR}"
  MIX_ENV="${MIX_ENV:-prod}" mix ask_drive.backup "$@"
}

# アプリ専用の Ollama（.runtime/bin）をそのまま操作する。
# 例: ./app.sh ollama pull qwen3:4b-instruct-2507-q4_K_M / ./app.sh ollama list
# 通常はアプリが起動時・管理画面から必要なモデルを取得するため、手動操作は不要。
cmd_ollama() {
  load_env
  if ! command -v ollama >/dev/null 2>&1; then
    echo -e "${RED}ollama が見つかりません（${RUNTIME_BIN}）。scripts/initial-setup.sh を実行してください。${NC}"
    exit 1
  fi
  ollama "$@"
}

cmd_deploy() {
  if ! command -v mix >/dev/null 2>&1; then
    echo -e "${YELLOW}mix が見つからないため、初期セットアップ (setup) を実行します...${NC}"
    cmd_setup
    return 0
  fi

  if [[ -f "${SCRIPT_DIR}/scripts/deploy.sh" ]]; then
    bash "${SCRIPT_DIR}/scripts/deploy.sh"
  else
    echo -e "${RED}scripts/deploy.sh が見つかりません。${NC}"
    exit 1
  fi
}

# 直接アップデートできる元のバージョンの下限（仕様 12.10、F-1520・F-1522・F-1523）。
# ZIP を取る・タグを checkout する前に、稼働中のバージョンのコードで行き先の release.json を確かめる。
# 直接上げられなければ、中継のバージョンの道筋と ./app.sh update --ver vX.Y.Z を表示して止まる。
# release.json を読めないとき（通信の失敗など）もアップデートしない。
latest_release_version() {
  curl -sL "https://api.github.com/repos/kh813/ask-drive/releases/latest" | grep '"tag_name":' | sed -E 's/.*"tag_name": *"v?([^"]+)".*/\1/' || echo ""
}

upgrade_check() {
  local ver="$1"
  if ! command -v mix >/dev/null 2>&1; then
    echo -e "${YELLOW}mix が見つからないため、直接アップデートできるかの確認を省きます。${NC}"
    return 0
  fi
  echo -e "${YELLOW}==> v${ver#v} へ直接アップデートできるかを確認中...${NC}"
  local status=0
  MIX_ENV="${MIX_ENV:-prod}" mix ask_drive.upgrade_check "${ver}" || status=$?
  if [[ ${status} -ne 0 ]]; then
    echo -e "${RED}アップデートを中止しました（稼働中のバージョンはそのままです）。${NC}"
    exit 1
  fi
}

cmd_update() {
  local auto_yes="false"
  local target_ver=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes|-y)
        auto_yes="true"
        shift
        ;;
      --ver|-v)
        target_ver="${2:-}"
        shift 2 || true
        ;;
      --build-only)
        # 管理画面から（F-1502）: 稼働中のサーバーはそのままビルドだけ行う（再起動は管理画面側）
        export ASK_DRIVE_DEPLOY_BUILD_ONLY=1
        shift
        ;;
      *)
        echo -e "${RED}未知の update オプション: '$1'${NC}"
        echo "使用方法: ./app.sh update [--yes] [--ver <version>] [--build-only]"
        exit 1
        ;;
    esac
  done

  echo -e "${BLUE}=== AskDrive 自己アップデート ===${NC}"
  cd "${SCRIPT_DIR}"

  local repo_url="https://github.com/kh813/ask-drive"

  if [[ ! -d "${SCRIPT_DIR}/.git" ]]; then
    # 非 Git (ZIP 展開環境) でのアップデート
    echo "ZIP インストール環境を検出しました。GitHub Release から更新を取得します..."
    local download_ver="${target_ver}"
    if [[ -z "${download_ver}" ]]; then
      # 最新リリースタグの取得 (macOS BSD sed および Linux GNU sed 互換)
      download_ver="$(latest_release_version)"
    fi

    # 先頭の v / V を除去して正規化
    download_ver="${download_ver#v}"
    download_ver="${download_ver#V}"

    if [[ -z "${download_ver}" ]]; then
      echo -e "${RED}最新バージョン情報を取得できませんでした。ネットワーク接続または '--ver <version>' で明示してください。${NC}"
      exit 1
    fi

    echo "対象バージョン: v${download_ver}"
    upgrade_check "${download_ver}"
    if [[ "${auto_yes}" != "true" ]]; then
      read -rp "バージョン v${download_ver} をダウンロードしてアップデートを実行しますか？ (y/N): " answer
      if [[ "${answer}" != "y" && "${answer}" != "Y" ]]; then
        echo "アップデートを中止しました。"
        return 0
      fi
    fi

    local zip_url="${repo_url}/releases/download/v${download_ver}/ask-drive-v${download_ver}.zip"
    # このユーザーだけが書ける一時ディレクトリに置く（/tmp の決まった名前だと、同じマシンの
    # ほかのユーザーが先にファイルやリンクを作って中身を差し替えられるため）
    local tmp_dir
    tmp_dir="$(mktemp -d)"
    local tmp_zip="${tmp_dir}/ask-drive-v${download_ver}.zip"
    echo -e "${YELLOW}==> ${zip_url} をダウンロード中...${NC}"
    curl -fL -o "${tmp_zip}" "${zip_url}"

    echo -e "${YELLOW}==> アーカイブを展開中...${NC}"
    if ! unzip -tq "${tmp_zip}" >/dev/null; then
      rm -rf "${tmp_dir}"
      echo -e "${RED}ダウンロードしたアーカイブが壊れています。アップデートを中止しました。${NC}"
      exit 1
    fi
    unzip -o -q "${tmp_zip}" -d "${SCRIPT_DIR}"
    rm -rf "${tmp_dir}"
    chmod +x "${SCRIPT_DIR}/app.sh" "${SCRIPT_DIR}/scripts"/*.sh 2>/dev/null || true
  else
    # Git 環境でのアップデート
    # タグを checkout したあと（管理画面からのアップデートは常にタグを指定する）はブランチから
    # 外れていて git pull できないため、--ver がなければ最新のリリースのタグに切り替える
    if [[ -z "${target_ver}" ]] && ! git symbolic-ref -q HEAD >/dev/null 2>&1; then
      target_ver="$(latest_release_version)"
      if [[ -z "${target_ver}" ]]; then
        echo -e "${RED}最新バージョン情報を取得できませんでした。ネットワーク接続または '--ver <version>' で明示してください。${NC}"
        exit 1
      fi
      target_ver="v${target_ver#v}"
      echo "ブランチから外れているため（タグを checkout 済み）、最新のリリース ${target_ver} に切り替えます。"
    fi

    if [[ -n "${target_ver}" ]]; then
      echo "指定バージョン: ${target_ver}"
      upgrade_check "${target_ver}"
      if [[ "${auto_yes}" != "true" ]]; then
        read -rp "バージョン ${target_ver} に切り替えてアップデート/ロールバックを実行しますか？ (y/N): " answer
        if [[ "${answer}" != "y" && "${answer}" != "Y" ]]; then
          echo "アップデートを中止しました。"
          return 0
        fi
      fi

      echo -e "${YELLOW}==> バージョン ${target_ver} をチェックアウト中...${NC}"
      git fetch --tags --all || true
      git checkout "${target_ver}"
    else
      echo "最新バージョンへの更新を確認中..."
      git fetch origin || true
      local local_hash upstream_hash
      local_hash="$(git rev-parse HEAD 2>/dev/null || echo "")"
      upstream_hash="$(git rev-parse '@{u}' 2>/dev/null || echo "")"

      if [[ -n "${local_hash}" && -n "${upstream_hash}" && "${local_hash}" == "${upstream_hash}" ]]; then
        echo -e "${GREEN}既に最新のバージョンです (${local_hash:0:7})。${NC}"
        if [[ "${auto_yes}" != "true" ]]; then
          read -rp "再ビルドとマイグレーションを再実行しますか？ (y/N): " answer
          if [[ "${answer}" != "y" && "${answer}" != "Y" ]]; then
            return 0
          fi
        fi
      else
        if [[ "${auto_yes}" != "true" ]]; then
          read -rp "最新コードを取得してアップデートを実行しますか？ (y/N): " answer
          if [[ "${answer}" != "y" && "${answer}" != "Y" ]]; then
            echo "アップデートを中止しました。"
            return 0
          fi
        fi
        echo -e "${YELLOW}==> 最新コードを取得中 (git pull)...${NC}"
        git pull --rebase origin "$(git branch --show-current)"
      fi
    fi
  fi

  # デプロイスクリプトの実行
  cmd_deploy
}

# --- launchd サービス管理 (macOS) ---
#
# システムデーモン (/Library/LaunchDaemons/com.askdrive.server.plist) として、このスクリプトを
# 実行している一般ユーザーの権限（UserName / GroupName）で動かす。
# macOS 15 以降の「ローカルネットワーク」プライバシー制限は LaunchAgent（ユーザーエージェント）の
# 通信をブロックし、ヘッドレスプロセスでは許可ダイアログを出せないため、制限の対象外である
# LaunchDaemon として登録する（Apple TN3179）。
# 登録（install）と解除（uninstall）には sudo が必要。登録時に /etc/sudoers.d/askdrive を置き、
# このユーザーが system/com.askdrive.server の kickstart / kill だけをパスワードなしで実行できる
# ようにする。これにより、以降の ./app.sh deploy（再起動を含む）は管理者の介在なしに実行できる。

launchd_daemon_registered() {
  launchctl print "${LAUNCHD_TARGET}" >/dev/null 2>&1
}

launchd_legacy_registered() {
  launchctl list "${SERVICE_NAME}" >/dev/null 2>&1
}

# 旧エージェントや既存のプロセスが終了し、ポートを手放すまで待つ
wait_for_askdrive_stop() {
  local i
  for ((i = 0; i < 20; i++)); do
    if [[ -z "$(pgrep -f "beam.*ask_drive" || true)" ]]; then
      return 0
    fi
    sleep 1
  done
  cmd_stop
}

launchd_install() {
  ensure_dirs
  local user group plist_tmp sudoers_tmp
  user="$(id -un)"
  group="$(id -gn)"
  plist_tmp="$(mktemp)"
  sudoers_tmp="$(mktemp)"

  echo -e "${GREEN}==> launchd サービスを生成・登録します: ${PLIST_FILE}（sudo が必要です）${NC}"

  launchd_plist_content "${SCRIPT_DIR}" "${user}" "${group}" "${HOME}" "${SERVICE_NAME}" > "${plist_tmp}"
  launchd_sudoers_content "${user}" "/bin/launchctl" "${LAUNCHD_TARGET}" > "${sudoers_tmp}"

  if ! plutil -lint "${plist_tmp}" >/dev/null; then
    echo -e "${RED}plist の検証に失敗しました。登録を中止します。${NC}"
    rm -f "${plist_tmp}" "${sudoers_tmp}"
    return 1
  fi

  if ! sudo visudo -cf "${sudoers_tmp}" >/dev/null; then
    echo -e "${RED}sudoers の検証に失敗しました。登録を中止します。${NC}"
    rm -f "${plist_tmp}" "${sudoers_tmp}"
    return 1
  fi

  # 旧エージェント（~/Library/LaunchAgents）が登録されていれば解除し、プロセスがポートを
  # 手放すまで待ってからデーモンを登録する（ポート競合・二重起動の防止）
  if launchd_legacy_registered || [[ -f "${LEGACY_PLIST_FILE}" ]]; then
    echo -e "${YELLOW}旧 LaunchAgent (${LEGACY_PLIST_FILE}) を解除して LaunchDaemon に移行します...${NC}"
    launchctl bootout "gui/$(id -u)" "${LEGACY_PLIST_FILE}" 2>/dev/null ||
      launchctl bootout "gui/$(id -u)/${SERVICE_NAME}" 2>/dev/null ||
      launchctl unload -w "${LEGACY_PLIST_FILE}" 2>/dev/null || true
    rm -f "${LEGACY_PLIST_FILE}"
    wait_for_askdrive_stop
  fi

  # 既にデーモンとして登録済みなら一度 bootout して入れ替える
  if launchd_daemon_registered; then
    sudo /bin/launchctl bootout system "${PLIST_FILE}" 2>/dev/null ||
      sudo /bin/launchctl bootout "${LAUNCHD_TARGET}" 2>/dev/null || true
    wait_for_askdrive_stop
  fi

  sudo install -o root -g wheel -m 0644 "${plist_tmp}" "${PLIST_FILE}"
  sudo install -o root -g wheel -m 0440 "${sudoers_tmp}" "${SUDOERS_FILE}"
  rm -f "${plist_tmp}" "${sudoers_tmp}"

  sudo /bin/launchctl enable "${LAUNCHD_TARGET}" 2>/dev/null || true

  # bootout の直後は bootstrap が一時的に失敗することがあるため、最大 5 回まで再試行する
  local attempt
  for attempt in 1 2 3 4 5; do
    if sudo /bin/launchctl bootstrap system "${PLIST_FILE}" 2>/dev/null; then
      break
    fi
    if [[ "${attempt}" -eq 5 ]]; then
      echo -e "${RED}launchctl bootstrap に失敗しました。${NC}"
      sudo /bin/launchctl bootstrap system "${PLIST_FILE}"
      return 1
    fi
    sleep 1
  done

  echo -e "${GREEN}launchd サービス (${SERVICE_NAME}) を登録・有効化しました。サーバー起動時に自動で開始します。${NC}"
}

launchd_uninstall() {
  echo -e "${YELLOW}==> launchd サービスを解除します（sudo が必要です）...${NC}"
  if launchd_daemon_registered || [[ -f "${PLIST_FILE}" ]]; then
    sudo /bin/launchctl bootout system "${PLIST_FILE}" 2>/dev/null ||
      sudo /bin/launchctl bootout "${LAUNCHD_TARGET}" 2>/dev/null || true
  fi
  sudo rm -f "${PLIST_FILE}" "${SUDOERS_FILE}"

  if launchd_legacy_registered || [[ -f "${LEGACY_PLIST_FILE}" ]]; then
    launchctl bootout "gui/$(id -u)" "${LEGACY_PLIST_FILE}" 2>/dev/null ||
      launchctl bootout "gui/$(id -u)/${SERVICE_NAME}" 2>/dev/null ||
      launchctl unload -w "${LEGACY_PLIST_FILE}" 2>/dev/null || true
    rm -f "${LEGACY_PLIST_FILE}"
  fi
  echo -e "${GREEN}サービスを解除しました。${NC}"
}

launchd_warn_legacy() {
  echo -e "${YELLOW}旧方式（LaunchAgent）で登録されています。同一 LAN からの接続を許可するため、./app.sh service install を実行して LaunchDaemon に移行してください。${NC}"
}

launchd_start() {
  echo -e "${GREEN}==> launchd サービスを開始します...${NC}"
  if launchd_daemon_registered; then
    sudo -n /bin/launchctl kickstart "${LAUNCHD_TARGET}" || {
      echo -e "${RED}launchctl kickstart に失敗しました（sudo の許可設定がない場合は ./app.sh service install をやり直してください）。${NC}"
      return 1
    }
    echo -e "${GREEN}開始コマンドを送信しました。${NC}"
  elif launchd_legacy_registered; then
    launchd_warn_legacy
    launchctl start "${SERVICE_NAME}"
    echo -e "${GREEN}開始コマンドを送信しました。${NC}"
  else
    echo -e "${YELLOW}サービスが登録されていません。./app.sh service install を先に実行してください。${NC}"
    return 1
  fi
}

launchd_stop() {
  echo -e "${YELLOW}==> launchd サービスを停止します...${NC}"
  if launchd_daemon_registered; then
    sudo -n /bin/launchctl kill SIGTERM "${LAUNCHD_TARGET}" || {
      echo -e "${RED}launchctl kill に失敗しました（sudo の許可設定がない場合は ./app.sh service install をやり直してください）。${NC}"
      return 1
    }
    echo -e "${GREEN}停止コマンドを送信しました。${NC}"
  elif launchd_legacy_registered; then
    launchd_warn_legacy
    launchctl stop "${SERVICE_NAME}" || true
    echo -e "${GREEN}停止コマンドを送信しました。${NC}"
  else
    echo -e "${YELLOW}サービスが登録されていません。./app.sh service install を先に実行してください。${NC}"
    return 1
  fi
}

launchd_restart() {
  echo -e "${GREEN}==> launchd サービスを再起動します...${NC}"
  if launchd_daemon_registered; then
    sudo -n /bin/launchctl kickstart -k "${LAUNCHD_TARGET}" || {
      echo -e "${RED}launchctl kickstart -k に失敗しました（sudo の許可設定がない場合は ./app.sh service install をやり直してください）。${NC}"
      return 1
    }
    echo -e "${GREEN}再起動完了しました。${NC}"
  elif launchd_legacy_registered; then
    launchd_warn_legacy
    launchctl kickstart -k "gui/$(id -u)/${SERVICE_NAME}" 2>/dev/null || {
      launchctl stop "${SERVICE_NAME}" || true
      sleep 2
      launchctl start "${SERVICE_NAME}"
    }
    echo -e "${GREEN}再起動完了しました。${NC}"
  else
    echo -e "${YELLOW}サービスが登録されていません。./app.sh service install を先に実行してください。${NC}"
    return 1
  fi
}


# --- systemd サービス管理 (Linux) ---
#
# システムサービス (/etc/systemd/system/askdrive.service) として、このスクリプトを実行している
# 一般ユーザーの権限で動かす。登録（install）と解除（uninstall）には sudo が必要。
# 登録時に /etc/sudoers.d/askdrive を置き、このユーザーが askdrive サービスの
# start / stop / restart だけをパスワードなしで実行できるようにする。これにより、以降の
# ./app.sh deploy（再起動を含む）は管理者の介在なしに実行できる。

systemd_registered() {
  systemctl list-unit-files "${SYSTEMD_UNIT}" --no-legend 2>/dev/null | grep -q "${SYSTEMD_UNIT}"
}

systemd_install() {
  ensure_dirs
  local user group systemctl_bin unit_tmp sudoers_tmp
  user="$(id -un)"
  group="$(id -gn)"
  systemctl_bin="$(command -v systemctl)"
  unit_tmp="$(mktemp)"
  sudoers_tmp="$(mktemp)"

  echo -e "${GREEN}==> systemd サービスを登録します: ${SYSTEMD_UNIT_FILE}（sudo が必要です）${NC}"

  systemd_unit_content "${SCRIPT_DIR}" "${user}" "${group}" "${HOME}" > "${unit_tmp}"
  systemd_sudoers_content "${user}" "${systemctl_bin}" "${SYSTEMD_UNIT}" > "${sudoers_tmp}"

  if ! sudo visudo -cf "${sudoers_tmp}" >/dev/null; then
    echo -e "${RED}sudoers の検証に失敗しました。登録を中止します。${NC}"
    rm -f "${unit_tmp}" "${sudoers_tmp}"
    return 1
  fi

  sudo install -m 0644 "${unit_tmp}" "${SYSTEMD_UNIT_FILE}"
  sudo install -m 0440 "${sudoers_tmp}" "${SUDOERS_FILE}"
  rm -f "${unit_tmp}" "${sudoers_tmp}"

  sudo systemctl daemon-reload
  sudo systemctl enable --now "${SYSTEMD_UNIT}"
  echo -e "${GREEN}systemd サービス (${SYSTEMD_UNIT}) を登録・起動しました。サーバー起動時に自動で開始します。${NC}"
}

systemd_uninstall() {
  echo -e "${YELLOW}==> systemd サービスを解除します（sudo が必要です）...${NC}"
  if systemd_registered; then
    sudo systemctl disable --now "${SYSTEMD_UNIT}" || true
  fi
  sudo rm -f "${SYSTEMD_UNIT_FILE}" "${SUDOERS_FILE}"
  sudo systemctl daemon-reload
  echo -e "${GREEN}サービスを解除しました。${NC}"
}

# start / stop / restart は sudoers で許可済み（-n: パスワードを求めず、未許可なら即失敗）
systemd_ctl() {
  local action="$1"
  if ! systemd_registered; then
    echo -e "${YELLOW}サービスが登録されていません。./app.sh service install を先に実行してください。${NC}"
    return 1
  fi
  sudo -n "$(command -v systemctl)" "${action}" "${SYSTEMD_UNIT}" || {
    echo -e "${RED}systemctl ${action} に失敗しました（sudo の許可設定がない場合は ./app.sh service install をやり直してください）。${NC}"
    return 1
  }
}

# --- 常駐サービス（OS ごとに launchd / systemd へ振り分け）---

service_install() { if is_linux; then systemd_install; else launchd_install; fi; }
service_uninstall() { if is_linux; then systemd_uninstall; else launchd_uninstall; fi; }
service_start() { if is_linux; then systemd_ctl start; else launchd_start; fi; }
service_stop() { if is_linux; then systemd_ctl stop; else launchd_stop; fi; }

service_restart() {
  if is_linux; then
    echo -e "${GREEN}==> systemd サービスを再起動します...${NC}"
    systemd_ctl restart && echo -e "${GREEN}再起動しました。${NC}"
  else
    launchd_restart
  fi
}

# デプロイ等から使う: 常駐サービスとして登録済みか
service_registered() {
  if is_linux; then
    systemd_registered
  else
    launchd_daemon_registered || launchd_legacy_registered
  fi
}

service_status() {
  cmd_status
}

# --- コマンドディスパッチ ---

if [[ $# -eq 0 ]]; then
  show_help
  exit 0
fi

COMMAND="$1"
shift || true

case "${COMMAND}" in
  start)
    cmd_start "$@"
    ;;
  stop)
    cmd_stop "$@"
    ;;
  restart)
    cmd_restart "$@"
    ;;
  status)
    cmd_status "$@"
    ;;
  setup)
    cmd_setup "$@"
    ;;
  deploy)
    cmd_deploy "$@"
    ;;
  update)
    cmd_update "$@"
    ;;
  repair-ollama)
    cmd_repair_ollama "$@"
    ;;
  install-ollama)
    cmd_install_ollama "$@"
    ;;
  install-pandoc)
    cmd_install_pandoc "$@"
    ;;
  admin)
    cmd_admin "$@"
    ;;
  auth)
    cmd_auth "$@"
    ;;
  network)
    cmd_network "$@"
    ;;
  mtls)
    cmd_mtls "$@"
    ;;
  drive)
    cmd_drive "$@"
    ;;
  backup)
    cmd_backup "$@"
    ;;
  ollama)
    cmd_ollama "$@"
    ;;
  service)
    SUB_COMMAND="${1:-}"
    shift || true
    case "${SUB_COMMAND}" in
      install)
        service_install "$@"
        ;;
      uninstall)
        service_uninstall "$@"
        ;;
      start)
        service_start "$@"
        ;;
      stop)
        service_stop "$@"
        ;;
      restart)
        service_restart "$@"
        ;;
      status)
        service_status "$@"
        ;;
      registered)
        # 終了コードで返す（scripts/deploy.sh が使う）: 0 = 常駐サービスとして登録済み
        service_registered
        ;;
      *)
        echo -e "${RED}未知の service サブコマンド: '${SUB_COMMAND}'${NC}"
        echo "利用可能: install, uninstall, start, stop, restart, status, registered"
        exit 1
        ;;
    esac
    ;;
  --help|-h|help)
    show_help
    exit 0
    ;;
  *)
    echo -e "${RED}未知のコマンド: '${COMMAND}'${NC}"
    show_help
    exit 1
    ;;
esac

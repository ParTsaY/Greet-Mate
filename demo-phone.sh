#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
umask 077
mkdir -p data
if [[ ! -f data/demo.env ]]; then
  printf 'PGPASSWORD=%s\nGREET_PG_PORT=55437\nGREET_PG_IMAGE=postgres:17-alpine\n' "$(openssl rand -hex 24)" > data/demo.env
fi
set -a
source data/demo.env
set +a
export DATABASE_URL="postgresql://greet@127.0.0.1:${GREET_PG_PORT}/greet_mate"
docker compose --env-file data/demo.env -p greetmate_phone up -d --wait db
if [[ ! -x .venv/bin/python ]]; then
  python3 -m venv .venv
fi
if ! .venv/bin/python -c 'import uvicorn, backend.seed_demo, backend.main' 2>/dev/null; then
  .venv/bin/python -m pip install -r backend/requirements.txt
fi
.venv/bin/python -m backend.seed_demo > data/seed-result.txt
if grep -q 'Общий пароль' data/seed-result.txt; then
  mv data/seed-result.txt data/login.txt
fi
echo 'Данные входа в data/login.txt. Для показа используйте обычный вход Артёма.'
export GREET_MAIL_MODE=console
exec .venv/bin/python -m uvicorn backend.main:app --host 127.0.0.1 --port 18765

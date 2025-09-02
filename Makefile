SHELL := /bin/bash
preflight: ; ./preflight.sh
setup-models: ; ./setup-models.sh
up: ; docker compose --env-file .env up -d
down: ; docker compose down
logs: ; docker compose logs -f --tail=200
update: ; docker compose pull && docker compose up -d
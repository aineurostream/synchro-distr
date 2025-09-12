SHELL := /bin/bash
preflight: ; ./preflight.sh
setup-models: ; ./setup-models.sh
pull: ; docker compose pull
up: ; make pull && docker compose up -d
down: ; docker compose down
uninstall: ; docker compose down --rmi all --volumes --remove-orphans
logs: ; docker compose logs -f --tail=200
update: ; make pull && docker compose up -d
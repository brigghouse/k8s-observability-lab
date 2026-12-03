# k8s-observability-lab
#   make tools   install pinned CLI tools into ./.bin (checksums verified)
#   make lint    every check that needs no cluster (same as the CI "static" job)
#   make up      kind cluster + image + monitoring + Kyverno + app
#   make test    smoke test, then chaos test, against the running lab
#   make docker-check  alert rules vs the real app in plain Docker (no kind)
#   make down    delete the cluster
SHELL := /usr/bin/env bash
.SHELLFLAGS := -euo pipefail -c
export PATH := $(CURDIR)/.bin:$(PATH)

API_SRC ?= .work/secure-api-platform

.PHONY: help tools lint rules-test policy-test up test smoke chaos docker-check down clean

help:
	@grep -E '^#   make' Makefile | sed 's/^#   //'

tools:
	./scripts/install-tools.sh

lint: tools
	./scripts/static-checks.sh

rules-test: tools
	./scripts/render-rules.sh
	promtool test rules tests/rules/probe-sli.test.yaml tests/rules/request-sli.test.yaml

policy-test: tools
	kyverno test policies/kyverno/tests

up:
	API_SRC=$(API_SRC) ./scripts/up.sh

test: smoke chaos

smoke:
	./tests/smoke.sh

chaos:
	./tests/chaos.sh

docker-check: tools
	./tests/docker-alert-check.sh

down:
	./scripts/down.sh

clean:
	rm -rf build .work

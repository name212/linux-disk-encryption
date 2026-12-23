# Copyright 2026
# license that can be found in the LICENSE file.

_NBDE_ROOT_DIR_SLASH := $(dir $(realpath $(lastword $(MAKEFILE_LIST))))
_NBDE_ROOT_DIR := $(_NBDE_ROOT_DIR_SLASH:/=)

REGISTRY ?= nmit212/nbde

PLATFORMS ?= linux/amd64,linux/arm64

TANG_VERSION ?= git.a50fcc7a_git.ada56bcf
TANG_BASE_IMAGE ?= padhihomelab/tang:$(TANG_VERSION)

NGINX_VERSION ?= 1.30.9
NGINX_ALPINE_VERSION ?= alpine3.24

NGINX_BASE_IMAGE ?= nginx:$(NGINX_VERSION)-$(NGINX_ALPINE_VERSION) 

COMPOSE_FILE_PATH = $(_NBDE_ROOT_DIR_SLASH)/docker-compose.yaml
COMPOSE_ENV_PATH = $(_NBDE_ROOT_DIR_SLASH)/.env
COMPOSE_ENV_EXAMPLE_PATH = $(_NBDE_ROOT_DIR_SLASH)/.env.example

define INCLUDE_NBDE_VERSION
${INCLUDE_DOCKER_UTILS} \
function nbde_image_tag() { \
	local image_suffix="$$1"; \
	if [ -z "$$image_suffix" ]; then \
		echo_error "image suffix is empty"; \
		return 1; \
	fi; \
	local version=""; \
	local version_file="$(_NBDE_ROOT_DIR_SLASH)/VERSION"; \
	if ! version="$$(cat "$$version_file")"; then \
		echo_error "cannot get ndbe version from '$$version_file'"; \
		return 1; \
	fi; \
	version="$$(trim_spaces "$$version")"; \
	if [ -z "$$version" ]; then \
		echo_error "get empty ndbe version from '$$version_file'"; \
		return 1; \
	fi; \
	local re="^v?[0-9]+(\.[0-9]+)?(\.[0-9]+)?$$"; \
	if ! [[ "$$version" =~ $$re ]]; then \
		echo_error "version '$$version' is not valid. Should match '$$re'"; \
		return 1; \
	fi; \
	if [[ "$$version" != v* ]]; then \
		version="v$${version}"; \
	fi; \
	local tag="$${version}-$${image_suffix}"; \
	tag="$$(docker_slugify_tag "$$tag")"; \
	echo -n "$(REGISTRY):$${tag}"; \
};
endef

##@ NBDE. Build and Push packages repo for install clevis on remote

DEBIAN_BASED_OSES ?= ubuntu:26.04 ubuntu:24.04 debian:trixie debian:bookworm

CLEVIS_REPO_PREFIX_FOR_SUFFIX = clevis-repo

nbde/build/clevis-repo/debian-based: export DOCKER_IMAGE_BUILD_PLATFORMS = $(PLATFORMS)
nbde/build/clevis-repo/debian-based: export DOCKER_IMAGE_BUILD_AUTO_BUILDER = true
nbde/build/clevis-repo/debian-based: docker/buildx/install-qemu ## Build and push multi-arch clevis packages repo
	@##~ REGISTRY=URL                  - target docker registry (default: $(REGISTRY))
	@##~ PLATFORMS=LIST                - target platforms (default: $(PLATFORMS))
	@##~ DEBIAN_BASED_OSES=IMAGES_LIST - space separated os images tags (like ubuntu:26:04) (default $(DEBIAN_BASED_OSES))
	@${INCLUDE_NBDE_VERSION} \
	oses_list_str="$(DEBIAN_BASED_OSES)"; \
	if [ -z "$$oses_list_str" ]; then \
		exit_with_err "DEBIAN_BASED_OSES not passed"; \
	fi; \
	declare -a oses_list_full=(); \
	if ! split_by_space "oses_list_full" "$$oses_list_str" "trim_spaces"; then \
		exit_with_err "cannot split by space DEBIAN_BASED_OSES '$$oses_list_str'"; \
	fi; \
	declare -a oses_list=(); \
	for os_f in "$${oses_list_full[@]}"; do \
		if [ -z "$$os_f" ]; then \
			continue; \
		fi; \
		oses_list+=("$$os_f"); \
	done; \
	if [[ "$${#oses_list[@]}" == "0" ]]; then \
		exit_with_err "consume empty oses list"; \
	fi; \
	declare -A got_tags=(); \
	for os in "$${oses_list[@]}"; do \
		target_tag=""; \
		if ! target_tag="$$(nbde_image_tag "$(CLEVIS_REPO_PREFIX_FOR_SUFFIX)-$${os}")"; then \
			exit_with_err "Cannot get clevis repo target image tag for os $$os"; \
		fi; \
		declare -A build_args=(); \
		build_args["BASE_IMAGE"]="$$os"; \
		res_tag=""; \
		if ! RES_TAG_DEST_VAR="res_tag" docker_build_and_push docker_build \
			"$$target_tag" \
			"build_args" \
			"" \
			"$(_NBDE_ROOT_DIR_SLASH)/clevis-packages-dump/debian-based/Dockerfile" \
			"$(_NBDE_ROOT_DIR_SLASH)/clevis-packages-dump/debian-based" > /dev/null; then \
			exit_with_err "Failed to build and push $$target_tag for os $$os"; \
		fi; \
		got_tags["$$os"]="$$res_tag"; \
	done; \
	echo_info "All clevis repo for debian based oses build:"; \
	for os_t in "$${!got_tags[@]}"; do \
		echo_info "  $$os_t -> $${got_tags[$$os_t]}"; \
	done

##@ NBDE. Build and Push

nbde/build/tang: export DOCKER_IMAGE_BUILD_PLATFORMS = $(PLATFORMS)
nbde/build/tang: export DOCKER_IMAGE_BUILD_AUTO_BUILDER = true
nbde/build/tang: docker/buildx/install-qemu ## Build and push multi-arch Tang image
	@##~ REGISTRY=URL             - target docker registry (default: $(REGISTRY))
	@##~ PLATFORMS=LIST           - target platforms (default: $(PLATFORMS))
	@##~ TANG_BASE_IMAGE=IMAGE    - base tang image (default: $(TANG_BASE_IMAGE))
	@##~ TANG_VERSION=VERSION_TAG - tang version tag (default: $(TANG_VERSION))
	@${INCLUDE_NBDE_VERSION} \
	target_tag=""; \
	if ! target_tag="$$(nbde_image_tag "tang-$(TANG_VERSION)")"; then \
		exit_with_err "Cannot get tang target image tag"; \
	fi; \
	declare -A build_args=(); \
	build_args["TANG_IMAGE"]="$(TANG_BASE_IMAGE)"; \
	res_tag=""; \
	if ! RES_TAG_DEST_VAR="res_tag" docker_build_and_push docker_build \
		"$$target_tag" \
		"build_args" \
		"" \
		"$(_NBDE_ROOT_DIR_SLASH)/tang/Dockerfile" \
		"$(_NBDE_ROOT_DIR_SLASH)/tang" > /dev/null; then \
		exit_with_err "Failed to build and push $$target_tag"; \
	fi; \
	echo_info "Successfully pushed Tang image: '$$res_tag'"

nbde/build/proxy: export DOCKER_IMAGE_BUILD_PLATFORMS = $(PLATFORMS)
nbde/build/proxy: export DOCKER_IMAGE_BUILD_AUTO_BUILDER = true
nbde/build/proxy: docker/buildx/install-qemu ## Build and push multi-arch Tang Proxy image
	@##~ REGISTRY=URL                  - target docker registry (default: $(REGISTRY))
	@##~ PLATFORMS=LIST                - target platforms (default: $(PLATFORMS))
	@##~ NGINX_BASE_IMAGE=IMAGE        - base nginx image (default: $(NGINX_BASE_IMAGE))
	@##~ NGINX_VERSION=VERSION         - base image nginx version (default: $(NGINX_VERSION))
	@##~ NGINX_ALPINE_VERSION=VERSION  - base alpine image nginx version (default: $(NGINX_ALPINE_VERSION))
	@${INCLUDE_NBDE_VERSION} \
	target_tag=""; \
	tag_suffix="proxy-nginx-$(NGINX_VERSION)-$(NGINX_ALPINE_VERSION)"; \
	if ! target_tag="$$(nbde_image_tag "$$tag_suffix")"; then \
		exit_with_err "Cannot get proxy target image tag"; \
	fi; \
	declare -A build_args=(); \
	build_args["NGINX_IMAGE"]="$(NGINX_BASE_IMAGE)"; \
	res_tag=""; \
	if ! RES_TAG_DEST_VAR="res_tag" docker_build_and_push docker_build \
		"$$target_tag" \
		"build_args" \
		"" \
		"$(_NBDE_ROOT_DIR_SLASH)/proxy/Dockerfile" \
		"$(_NBDE_ROOT_DIR_SLASH)/proxy" > /dev/null; then \
		exit_with_err "Failed to build and push $$target_tag"; \
	fi; \
	echo_info "Successfully pushed Tang Proxy image: '$$res_tag'"



nbde/build/all: nbde/build/tang nbde/build/proxy nbde/build/clevis-repo/debian-based ## Build and push all multi-arch images

##@ NBDE. Docker Compose

nbde/run: export COMPOSE_FILE = $(COMPOSE_FILE_PATH)
nbde/run: export COMPOSE_ENV = $(COMPOSE_ENV_PATH)
nbde/run: export COMPOSE_ENV_EXAMPLE = $(COMPOSE_ENV_EXAMPLE_PATH)
nbde/run: export COMPOSE_RUN_TARGET = nbde
nbde/run: docker/compose/run ## Start Tang and Proxy via docker compose

nbde/stop: export COMPOSE_FILE = $(COMPOSE_FILE_PATH)
nbde/stop: export COMPOSE_ENV = $(COMPOSE_ENV_PATH)
nbde/stop: docker/compose/stop ## Stop Tang and Proxy docker compose

nbde/logs: export COMPOSE_FILE = $(COMPOSE_FILE_PATH)
nbde/logs: export COMPOSE_ENV = $(COMPOSE_ENV_PATH)
nbde/logs: docker/compose/logs ## Show logs for Tang and Proxy docker compose

.PHONY: nbde/build/clevis-repo/debian-based nbde/build/tang nbde/build/proxy nbde/build/all nbde/run nbde/stop nbde/logs

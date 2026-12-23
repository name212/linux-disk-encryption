#!/usr/bin/env python3
import difflib
from pathlib import Path


def patch_file(path_str: str, transform_fn) -> None:
    path = Path(path_str)
    original = path.read_text(encoding="utf-8")
    updated = transform_fn(original)
    assert original != updated, f"No changes applied to {path_str}"
    diff = "".join(
        difflib.unified_diff(
            original.splitlines(keepends=True),
            updated.splitlines(keepends=True),
            fromfile=f"a/{path_str}",
            tofile=f"b/{path_str}",
        )
    )
    print(diff)
    path.write_text(updated, encoding="utf-8")


def patch_build_mk(text: str) -> str:
    # 1. Исправляем валидацию VERSION
    old_ver = (
        '\tlocal re="^v?[0-9](.[0-9]+)?(.[0-9]+)?$$"; \\\n'
        '\tif ! [[ "$$version" =~ $$re ]]; then \\\n'
        '\t\techo_error "version \'$$version\' is not valid. Should be re \'$$re\'"; \\\n'
        '\tfi; \\'
    )
    new_ver = (
        '\tlocal re="^v?[0-9]+(\\.[0-9]+)?(\\.[0-9]+)?$$"; \\\n'
        '\tif ! [[ "$$version" =~ $$re ]]; then \\\n'
        '\t\techo_error "version \'$$version\' is not valid. Should match \'$$re\'"; \\\n'
        '\t\treturn 1; \\\n'
        '\tfi; \\'
    )
    assert old_ver in text
    text = text.replace(old_ver, new_ver, 1)

    # 2. Убираем дубликат export DOCKER_IMAGE_BUILD_AUTO_BUILDER
    dup_auto = (
        "nbde/build/clevis-repo/debian-based: export DOCKER_IMAGE_BUILD_AUTO_BUILDER = true\n"
        "nbde/build/clevis-repo/debian-based: export DOCKER_IMAGE_BUILD_AUTO_BUILDER = true\n"
    )
    assert dup_auto in text
    text = text.replace(
        dup_auto,
        "nbde/build/clevis-repo/debian-based: export DOCKER_IMAGE_BUILD_AUTO_BUILDER = true\n",
        1,
    )

    # 3. Исправляем неэкранированные $ в цикле вывода got_tags
    old_loop = (
        '\tfor os_t in "${!got_tags[@]}"; do \\\n'
        '\t\techo_info "  $$os_t -> ${got_tags[$$os_t]}"; \\\n'
        '\tdone'
    )
    new_loop = (
        '\tfor os_t in "$${!got_tags[@]}"; do \\\n'
        '\t\techo_info "  $$os_t -> $${got_tags[$$os_t]}"; \\\n'
        '\tdone'
    )
    assert old_loop in text
    text = text.replace(old_loop, new_loop, 1)

    # 4. Добавляем TANG_VERSION в тег образа tang для консистентности с .env.example
    old_tang_tag = '\tif ! target_tag="$$(nbde_image_tag "tang")"; then \\'
    new_tang_tag = '\tif ! target_tag="$$(nbde_image_tag "tang-$(TANG_VERSION)")"; then \\'
    assert old_tang_tag in text
    text = text.replace(old_tang_tag, new_tang_tag, 1)

    # 5. Инициализируем target_tag в nbde/build/proxy
    old_proxy_tag = '\ttag_suffix="proxy-nginx-$(NGINX_VERSION)-$(NGINX_ALPINE_VERSION)"; \\'
    new_proxy_tag = (
        '\ttarget_tag=""; \\\n'
        '\ttag_suffix="proxy-nginx-$(NGINX_VERSION)-$(NGINX_ALPINE_VERSION)"; \\'
    )
    assert old_proxy_tag in text
    text = text.replace(old_proxy_tag, new_proxy_tag, 1)

    # 6. Исправляем nbde/build/all, .PHONY и добавляем compose-таргеты
    old_tail = (
        "nbde/build/all: build/tang build/proxy nbde/build/clevis-repo/debian-based ## Build and push all multi-arch images\n"
        "\n"
        ".PHONY: nbde/build/clevis-repo/debian-based nbde/build/tang nbde/build/proxy"
    )
    new_tail = (
        "nbde/build/all: nbde/build/tang nbde/build/proxy nbde/build/clevis-repo/debian-based ## Build and push all multi-arch images\n"
        "\n"
        "##@ NBDE. Docker Compose\n"
        "\n"
        "nbde/run: export COMPOSE_FILE = $(COMPOSE_FILE_PATH)\n"
        "nbde/run: export COMPOSE_ENV = $(COMPOSE_ENV_PATH)\n"
        "nbde/run: export COMPOSE_ENV_EXAMPLE = $(COMPOSE_ENV_EXAMPLE_PATH)\n"
        "nbde/run: export COMPOSE_RUN_TARGET = nbde\n"
        "nbde/run: docker/compose/run ## Start Tang and Proxy via docker compose\n"
        "\n"
        "nbde/stop: export COMPOSE_FILE = $(COMPOSE_FILE_PATH)\n"
        "nbde/stop: export COMPOSE_ENV = $(COMPOSE_ENV_PATH)\n"
        "nbde/stop: docker/compose/stop ## Stop Tang and Proxy docker compose\n"
        "\n"
        "nbde/logs: export COMPOSE_FILE = $(COMPOSE_FILE_PATH)\n"
        "nbde/logs: export COMPOSE_ENV = $(COMPOSE_ENV_PATH)\n"
        "nbde/logs: docker/compose/logs ## Show logs for Tang and Proxy docker compose\n"
        "\n"
        ".PHONY: nbde/build/clevis-repo/debian-based nbde/build/tang nbde/build/proxy nbde/build/all nbde/run nbde/stop nbde/logs"
    )
    assert old_tail in text
    text = text.replace(old_tail, new_tail, 1)
    return text


def patch_compose(text: str) -> str:
    old_str = 'TANG_ALLOWED_IPS: "${TANG_ALLOWED_IPS:?TANG_ALLOWED_IP is required}"'
    new_str = 'TANG_ALLOWED_IPS: "${TANG_ALLOWED_IPS:?TANG_ALLOWED_IPS is required}"'
    assert old_str in text
    return text.replace(old_str, new_str, 1)


def patch_gitignore(text: str) -> str:
    if "tang-keys/" not in text:
        return text.rstrip() + "\ntang-keys/\n"
    return text


def patch_packages_dockerfile(text: str) -> str:
    old_install = (
        'apt-get update -o Dir::Etc::sourcelist="$LIST_FILE" -o Dir::Etc::sourceparts="-" -o APT::Get::List-Cleanup="0"\n'
        'apt-get install -y --no-install-recommends clevis clevis-luks clevis-systemd cryptsetup parted\n'
        '\n'
        'echo "Offline installation completed successfully."\n'
        'EOF'
    )
    new_install = (
        'apt-get update -o Dir::Etc::sourcelist="$LIST_FILE" -o Dir::Etc::sourceparts="-" -o APT::Get::List-Cleanup="0"\n'
        'EOF\n'
        '    printf \'apt-get install -y --no-install-recommends %s\\n\' "${TARGET_PACKAGES}" >> /offline-repo/install.sh && \\\n'
        '    cat << \'EOF\' >> /offline-repo/install.sh\n'
        '\n'
        'echo "Offline installation completed successfully."\n'
        'EOF'
    )
    assert old_install in text
    return text.replace(old_install, new_install, 1)


if __name__ == "__main__":
    patch_file("clevis-packages-dump/debian-based/Dockerfile", patch_packages_dockerfile)
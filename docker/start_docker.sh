#!/usr/bin/env bash
set -Eeuo pipefail

IMAGE="ml-playground:latest"
CONTAINER_NAME="ml-playground"
WORKSPACE="$(pwd -P)"
SHM_SIZE="8g"
GPU_REQUEST="all"
INTERACTIVE_ARGS=()
MOUNT_ARGS=()
COMMAND=()

usage() {
    cat <<'EOF'
Usage: ./start.sh [options] [-- command ...]

Options:
  -i, --image IMAGE       Docker image (default: ml-playground:latest)
  -n, --name NAME         Container name (default: ml-playground)
  -w, --workspace PATH   Workspace mounted at /projects (default: current dir)
  -m, --mount SRC:DST    Additional bind mount; may be repeated
      --no-gpu            Do not pass --gpus
      --shm-size SIZE     Shared memory size (default: 8g)
  -h, --help              Show this help

Examples:
  ./start.sh
  ./start.sh -w ~/work/my-project
  ./start.sh -m ~/datasets:/datasets -- python train.py
  ./start.sh --no-gpu -- nvim
EOF
}

while (($#)); do
    case "$1" in
        -i|--image) IMAGE="${2:?Missing image}"; shift 2 ;;
        -n|--name) CONTAINER_NAME="${2:?Missing name}"; shift 2 ;;
        -w|--workspace) WORKSPACE="${2:?Missing workspace}"; shift 2 ;;
        -m|--mount)
            spec="${2:?Missing mount SRC:DST}"
            if [[ "$spec" != *:* ]]; then
                echo "Invalid mount '$spec'; expected HOST_PATH:CONTAINER_PATH" >&2
                exit 2
            fi
            src="${spec%%:*}"
            dst="${spec#*:}"
            [[ "$dst" = /* ]] || { echo "Container mount target must be absolute: $dst" >&2; exit 2; }
            [[ -d "$src" || -f "$src" ]] || { echo "Mount source does not exist: $src" >&2; exit 2; }
            src="$(cd "$(dirname "$src")" && pwd -P)/$(basename "$src")"
            MOUNT_ARGS+=(--mount "type=bind,source=$src,target=$dst")
            shift 2
            ;;
        --no-gpu) GPU_REQUEST=""; shift ;;
        --shm-size) SHM_SIZE="${2:?Missing shared-memory size}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; COMMAND=("$@"); break ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

WORKSPACE="${WORKSPACE/#\~/$HOME}"
[[ -d "$WORKSPACE" ]] || { echo "Workspace does not exist: $WORKSPACE" >&2; exit 2; }
WORKSPACE="$(cd "$WORKSPACE" && pwd -P)"

USER_ID="$(id -u)"
GROUP_ID="$(id -g)"

# Keep container plugin downloads separate from the host's native Neovim
# plugin data. Tree-sitter parsers are compiled binaries and are OS-specific.
NVIM_DATA="$HOME/.local/share/nvim-docker"
NVIM_STATE="$HOME/.local/state/nvim-docker"
mkdir -p "$NVIM_DATA" "$NVIM_STATE"

# The image owns init.lua and profiles/docker.lua. We mount only the shared
# personal modules, so the Docker profile can never be masked by the host.
HOST_NVIM_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/nvim"
if [[ -d "$HOST_NVIM_CONFIG/lua/core" ]]; then
    MOUNT_ARGS+=(--mount "type=bind,source=$HOST_NVIM_CONFIG/lua/core,target=/etc/nvim/lua/core")
fi
if [[ -d "$HOST_NVIM_CONFIG/lua/plugins" ]]; then
    MOUNT_ARGS+=(--mount "type=bind,source=$HOST_NVIM_CONFIG/lua/plugins,target=/etc/nvim/lua/plugins")
fi
if [[ -d "$HOST_NVIM_CONFIG/lua/lsp" ]]; then
    MOUNT_ARGS+=(--mount "type=bind,source=$HOST_NVIM_CONFIG/lua/lsp,target=/etc/nvim/lua/lsp")
fi
# This data directory is used only by Neovim running in Linux containers.
MOUNT_ARGS+=(--mount "type=bind,source=$NVIM_DATA,target=/home/dev/.local/share")
MOUNT_ARGS+=(--mount "type=bind,source=$NVIM_STATE,target=/home/dev/.local/state")

if [[ -t 0 && -t 1 ]]; then
    INTERACTIVE_ARGS=(-it)
else
    INTERACTIVE_ARGS=(-i)
fi

DOCKER_ARGS=(
    run --rm
    "${INTERACTIVE_ARGS[@]}"
    --name "$CONTAINER_NAME"
    --shm-size "$SHM_SIZE"
    --user "$USER_ID:$GROUP_ID"
    --workdir /projects
    --env HOME=/projects
    --env XDG_CONFIG_HOME=/etc
    --env XDG_DATA_HOME=/home/dev/.local/share
    --env XDG_STATE_HOME=/projects/.local/state
    --env NVIM_PROFILE=docker
    --env TOKENIZERS_PARALLELISM=false
    --mount "type=bind,source=$WORKSPACE,target=/projects"
    "${MOUNT_ARGS[@]}"
)

if [[ -n "$GPU_REQUEST" ]]; then
    DOCKER_ARGS+=(--gpus "$GPU_REQUEST")
fi

DOCKER_ARGS+=("$IMAGE")

if ((${#COMMAND[@]})); then
    exec docker "${DOCKER_ARGS[@]}" "${COMMAND[@]}"
else
    exec docker "${DOCKER_ARGS[@]}" /bin/bash
fi

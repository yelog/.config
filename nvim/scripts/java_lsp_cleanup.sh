#!/bin/sh

grace_ms=$1
shift

signal_target() {
  signal=$1
  target=$2
  case "$target" in
    g:*) /bin/kill -s "$signal" -- "-${target#g:}" 2>/dev/null ;;
    p:*) /bin/kill -s "$signal" -- "${target#p:}" 2>/dev/null ;;
    *) return 1 ;;
  esac
}

any_alive() {
  for target in "$@"; do
    if signal_target 0 "$target"; then
      return 0
    fi
  done
  return 1
}

wait_dead() {
  limit_ms=$1
  shift
  remaining_ticks=$(((limit_ms + 249) / 250))
  while any_alive "$@"; do
    if [ "$remaining_ticks" -le 0 ]; then
      return 1
    fi
    sleep 0.25
    remaining_ticks=$((remaining_ticks - 1))
  done
  return 0
}

if [ "$#" -eq 0 ]; then
  exit 0
fi

if wait_dead "$grace_ms" "$@"; then
  exit 0
fi

for target in "$@"; do
  signal_target TERM "$target" || true
done

if wait_dead 750 "$@"; then
  exit 0
fi

for target in "$@"; do
  signal_target KILL "$target" || true
done

wait_dead 2000 "$@" || true
exit 0

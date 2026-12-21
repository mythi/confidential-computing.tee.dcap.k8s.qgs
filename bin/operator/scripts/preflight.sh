#!/usr/bin/env bash
# Copyright (c) 2026 Intel Corporation
# SPDX-License-Identifier: Apache-2.0
#
# Usage: preflight.sh <operator-image> <qgs-image> <bundle-image> <evidence-dir>
# PREFLIGHT_MODE=test (default) checks without submitting; publish submits results.
set -euo pipefail

release=$4
mode=${PREFLIGHT_MODE:-test}
operator_image=$1
qgs_image=$2
bundle_image=$3

die() { printf '%s\n' "$*" >&2; exit 1; }
# Resolve a tag to <repository>@<digest> for immutable checks and evidence.
digest_ref() {
    printf '%s@%s\n' "${1%:*}" "$(skopeo inspect --no-tags --format '{{.Digest}}' "docker://$1")"
}

operator=$(digest_ref "$operator_image")
qgs=$(digest_ref "$qgs_image")

case $mode in
    test) args=(--submit=false) ;;
    publish)
        : "${OPERATOR_COMPONENT_ID:?}" "${QGS_COMPONENT_ID:?}" "${PFLT_PYXIS_API_TOKEN:?}"
        bundle=$(digest_ref "$bundle_image")
        cmp -s <(head -n 4 "$release/test.txt") \
            <(printf 'result=passed\nbundle=%s\noperator=%s\nqgs=%s\n' "$bundle" "$operator" "$qgs") ||
            die "$release/test.txt does not record a passing test-staged-operator run for these digests."
        args=(--submit ${PREFLIGHT_PULL_AUTHFILE:+--docker-config="$PREFLIGHT_PULL_AUTHFILE"})
        ;;
    *) die 'Set PREFLIGHT_MODE to test or publish.' ;;
esac

check() {
    local report=$release/preflight/$mode/$1
    local result
    local -a results
    rm -rf -- "$report"
    mkdir -p "$report"
    PFLT_ARTIFACTS=$report PFLT_LOGFILE=$report/preflight.log preflight check container "$2" "${@:3}" "${args[@]}"
    mapfile -d '' results < <(find "$report" -type f -name results.json -print0)
    ((${#results[@]} > 0)) || die "Preflight did not produce results: $2"
    for result in "${results[@]}"; do
        jq -e '.passed == true' "$result" >/dev/null || die "Preflight did not pass: $2 ($result)"
    done
}

if [[ $mode == test ]]; then
    check operator "$operator"
    check qgs "$qgs"
else
    check operator "$operator_image" --certification-component-id="$OPERATOR_COMPONENT_ID"
    check qgs "$qgs_image" --certification-component-id="$QGS_COMPONENT_ID"
fi

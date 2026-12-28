# Source this first in every script here: everything of Transplant is then in a temporary folder (sandbox.py says more).
if [ -z "${TRANSPLANT_TEST:-}" ]; then
    transplant_test="$(mktemp -d "${TMPDIR:-/tmp}/transplant-tests-XXXXXX")"
    export TRANSPLANT_TEST=1 TRANSPLANT_ID=io.github.d0lb33.transplant.test TRANSPLANT_HOME="$transplant_test/home" \
        TRANSPLANT_SUPPORT="$transplant_test/support" TRANSPLANT_CONTAINERS="$transplant_test/containers" TRANSPLANT_SYNC="$transplant_test/sync" \
        TRANSPLANT_LOGS="$transplant_test/logs" TRANSPLANT_DEVICES="$transplant_test/support/devices.plist"
    unset DAISY_BUILD_CACHE
fi

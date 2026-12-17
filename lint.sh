#! /bin/sh
# Check the shell scripts and Python helpers of the test suite

cd "$(dirname "$0")" || exit 1

ret=0

git ls-files -z '*.sh' | xargs -0 shellcheck --severity=warning || ret=1
ruff check --quiet . || ret=1

exit "${ret}"

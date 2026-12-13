#!/usr/bin/env bash
# Run the edge_one_flutter_edge_ai tests against the newest published
# flutter_edge_ai in a scratch copy of the workspace. A failure means that the
# experimental SPI changed; review it before widening the package constraint.
set -euo pipefail

drift_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ $# -gt 0 ]]; then
	drift_copy="$1"
else
	# A directory this script made is removed on exit; a given one is kept.
	drift_copy="$(mktemp -d)"
	trap 'rm -rf "${drift_copy}"' EXIT
fi
drift_package='flutter_edge_ai'

if [[ -n ${FLUTTER_EDGE_AI_VERSION-} ]]; then
	drift_version="${FLUTTER_EDGE_AI_VERSION}"
else
	drift_version="$(curl --fail --silent --show-error --location \
		"https://pub.dev/api/packages/${drift_package}" |
		python3 -c 'import json, sys; print(json.load(sys.stdin)["latest"]["version"])')"
fi
if [[ ! ${drift_version} =~ ^[0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.+-]+)?$ ]]; then
	echo "Unexpected ${drift_package} version: ${drift_version}" >&2
	exit 1
fi

mkdir -p "${drift_copy}"
# -H follows a symlinked scratch directory, as tar -C does below.
drift_entry="$(find -H "${drift_copy}" -mindepth 1 -maxdepth 1 -print -quit)"
if [[ -n ${drift_entry} ]]; then
	echo "The scratch directory is not empty: ${drift_copy}" >&2
	exit 1
fi

# Copy the tracked files only, so that local build output does not leak in.
git -C "${drift_root}" ls-files -z | tar -C "${drift_root}" --null --files-from=- -cf - | tar -xf - -C "${drift_copy}"

if grep -q '^dependency_overrides:' "${drift_copy}/pubspec.yaml"; then
	echo 'The workspace pubspec.yaml already has dependency_overrides' >&2
	exit 1
fi
printf '\ndependency_overrides:\n  %s: %s\n' "${drift_package}" "${drift_version}" >>"${drift_copy}/pubspec.yaml"

cd "${drift_copy}"
flutter pub get
resolved="$(dart pub deps --json | python3 -c 'import json, sys; print(next(p["version"] for p in json.load(sys.stdin)["packages"] if p["name"] == sys.argv[1]))' "${drift_package}")"
if [[ ${resolved} != "${drift_version}" ]]; then
	echo "Resolved ${drift_package} ${resolved}, expected ${drift_version}" >&2
	exit 1
fi
echo "Testing edge_one_flutter_edge_ai with ${drift_package} ${resolved}"
if [[ -n ${GITHUB_STEP_SUMMARY-} ]]; then
	echo "Resolved ${drift_package} ${resolved} for the edge_one_flutter_edge_ai tests." >>"${GITHUB_STEP_SUMMARY}"
fi

cd packages/edge_one_flutter_edge_ai
flutter test

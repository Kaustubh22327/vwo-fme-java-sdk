#!/usr/bin/env bash
# Copyright 2024-2026 Wingify Software Pvt. Ltd.
#
# Publish both brand artifacts to Maven Central, then tag.
# Skips if the tag already exists (safe for docs-only merges).
#
# Usage (CI — called by GitHub Actions):
#   ./scripts/release.sh
#
# Usage (local dry-run, no deploy, no tag push):
#   DRY_RUN=1 ./scripts/release.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

POM_BACKUP="${ROOT}/pom.xml.release.bak"
CONSTANTS_FILE="src/main/java/com/wingify/constants/Constants.java"
DRY_RUN="${DRY_RUN:-0}"

restore_pom() {
  if [ -f "${POM_BACKUP}" ]; then
    mv -f "${POM_BACKUP}" "${ROOT}/pom.xml"
    echo "=== Restored pom.xml ==="
  fi
}
trap restore_pom EXIT

VERSION=$(mvn help:evaluate -Dexpression=project.version -q -DforceStdout)
TAG="v${VERSION}"

echo "=== Version: ${VERSION} / Tag: ${TAG} ==="

if [[ "${VERSION}" == *-SNAPSHOT ]]; then
  echo "ERROR: Refusing to release SNAPSHOT version ${VERSION}"
  exit 1
fi

CODE_VERSION=$(sed -n 's/.*SDK_VERSION = "\([^"]*\)".*/\1/p' "${CONSTANTS_FILE}")
if [ "${CODE_VERSION}" != "${VERSION}" ]; then
  echo "ERROR: Version mismatch: pom.xml=${VERSION} ${CONSTANTS_FILE}=${CODE_VERSION}"
  exit 1
fi

if git ls-remote --tags origin "${TAG}" | grep -q "refs/tags/${TAG}$"; then
  echo "Tag ${TAG} already exists on origin. Skipping release."
  exit 0
fi

apply_vwo_coordinates() {
  python3 - <<'PY'
from pathlib import Path

path = Path("pom.xml")
text = path.read_text()
replacements = [
    ("<groupId>com.wingify.sdk</groupId>", "<groupId>com.vwo.sdk</groupId>"),
    ("<artifactId>wingify-fme-java-sdk</artifactId>", "<artifactId>vwo-fme-java-sdk</artifactId>"),
    ("<name>Wingify FME Java SDK</name>", "<name>VWO FME Java SDK</name>"),
    (
        "<description>Wingify Feature Management and Experimentation SDK for Java</description>",
        "<description>VWO Feature Management and Experimentation SDK for Java</description>",
    ),
    ("wingify/wingify-fme-java-sdk", "wingify/vwo-fme-java-sdk"),
]
for old, new in replacements:
    if old not in text:
        raise SystemExit(f"ERROR: expected POM text not found: {old}")
    text = text.replace(old, new)
path.write_text(text)
PY

  grep -q "<groupId>com.vwo.sdk</groupId>" pom.xml \
    && grep -q "<artifactId>vwo-fme-java-sdk</artifactId>" pom.xml \
    || {
      echo "ERROR: Failed to apply VWO Maven coordinates"
      exit 1
    }
}

deploy_brand() {
  local brand="$1"
  echo "=== Deploying ${brand} to Maven Central ==="

  if [ "${brand}" = "vwo" ]; then
    cp pom.xml "${POM_BACKUP}"
    apply_vwo_coordinates
  fi

  if [ "${DRY_RUN}" = "1" ]; then
    echo "=== DRY_RUN: skipping mvn deploy for ${brand} ==="
    echo "Would run: mvn clean deploy -P release -DskipTests"
    mvn help:evaluate -Dexpression=project.groupId -q -DforceStdout
    mvn help:evaluate -Dexpression=project.artifactId -q -DforceStdout
  else
    mvn clean deploy -P release -DskipTests
  fi

  if [ "${brand}" = "vwo" ]; then
    restore_pom
    trap restore_pom EXIT
  fi
}

# Wingify first, then VWO. Tag only after both succeed.
# If VWO deploy fails, Wingify may already be on Central — retry VWO only; do not bump version.
deploy_brand "wingify"
deploy_brand "vwo"

if [ "${DRY_RUN}" = "1" ]; then
  echo "=== DRY_RUN: skipping tag push ==="
else
  if [ -n "${CI:-}" ]; then
    git config user.name "github-actions[bot]"
    git config user.email "github-actions[bot]@users.noreply.github.com"
  fi

  if git tag -l "${TAG}" | grep -q "${TAG}"; then
    echo "Removing stale local tag ${TAG}"
    git tag -d "${TAG}"
  fi

  git tag -a "${TAG}" -m "Release ${VERSION}"
  git push origin "${TAG}"
  echo "=== Pushed tag ${TAG} ==="
fi

echo "=== Release ${VERSION} done ==="

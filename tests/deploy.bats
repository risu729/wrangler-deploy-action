#!/usr/bin/env bats

setup() {
	repo_root="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
	readonly repo_root

	# Clock wrappers are executable runtime fixtures, not Action entrypoints.
	local clock_bin="${BATS_TEST_TMPDIR}/clock-bin"
	mkdir -p "${clock_bin}"
	cat >"${clock_bin}/date" <<'CLOCK_DATE'
#!/usr/bin/env bash
set -euo pipefail
if [[ ${1:-} == +%s%3N && ${FAKE_DATE_UNSUPPORTED:-} == true ]]; then
	exit 1
elif [[ ${1:-} == +%s%3N && -n ${FAKE_CLOCK:-} ]]; then
	cat "${FAKE_CLOCK}"
else
	exec /usr/bin/date "$@"
fi
CLOCK_DATE
	cat >"${clock_bin}/sleep" <<'CLOCK_SLEEP'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n ${FAKE_CLOCK:-} ]]; then
	ms="$(jq -n --arg seconds "$1" '$seconds | tonumber * 1000 | floor')"
	printf '%s' "$(($(cat "${FAKE_CLOCK}") + ms))" >"${FAKE_CLOCK}"
else
	exec /usr/bin/sleep "$@"
fi
CLOCK_SLEEP
	chmod +x "${clock_bin}/date" "${clock_bin}/sleep"
	export PATH="${clock_bin}:${repo_root}/tests/fake-bin:${PATH}"
	export GITHUB_WORKSPACE="${BATS_TEST_TMPDIR}/workspace"
	export RUNNER_TEMP="${BATS_TEST_TMPDIR}/runner"
	export GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/action.output"
	export GITHUB_STEP_SUMMARY="${BATS_TEST_TMPDIR}/action.summary"
	export FAKE_MISE_LOG="${BATS_TEST_TMPDIR}/mise.log"
	export FAKE_CURL_LOG="${BATS_TEST_TMPDIR}/curl.log"
	export FAKE_CURL_STATE="${BATS_TEST_TMPDIR}/curl.state"
	export FAKE_DEPLOYMENT_STATE="${BATS_TEST_TMPDIR}/deployment.state"
	export FAKE_CLOCK="${BATS_TEST_TMPDIR}/clock"
	printf '0' >"${FAKE_CLOCK}"
	export INPUT_PRODUCTION_STRATEGY=versions
	export INPUT_PREVIEW_NAME=pr-42
	export FAKE_CF_LOG="${BATS_TEST_TMPDIR}/cf.log"
	export FAKE_CF_SECRETS_LOG="${BATS_TEST_TMPDIR}/cf-secrets.json"

	mkdir -p "${GITHUB_WORKSPACE}/worker" "${RUNNER_TEMP}"
	mkdir -p "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1"
	printf '%s\n' '{}' >"${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/config.json"
	mkdir -p "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/default"
	printf '%s\n' '{"name":"worker"}' >"${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/default/worker.config.json"
	: >"${GITHUB_OUTPUT}"
	: >"${GITHUB_STEP_SUMMARY}"
	: >"${FAKE_MISE_LOG}"
	: >"${FAKE_CF_LOG}"
	: >"${FAKE_CF_SECRETS_LOG}"
}

@test "action prefers a package-local cf over mise" {
	mkdir -p "${GITHUB_WORKSPACE}/node_modules/.bin"
	printf '%s\n' '{"devDependencies":{"cf":"1.0.0-beta.12"}}' \
		>"${GITHUB_WORKSPACE}/worker/package.json"
	ln -s "${repo_root}/tests/fake-bin/cf" \
		"${GITHUB_WORKSPACE}/node_modules/.bin/cf"

	run run_action dry-run
	[ "${status}" -eq 0 ]
	[[ ${output} == *"Using cf test-version via project node_modules."* ]]
	[ ! -s "${FAKE_MISE_LOG}" ]
	assert_file_contains "${FAKE_CF_LOG}" \
		"${GITHUB_WORKSPACE}/worker :: workers versions create --prebuilt --mode production --worker worker --dry-run"
}

@test "mise fallback disables automatic installation from the caller config" {
	export MISE_EXEC_AUTO_INSTALL=true

	run run_action dry-run
	[ "${status}" -eq 0 ]
	[[ ${output} == *"Using cf test-version via mise."* ]]
	assert_file_contains "${GITHUB_OUTPUT}" "effective-mode=dry-run"
}

@test "action ignores an undeclared node_modules cf" {
	mkdir -p "${GITHUB_WORKSPACE}/node_modules/.bin"
	ln -s "${repo_root}/tests/fake-bin/cf" \
		"${GITHUB_WORKSPACE}/node_modules/.bin/cf"

	run run_action dry-run
	[ "${status}" -eq 0 ]
	[[ ${output} == *"Using cf test-version via mise."* ]]
	assert_file_contains "${FAKE_MISE_LOG}" \
		"${GITHUB_WORKSPACE}/worker :: which cf"
}

@test "action runs a declared cf through Yarn Plug'n'Play" {
	printf '%s\n' '{"devDependencies":{"cf":"1.0.0-beta.12"}}' \
		>"${GITHUB_WORKSPACE}/worker/package.json"
	touch "${GITHUB_WORKSPACE}/.pnp.cjs"
	ln -s "${repo_root}/tests/fake-bin/yarn" "${BATS_TEST_TMPDIR}/yarn"
	export PATH="${BATS_TEST_TMPDIR}:${PATH}"

	run run_action dry-run
	[ "${status}" -eq 0 ]
	[[ ${output} == *"Using cf test-version via project Yarn Plug'n'Play."* ]]
	[ ! -s "${FAKE_MISE_LOG}" ]
	assert_file_contains "${FAKE_CF_LOG}" \
		"${GITHUB_WORKSPACE}/worker :: workers versions create --prebuilt --mode production --worker worker --dry-run"
}

@test "action diagnoses a missing jq before resolving cf" {
	local minimal_path="${BATS_TEST_TMPDIR}/minimal-bin"
	mkdir -p "${minimal_path}"
	ln -s /usr/bin/env "${minimal_path}/env"
	ln -s /usr/bin/bash "${minimal_path}/bash"
	ln -s /usr/bin/dirname "${minimal_path}/dirname"

	run env PATH="${minimal_path}" \
		GITHUB_WORKSPACE="${GITHUB_WORKSPACE}" \
		INPUT_WORKING_DIRECTORY=worker \
		"${repo_root}/src/check-cf.sh"
	[ "${status}" -ne 0 ]
	[[ ${output} == *"jq is required"* ]]
}

@test "action rejects an absolute working directory" {
	export INPUT_WORKING_DIRECTORY="${GITHUB_WORKSPACE}/worker"

	run run_action dry-run
	[ "${status}" -ne 0 ]
	[[ ${output} == *"working-directory must be relative to GITHUB_WORKSPACE"* ]]
}

@test "action rejects a working-directory symlink outside the workspace" {
	local outside_directory="${BATS_TEST_TMPDIR}/outside"
	mkdir -p "${outside_directory}"
	ln -s "${outside_directory}" "${GITHUB_WORKSPACE}/outside"
	export INPUT_WORKING_DIRECTORY=outside

	run run_action dry-run
	[ "${status}" -ne 0 ]
	[[ ${output} == *"working-directory must stay within GITHUB_WORKSPACE"* ]]
}

assert_file_contains() {
	local path="$1"
	local expected="$2"

	if ! grep -Fq -- "${expected}" "${path}"; then
		echo "Expected ${path} to contain: ${expected}" >&2
		echo "Actual contents:" >&2
		sed -n '1,240p' "${path}" >&2
		return 1
	fi
}

assert_file_not_contains() {
	local path="$1"
	local unexpected="$2"

	if grep -Fq -- "${unexpected}" "${path}"; then
		echo "Expected ${path} not to contain: ${unexpected}" >&2
		echo "Actual contents:" >&2
		sed -n '1,240p' "${path}" >&2
		return 1
	fi
}

run_action() {
	local mode="$1"
	local account_id="${2:-}"
	local api_token="${3:-}"

	export INPUT_MODE="${mode}"
	export INPUT_WORKING_DIRECTORY="${INPUT_WORKING_DIRECTORY:-worker}"
	export INPUT_WORKER=worker
	export INPUT_BUILD_MODE="${INPUT_BUILD_MODE:-production}"
	export INPUT_PREVIEW_ALIAS=pr-42
	export INPUT_CLOUDFLARE_ACCOUNT_ID="${account_id}"
	export INPUT_CLOUDFLARE_API_TOKEN="${api_token}"
	export INPUT_SECRETS_JSON="${INPUT_SECRETS_JSON:-}"

	if [[ ${mode} != delete-preview ]]; then
		"${repo_root}/src/check-cf.sh" || return "$?"
	fi
	"${repo_root}/src/deploy.sh"
}

@test "preview mode falls back to a dry run without credentials" {
	run run_action preview-or-dry-run
	[ "${status}" -eq 0 ]
	assert_file_contains "${GITHUB_OUTPUT}" "effective-mode=dry-run"
	assert_file_contains "${GITHUB_STEP_SUMMARY}" "Cloudflare Workers: dry-run"
	assert_file_contains "${FAKE_MISE_LOG}" \
		"${GITHUB_WORKSPACE}/worker :: which cf"
	[[ ${output} == *"Using cf test-version"* ]]
}

@test "action rejects a missing cf before deployment" {
	export FAKE_CF_MISSING=1
	run run_action dry-run
	[ "${status}" -ne 0 ]
	[[ ${output} == *"cf is required"* ]]
	! grep -Fq -- "cf deploy" "${FAKE_MISE_LOG}"
}

@test "preview mode reports cf preview URLs" {
	run run_action preview-or-dry-run account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${GITHUB_OUTPUT}" "effective-mode=preview"
	assert_file_contains "${GITHUB_OUTPUT}" \
		"preview-alias-url=https://pr-42-worker.example.workers.dev"
	assert_file_contains "${GITHUB_STEP_SUMMARY}" 'Alias preview: <https://pr-42-worker.example.workers.dev>'
}

@test "production publishes the uploaded version at 100 percent and reads it back" {
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${GITHUB_OUTPUT}" 'version-id=11111111-1111-4111-8111-111111111111'
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
	assert_file_contains "${FAKE_CF_LOG}" 'workers deployments create --worker worker --strategy percentage --versions [{"version_id":"11111111-1111-4111-8111-111111111111","percentage":100}]'
	assert_file_contains "${FAKE_CURL_LOG}" 'GET https://api.cloudflare.com/client/v4/accounts/account/workers/scripts/worker/deployments/22222222-2222-4222-8222-222222222222'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
	assert_file_contains "${GITHUB_STEP_SUMMARY}" 'verified at 100%'
}

@test "trigger synchronization requires explicit production opt-in" {
	export INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'workers triggers deploy --prebuilt --mode production --worker worker'
	assert_file_contains "${GITHUB_OUTPUT}" 'triggers-deployed=true'
}

@test "trigger synchronization cannot be requested for previews" {
	export INPUT_DEPLOY_TRIGGERS=true
	run run_action preview-or-dry-run account token
	[ "${status}" -ne 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
}

@test "invalid trigger boolean is rejected" {
	export INPUT_DEPLOY_TRIGGERS=yes
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'deploy-triggers must be true or false'* ]]
}

@test "preview uploads never deploy traffic or triggers" {
	run run_action preview-or-dry-run account token
	[ "${status}" -eq 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
	assert_file_contains "${FAKE_CF_LOG}" '--preview-alias pr-42'
}

@test "build mode is forwarded without rebuilding" {
	export INPUT_BUILD_MODE=staging
	run run_action dry-run
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" '--prebuilt --mode staging --worker worker --dry-run'
}

@test "missing prebuilt output fails before upload" {
	rm "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/config.json"
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'Cloudflare Build Output is missing'* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
}

@test "Build Output v0 alone points to the v4 migration" {
	mv "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1" "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v0"
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'Found Build Output v0'* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
}

@test "production requires both explicit credentials" {
	run run_action production
	[ "${status}" -ne 0 ]
	[[ ${output} == *'required for production deployment'* ]]
}

@test "partial preview credentials fail instead of falling back" {
	run run_action preview-or-dry-run account
	[ "${status}" -ne 0 ]
	[[ ${output} == *'must be supplied together'* ]]
}

@test "secrets are private temporary files and preserve special characters" {
	local expected=$'quote" backslash\\ newline\nend'
	export INPUT_SECRETS_JSON
	INPUT_SECRETS_JSON="$(jq -nc --arg token "${expected}" '{TOKEN:$token}')"
	run run_action production account token
	[ "${status}" -eq 0 ]
	[ "$(jq -r '.TOKEN' "${FAKE_CF_SECRETS_LOG}")" = "${expected}" ]
	[ "$(cat "${FAKE_CF_SECRETS_LOG}.mode")" = 600 ]
	local secrets_file
	secrets_file="$(sed -n 's/.* --secrets-file \([^ ]*\).*/\1/p' "${FAKE_CF_LOG}")"
	[ ! -e "${secrets_file}" ]
	[[ ${output} != *"${expected}"* ]]
}

@test "failed uploads clean up secrets and never deploy" {
	export INPUT_SECRETS_JSON='{"TOKEN":"test"}' FAKE_CF_FAILURE=upload
	run run_action production account token
	[ "${status}" -ne 0 ]
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments'
}

@test "production without secrets omits the secrets file" {
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" '--secrets-file'
}

@test "secrets cannot be sent with previews or dry runs" {
	export INPUT_SECRETS_JSON='{"TOKEN":"test"}'
	run run_action dry-run
	[ "${status}" -ne 0 ]
	[[ ${output} == *'secrets-json is only supported in production mode'* ]]
}

@test "malformed or non-string secrets fail without printing values" {
	for value in '{"TOKEN":"sensitive-example"' '{"TOKEN":1}' '[]'; do
		export INPUT_SECRETS_JSON="${value}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		[[ ${output} == *'secrets-json must be a JSON object with string values'* ]]
		[[ ${output} != *sensitive-example* ]]
	done
}

@test "missing duplicate wrong-Worker or invalid version output cannot deploy" {
	for scenario in missing duplicate wrong-worker bad-id; do
		export FAKE_CF_OUTPUT="${scenario}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments'
	done
}

@test "preview requires both URLs" {
	export FAKE_CF_OUTPUT=missing-url
	run run_action preview-or-dry-run account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'did not include both preview URLs'* ]]
}

@test "deployment failure prevents triggers and success outputs" {
	export FAKE_CF_FAILURE=deploy INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -ne 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "readback mismatch fails the action" {
	export FAKE_CF_OUTPUT=wrong-percentage
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'Deployment readback did not match'* ]]
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "readback and trigger API failures are not reported as success" {
	for scenario in get triggers; do
		export FAKE_CF_FAILURE="${scenario}" INPUT_DEPLOY_TRIGGERS=true
		run run_action production account token
		[ "${status}" -ne 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
}

@test "Workers Preview lets cf build and verifies the resource and latest deployment" {
	rm "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/config.json"
	run run_action worker-preview account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'previews deploy --preview-name pr-42 --mode production --worker worker'
	assert_file_not_contains "${FAKE_CF_LOG}" '--prebuilt'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments'
	assert_file_contains "${GITHUB_OUTPUT}" 'preview-id=preview-123'
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=deployment-456'
	assert_file_contains "${FAKE_CURL_LOG}" '/workers/workers/worker/previews/preview-123/deployments/latest'
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
}

@test "Workers Preview requires explicit credentials and a safe name" {
	run run_action worker-preview
	[ "${status}" -ne 0 ]
	for name in '' '../other' 'bad name' 'UPPER' '-leading'; do
		export INPUT_PREVIEW_NAME="${name}"
		run run_action worker-preview account token
		[ "${status}" -ne 0 ]
	done
	assert_file_not_contains "${FAKE_CF_LOG}" 'previews deploy'
}

@test "Workers Preview rejects missing duplicate wrong-name and unsafe URL metadata" {
	for scenario in missing duplicate wrong-name bad-url; do
		export FAKE_CF_OUTPUT="${scenario}"
		run run_action worker-preview account token
		[ "${status}" -ne 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
	[ ! -e "${FAKE_CURL_LOG}" ]
}

@test "Workers Preview upload failure cannot fall back to dry run" {
	export FAKE_CF_FAILURE=upload
	run run_action worker-preview account token
	[ "${status}" -ne 0 ]
	[ ! -s "${GITHUB_OUTPUT}" ]
	assert_file_not_contains "${FAKE_CF_LOG}" '--dry-run'
}

@test "Workers Preview waits for the Previews API to show the upload" {
	for scenario in lagging-preview lagging-deployment; do
		export FAKE_PREVIEW_API="${scenario}"
		rm -f "${FAKE_CURL_STATE}.reads" "${FAKE_CURL_LOG}"
		: >"${GITHUB_OUTPUT}"
		run run_action worker-preview account token
		[ "${status}" -eq 0 ]
		assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=deployment-456'
		[ "$(wc -l <"${FAKE_CURL_LOG}")" -eq 4 ]
	done
}

@test "Workers Preview mismatched resource or deployment fails verification" {
	for scenario in wrong-name wrong-id wrong-deployment wrong-url; do
		export FAKE_PREVIEW_API="${scenario}"
		run run_action worker-preview account token
		[ "${status}" -ne 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
		if [[ ${scenario} == wrong-deployment ]]; then
			[[ ${output} == *'Latest Preview deployment did not match the upload.'* ]]
		else
			[[ ${output} == *'Preview readback did not match the upload.'* ]]
		fi
	done
}

@test "Workers Preview without GNU date fails before the upload" {
	export FAKE_DATE_UNSUPPORTED=true
	run run_action worker-preview account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'GNU date is required for Workers Preview verification.'* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'previews deploy'
}

@test "Workers Preview that never appears fails once the readback budget is spent" {
	export FAKE_PREVIEW_API=missing
	run run_action worker-preview account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'Uploaded Preview was not found.'* ]]
	[ "$(cat "${FAKE_CLOCK}")" -ge 30000 ]
}

@test "cleanup resolves an exact name deletes by ID and verifies absence without cf or a build" {
	rm "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/config.json"
	export FAKE_CF_MISSING=1
	run run_action delete-preview account token
	[ "${status}" -eq 0 ]
	[ ! -s "${FAKE_CF_LOG}" ]
	assert_file_contains "${FAKE_CURL_LOG}" 'DELETE https://api.cloudflare.com/client/v4/accounts/account/workers/workers/worker/previews/preview-123'
	assert_file_contains "${GITHUB_OUTPUT}" 'effective-mode=delete-preview'
	assert_file_contains "${GITHUB_STEP_SUMMARY}" 'Verified that the Preview is absent.'
}

@test "cleanup is idempotent only for a missing Preview" {
	export FAKE_PREVIEW_API=missing
	run run_action delete-preview account token
	[ "${status}" -eq 0 ]
	assert_file_not_contains "${FAKE_CURL_LOG}" DELETE
}

@test "cleanup never deletes a mismatched resource" {
	export FAKE_PREVIEW_API=wrong-name
	run run_action delete-preview account token
	[ "${status}" -ne 0 ]
	assert_file_not_contains "${FAKE_CURL_LOG}" DELETE
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "authentication network and missing Worker errors fail without exposing the token" {
	for scenario in forbidden network missing-worker malformed; do
		export FAKE_PREVIEW_API="${scenario}"
		run run_action delete-preview account sensitive-example-token
		[ "${status}" -ne 0 ]
		[[ ${output} != *sensitive-example-token* ]]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
	assert_file_not_contains "${FAKE_CURL_LOG}" DELETE
}

@test "failed deletion and a remaining Preview are not reported as success" {
	for scenario in delete-failure still-present readback-failure; do
		export FAKE_PREVIEW_API="${scenario}"
		rm -f "${FAKE_CURL_STATE}"
		run run_action delete-preview account token
		[ "${status}" -ne 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
}

@test "full production deployment verifies the returned version without another activation" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'deploy --prebuilt --mode production --worker worker'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers '
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}.current")" -eq 2 ]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}")" -eq 1 ]
	assert_file_contains "${FAKE_CURL_LOG}" 'GET https://api.cloudflare.com/client/v4/accounts/account/workers/scripts/worker/deployments/22222222-2222-4222-8222-222222222222'
	assert_file_not_contains "${FAKE_CURL_LOG}" 'script-settings'
	[ ! -e "${FAKE_DEPLOYMENT_STATE}.settings" ]
	assert_file_contains "${GITHUB_OUTPUT}" 'version-id=11111111-1111-4111-8111-111111111111'
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
	assert_file_contains "${GITHUB_OUTPUT}" 'triggers-deployed=true'
	assert_file_contains "${GITHUB_STEP_SUMMARY}" 'Observability is not declared in the Build Output, so its settings were not read back.'
	assert_file_contains "${GITHUB_STEP_SUMMARY}" 'Container rollout completion requires caller verification.'
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
}

@test "full deployment waits for a lagging current list within the readback budget" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true FAKE_CURRENT_DEPLOYMENT=lagging
	run run_action production account token
	[ "${status}" -eq 0 ]
	[[ ${output} == *'Current deployment list showed the deployed version after 3 read(s).'* ]]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}.current")" -eq 4 ]
	[ "$(cat "${FAKE_CLOCK}")" -eq 2000 ]
	[ "$(grep -c ' :: deploy --prebuilt' "${FAKE_CF_LOG}")" -eq 1 ]
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
}

@test "full deployment proves the exact ID within the budget left after the list" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	export FAKE_CURRENT_DEPLOYMENT=lagging FAKE_DEPLOYMENT_API=missing
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *deployment_readback_pending* ]]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}")" -eq 28 ]
	[ "$(cat "${FAKE_CLOCK}")" -eq 30000 ]
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "an inherited readback deadline does not skip readback setup" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true deployment_readback_deadline=1
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
}

@test "full deployment requires API readback tools before publication" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true FAKE_DATE_UNSUPPORTED=true
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'production-strategy deploy requires curl and GNU date'* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'deploy --prebuilt'
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "full deployment requires explicit trigger consent before mutation" {
	export INPUT_PRODUCTION_STRATEGY=deploy
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'requires deploy-triggers true'* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'deploy --prebuilt'
}

@test "full deployment dry run follows the selected path without trigger consent or credentials" {
	export INPUT_PRODUCTION_STRATEGY=deploy
	run run_action dry-run
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'deploy --prebuilt --mode production --worker worker --dry-run'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments'
	assert_file_contains "${GITHUB_OUTPUT}" 'triggers-deployed=false'
}

@test "production strategy rejects unknown values and nonproduction uploads" {
	for mode in worker-preview delete-preview preview-or-dry-run; do
		export INPUT_PRODUCTION_STRATEGY=deploy
		run run_action "${mode}" account token
		[ "${status}" -ne 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
	export INPUT_PRODUCTION_STRATEGY=unknown
	run run_action dry-run
	[ "${status}" -ne 0 ]
	[[ ${output} == *'production-strategy must be versions or deploy'* ]]
}

@test "full deployment refuses untrusted or ambiguous returned version metadata" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	for scenario in missing duplicate wrong-worker bad-id; do
		export FAKE_CF_OUTPUT="${scenario}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments'
	done
}

@test "full deployment rejects a different active version or an empty list at the deadline" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	for scenario in previous wrong-version wrong-percentage empty; do
		export FAKE_CURRENT_DEPLOYMENT="${scenario}"
		rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
		printf '0' >"${FAKE_CLOCK}"
		: >"${GITHUB_OUTPUT}"
		: >"${FAKE_CF_LOG}"
		run run_action production account sensitive-example-token
		[ "${status}" -ne 0 ]
		[[ ${output} == *deployment_readback_current_mismatch* ]]
		[[ ${output} == *'expected a deployment serving 11111111-1111-4111-8111-111111111111 at 100%'* ]]
		[ "$(cat "${FAKE_CLOCK}")" -eq 30000 ]
		[ ! -e "${FAKE_DEPLOYMENT_STATE}" ]
		[ "$(grep -c ' :: deploy --prebuilt' "${FAKE_CF_LOG}")" -eq 1 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
		[[ ${output} != *sensitive-example-token* && ${output} != *sensitive-provider-message* && ${output} != *sensitive-author* ]]
	done
}

@test "full deployment partial failures never produce success outputs" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	for scenario in upload containers triggers; do
		export FAKE_CF_FAILURE="${scenario}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
	unset FAKE_CF_FAILURE
	for scenario in bad-id bad-versions bad-version-id malformed forbidden network; do
		export FAKE_CURRENT_DEPLOYMENT="${scenario}"
		rm -f "${FAKE_DEPLOYMENT_STATE}.current"
		printf '0' >"${FAKE_CLOCK}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		case "${scenario}" in
		network) [[ ${output} == *deployment_readback_request_failed* ]] ;;
		*) [[ ${output} == *deployment_readback_current_failed* ]] ;;
		esac
		[ "$(cat "${FAKE_DEPLOYMENT_STATE}.current")" -eq 1 ]
		[ ! -e "${FAKE_DEPLOYMENT_STATE}" ]
		[ "$(cat "${FAKE_CLOCK}")" -eq 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
}

@test "Durable Object code update inputs reach only the deploying cf command" {
	export INPUT_DURABLE_OBJECTS_CODE_UPDATE_MODE=deferred INPUT_DURABLE_OBJECTS_CODE_UPDATE_MAX_DELAY=3600.5
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'workers versions create --prebuilt --mode production --worker worker'
	assert_file_contains "${FAKE_CF_LOG}" 'workers deployments create --worker worker --strategy percentage --versions [{"version_id":"11111111-1111-4111-8111-111111111111","percentage":100}] --durable-objects-code-update-mode deferred --durable-objects-code-update-max-delay 3600.5'
	[ "$(grep -c 'durable-objects' "${FAKE_CF_LOG}")" -eq 1 ]

	: >"${FAKE_CF_LOG}"
	: >"${GITHUB_OUTPUT}"
	rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
	printf '0' >"${FAKE_CLOCK}"
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	export INPUT_DURABLE_OBJECTS_CODE_UPDATE_MODE=immediate INPUT_DURABLE_OBJECTS_CODE_UPDATE_MAX_DELAY=
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'deploy --prebuilt --mode production --worker worker --durable-objects-code-update-mode immediate'
	assert_file_not_contains "${FAKE_CF_LOG}" 'max-delay'
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
}

@test "full deployment passes --no-provision only when provisioning is turned off" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'provision'

	export INPUT_PROVISION=false INPUT_DEPLOY_TRIGGERS=false
	run run_action dry-run
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'deploy --prebuilt --mode production --worker worker --dry-run --no-provision'

	: >"${FAKE_CF_LOG}"
	: >"${GITHUB_OUTPUT}"
	rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
	printf '0' >"${FAKE_CLOCK}"
	export INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'deploy --prebuilt --mode production --worker worker --no-provision'
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
}

@test "provision rejects unknown values and the versions strategy before publication" {
	for value in no FALSE ''; do
		export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true INPUT_PROVISION="${value}"
		run run_action production account token
		if [[ -z ${value} ]]; then
			[ "${status}" -eq 0 ]
			continue
		fi
		[ "${status}" -ne 0 ]
		[[ ${output} == *'provision must be true or false.'* ]]
	done
	: >"${FAKE_CF_LOG}"
	: >"${GITHUB_OUTPUT}"
	export INPUT_PRODUCTION_STRATEGY=versions INPUT_DEPLOY_TRIGGERS=false INPUT_PROVISION=false
	for mode in production dry-run preview-or-dry-run; do
		run run_action "${mode}" account token
		[ "${status}" -ne 0 ]
		[[ ${output} == *'provision false requires production-strategy deploy.'* ]]
	done
	assert_file_not_contains "${FAKE_CF_LOG}" 'create'
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "production omits Durable Object code update flags by default" {
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'durable-objects'
}

@test "invalid Durable Object code update inputs fail before publication" {
	for scenario in 'gradual:' ':60' 'immediate:60' 'deferred:86401' 'deferred:-1' 'deferred:1e3' 'deferred:0.0001' 'deferred:sixty'; do
		export INPUT_DURABLE_OBJECTS_CODE_UPDATE_MODE="${scenario%%:*}"
		export INPUT_DURABLE_OBJECTS_CODE_UPDATE_MAX_DELAY="${scenario#*:}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		[[ ${output} == *durable-objects-code-update* ]]
		assert_file_not_contains "${FAKE_CF_LOG}" 'versions create'
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
	export INPUT_DURABLE_OBJECTS_CODE_UPDATE_MODE=deferred INPUT_DURABLE_OBJECTS_CODE_UPDATE_MAX_DELAY=86400
	for mode in dry-run preview-or-dry-run worker-preview delete-preview; do
		run run_action "${mode}" account token
		[ "${status}" -ne 0 ]
		[[ ${output} == *'durable-objects-code-update-mode is only supported in production mode.'* ]]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
	assert_file_not_contains "${FAKE_CF_LOG}" 'create'
}

@test "full deployment fails without forcing cf over an active traffic split" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true FAKE_CF_FAILURE=traffic-split
	export INPUT_SECRETS_JSON='{"TOKEN":"test"}'
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'A non-interactive deploy requires explicit approval.'* ]]
	[[ ${output} == *'The active traffic split is unchanged.'* ]]
	[ "$(grep -c ' :: deploy --prebuilt' "${FAKE_CF_LOG}")" -eq 1 ]
	assert_file_not_contains "${FAKE_CF_LOG}" '--force'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers '
	[ ! -e "${FAKE_CURL_LOG}" ]
	[ ! -s "${GITHUB_OUTPUT}" ]
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
}

@test "full deployment still cleans private secrets after a Container failure" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	export INPUT_SECRETS_JSON='{"TOKEN":"test"}' FAKE_CF_FAILURE=containers
	run run_action production account token
	[ "${status}" -ne 0 ]
	[ "$(cat "${FAKE_CF_SECRETS_LOG}.mode")" = 600 ]
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "full deployment validates the individual deployment readback after the active list" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	for scenario in wrong-readback-version wrong-readback-percentage; do
		export FAKE_DEPLOYMENT_API="${scenario}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		[[ ${output} == *'Deployment readback did not match'* ]]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
}

@test "exact deployment visibility retries reads only then enables opted-in triggers" {
	export FAKE_DEPLOYMENT_API=delayed INPUT_DEPLOY_TRIGGERS=true
	run run_action production account sensitive-example-token
	[ "${status}" -eq 0 ]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}")" -eq 3 ]
	[ "$(grep -c 'workers versions create ' "${FAKE_CF_LOG}")" -eq 1 ]
	[ "$(grep -c 'workers deployments create ' "${FAKE_CF_LOG}")" -eq 1 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments get'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments list'
	assert_file_contains "${FAKE_CF_LOG}" 'workers triggers deploy'
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}.timeouts")" = $'30.000\n29.000\n28.000\n28.000' ]
	[[ ${output} != *sensitive-example-token* && ${output} != *sensitive-provider-message* ]]
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
}

@test "missing exact deployment expires at one 30-second deadline without republication" {
	export FAKE_DEPLOYMENT_API=missing INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *deployment_readback_pending* ]]
	[ "$(cat "${FAKE_CLOCK}")" -eq 30000 ]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}")" -eq 30 ]
	[ "$(grep -c 'workers versions create ' "${FAKE_CF_LOG}")" -eq 1 ]
	[ "$(grep -c 'workers deployments create ' "${FAKE_CF_LOG}")" -eq 1 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
	[ ! -s "${GITHUB_OUTPUT}" ]
	[ ! -s "${GITHUB_STEP_SUMMARY}" ]
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
}

@test "near-boundary exact deployment succeeds but late bodies and timeouts cannot" {
	export FAKE_DEPLOYMENT_API=near-boundary
	run run_action production account token
	[ "${status}" -eq 0 ]
	[ "$(cat "${FAKE_CLOCK}")" -eq 29999 ]
	[ "$(tail -1 "${FAKE_DEPLOYMENT_STATE}.timeouts")" = 0.001 ]
	for scenario in late-success request-timeout; do
		export FAKE_DEPLOYMENT_API="${scenario}" INPUT_DEPLOY_TRIGGERS=true
		printf '0' >"${FAKE_CLOCK}"
		: >"${GITHUB_OUTPUT}"
		: >"${FAKE_CF_LOG}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		[[ ${output} == *deployment_readback_pending* ]]
		[ ! -s "${GITHUB_OUTPUT}" ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
	done
}

@test "only typed40410336 retries and all schema or identity failures stop immediately" {
	for scenario in wrong-missing mixed-errors string-code malformed-missing empty-errors unauthorized forbidden rate-limit server redirect network malformed wrong-id wrong-readback-version wrong-percentage wrong-strategy multiple-versions non-array false-success multiple-json missing-multiple-json; do
		export FAKE_DEPLOYMENT_API="${scenario}" INPUT_DEPLOY_TRIGGERS=true
		rm -f "${FAKE_DEPLOYMENT_STATE}"
		printf '0' >"${FAKE_CLOCK}"
		: >"${GITHUB_OUTPUT}"
		: >"${GITHUB_STEP_SUMMARY}"
		: >"${FAKE_CF_LOG}"
		run run_action production account sensitive-example-token
		[ "${status}" -ne 0 ]
		[ "$(cat "${FAKE_DEPLOYMENT_STATE}")" -eq 1 ]
		[ "$(cat "${FAKE_CLOCK}")" -eq 0 ]
		[ "$(grep -c 'workers deployments create ' "${FAKE_CF_LOG}")" -eq 1 ]
		[ "$(grep -c 'workers versions create ' "${FAKE_CF_LOG}")" -eq 1 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
		[ ! -s "${GITHUB_STEP_SUMMARY}" ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
		[[ ${output} != *sensitive-example-token* && ${output} != *sensitive-provider-message* ]]
		[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
	done
}

@test "unsafe production identifiers or token headers fail before upload" {
	export INPUT_WORKER=worker
	# run_action fixes the Worker; account and token still exercise the actual input boundary.
	for account in '../other' 'bad name'; do
		run run_action production "${account}" token
		[ "${status}" -ne 0 ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
	done
	run run_action production account $'token\nextra-header'
	[ "${status}" -ne 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
}

@test "a current list that lags the exact resource is read again within the budget" {
	export FAKE_CURRENT_DEPLOYMENT=lagging INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -eq 0 ]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}")" -eq 1 ]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}.current")" -eq 3 ]
	[ "$(cat "${FAKE_CLOCK}")" -eq 2000 ]
	[[ ${output} == *'Current deployment list matched after 3 read(s).'* ]]
	[ "$(grep -c 'workers deployments create ' "${FAKE_CF_LOG}")" -eq 1 ]
	[ "$(grep -c 'workers versions create ' "${FAKE_CF_LOG}")" -eq 1 ]
	assert_file_contains "${FAKE_CF_LOG}" 'workers triggers deploy'
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
}

@test "a current list that never shows the new deployment fails with what it listed" {
	for scenario in previous wrong-id empty bad-created-on; do
		export FAKE_CURRENT_DEPLOYMENT="${scenario}" INPUT_DEPLOY_TRIGGERS=true
		rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
		printf '0' >"${FAKE_CLOCK}"
		: >"${GITHUB_OUTPUT}"
		: >"${GITHUB_STEP_SUMMARY}"
		: >"${FAKE_CF_LOG}"
		run run_action production account sensitive-example-token
		[ "${status}" -ne 0 ]
		[[ ${output} == *deployment_readback_current_mismatch* ]]
		[[ ${output} != *deployment_readback_pending* ]]
		[ "$(cat "${FAKE_DEPLOYMENT_STATE}")" -eq 1 ]
		[ "$(cat "${FAKE_DEPLOYMENT_STATE}.current")" -eq 30 ]
		[ "$(cat "${FAKE_CLOCK}")" -eq 30000 ]
		[[ ${output} == *'Current deployment list after 30 read(s): expected 22222222-2222-4222-8222-222222222222 serving 11111111-1111-4111-8111-111111111111 at 100%, first listed '* ]]
		[ "$(grep -c 'workers deployments create ' "${FAKE_CF_LOG}")" -eq 1 ]
		[ "$(grep -c 'workers versions create ' "${FAKE_CF_LOG}")" -eq 1 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
		[ ! -s "${GITHUB_STEP_SUMMARY}" ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
		[[ ${output} != *sensitive-example-token* && ${output} != *sensitive-provider-message* && ${output} != *sensitive-author* ]]
		[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
	done
	export FAKE_CURRENT_DEPLOYMENT=previous
	rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
	printf '0' >"${FAKE_CLOCK}"
	run run_action production account token
	[[ ${output} == *'first listed 33333333-3333-4333-8333-333333333333 created_on=2026-11-14T06:40:00Z versions=44444444-4444-4444-8444-444444444444@100%.'* ]]
	export FAKE_CURRENT_DEPLOYMENT=empty
	rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
	printf '0' >"${FAKE_CLOCK}"
	run run_action production account token
	[[ ${output} == *'first listed none.'* ]]
	export FAKE_CURRENT_DEPLOYMENT=bad-created-on
	rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
	printf '0' >"${FAKE_CLOCK}"
	run run_action production account token
	[[ ${output} == *'first listed 33333333-3333-4333-8333-333333333333 created_on=unknown versions='* ]]
}

@test "a mismatch followed by a late response prints the last checked list" {
	export FAKE_CURRENT_DEPLOYMENT=previous-then-late INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *deployment_readback_current_mismatch* ]]
	[[ ${output} != *deployment_readback_pending* ]]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}.current")" -eq 2 ]
	[[ ${output} == *'Current deployment list after 1 read(s): '*'first listed 33333333-3333-4333-8333-333333333333 '* ]]
	[[ ${output} != *sensitive-provider-message* ]]
	[ ! -s "${GITHUB_OUTPUT}" ]
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
	export FAKE_CURRENT_DEPLOYMENT=previous-then-timeout
	rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
	printf '0' >"${FAKE_CLOCK}"
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *deployment_readback_current_mismatch* ]]
	[[ ${output} == *'first listed 33333333-3333-4333-8333-333333333333 '* ]]
	[[ ${output} != *sensitive-provider-message* ]]
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "a list request or HTTP failure after a mismatch still fails as a request failure" {
	export FAKE_CURRENT_DEPLOYMENT=previous-then-forbidden INPUT_DEPLOY_TRIGGERS=true
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *deployment_readback_current_failed* ]]
	[[ ${output} != *deployment_readback_current_mismatch* ]]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}.current")" -eq 2 ]
	[ "$(cat "${FAKE_CLOCK}")" -eq 1000 ]
	[[ ${output} != *sensitive-provider-message* ]]
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "the new deployment listed with other versions fails without waiting" {
	for scenario in wrong-version wrong-percentage; do
		export FAKE_CURRENT_DEPLOYMENT="${scenario}" INPUT_DEPLOY_TRIGGERS=true
		rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
		printf '0' >"${FAKE_CLOCK}"
		: >"${GITHUB_OUTPUT}"
		: >"${FAKE_CF_LOG}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		[[ ${output} == *deployment_readback_current_mismatch* ]]
		[[ ${output} == *'Current deployment list after 1 read(s): '* ]]
		[ "$(cat "${FAKE_DEPLOYMENT_STATE}.current")" -eq 1 ]
		[ "$(cat "${FAKE_CLOCK}")" -eq 0 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
	done
}

@test "current list request and schema failures stop without waiting" {
	for scenario in bad-id bad-versions bad-version-id malformed collection-multiple-json forbidden missing network late timeout; do
		export FAKE_CURRENT_DEPLOYMENT="${scenario}" INPUT_DEPLOY_TRIGGERS=true
		rm -f "${FAKE_DEPLOYMENT_STATE}" "${FAKE_DEPLOYMENT_STATE}.current"
		printf '0' >"${FAKE_CLOCK}"
		: >"${GITHUB_OUTPUT}"
		: >"${GITHUB_STEP_SUMMARY}"
		: >"${FAKE_CF_LOG}"
		: >"${FAKE_CURL_LOG}"
		run run_action production account sensitive-example-token
		[ "${status}" -ne 0 ]
		[[ ${output} != *deployment_readback_current_mismatch* ]]
		[ "$(cat "${FAKE_DEPLOYMENT_STATE}")" -eq 1 ]
		[ "$(wc -l <"${FAKE_CURL_LOG}")" -eq 2 ]
		[ "$(grep -c 'workers deployments create ' "${FAKE_CF_LOG}")" -eq 1 ]
		[ "$(grep -c 'workers versions create ' "${FAKE_CF_LOG}")" -eq 1 ]
		[ ! -s "${GITHUB_OUTPUT}" ]
		[ ! -s "${GITHUB_STEP_SUMMARY}" ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers'
		[[ ${output} != *sensitive-example-token* && ${output} != *sensitive-provider-message* ]]
		[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
	done
}

@test "v2 environments without GNU date retain the existing pinned CLI readback" {
	export FAKE_DATE_UNSUPPORTED=true
	run run_action production account token
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'workers deployments get 22222222-2222-4222-8222-222222222222 --worker worker'
	[ ! -e "${FAKE_CURL_LOG}" ]
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
}

@test "v2 environments without curl retain the existing pinned CLI readback" {
	local minimal_path="${BATS_TEST_TMPDIR}/without-curl"
	mkdir -p "${minimal_path}"
	for name in env bash dirname jq date cat mktemp rm; do
		ln -s "$(command -v "${name}")" "${minimal_path}/${name}"
	done
	ln -s "${repo_root}/tests/fake-bin/mise" "${minimal_path}/mise"
	ln -s "${repo_root}/tests/fake-bin/cf" "${minimal_path}/cf"
	run env PATH="${minimal_path}" INPUT_MODE=production INPUT_WORKING_DIRECTORY=worker \
		INPUT_WORKER=worker INPUT_CLOUDFLARE_ACCOUNT_ID=account INPUT_CLOUDFLARE_API_TOKEN=token \
		"${repo_root}/src/deploy.sh"
	[ "${status}" -eq 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'workers deployments get 22222222-2222-4222-8222-222222222222 --worker worker'
	[ ! -e "${FAKE_CURL_LOG}" ]
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
}

@test "full deployment without curl fails before publication" {
	local minimal_path="${BATS_TEST_TMPDIR}/without-curl"
	mkdir -p "${minimal_path}"
	for name in env bash dirname jq date cat mktemp rm; do
		ln -s "$(command -v "${name}")" "${minimal_path}/${name}"
	done
	ln -s "${repo_root}/tests/fake-bin/mise" "${minimal_path}/mise"
	ln -s "${repo_root}/tests/fake-bin/cf" "${minimal_path}/cf"
	run env PATH="${minimal_path}" INPUT_MODE=production INPUT_WORKING_DIRECTORY=worker \
		INPUT_WORKER=worker INPUT_CLOUDFLARE_ACCOUNT_ID=account INPUT_CLOUDFLARE_API_TOKEN=token \
		INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true "${repo_root}/src/deploy.sh"
	[ "${status}" -ne 0 ]
	[[ ${output} == *'production-strategy deploy requires curl and GNU date'* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'deploy --prebuilt'
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "a missing enhanced readback helper fails before publication" {
	local action_copy="${BATS_TEST_TMPDIR}/action"
	mkdir -p "${action_copy}/src"
	cp "${repo_root}/src/deploy.sh" "${repo_root}/src/cf.sh" "${action_copy}/src/"
	run env INPUT_MODE=production INPUT_WORKING_DIRECTORY=worker INPUT_WORKER=worker \
		INPUT_CLOUDFLARE_ACCOUNT_ID=account INPUT_CLOUDFLARE_API_TOKEN=token \
		"${action_copy}/src/deploy.sh"
	[ "${status}" -ne 0 ]
	[[ ${output} == *deployment_readback_helper_unavailable* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers deployments create'
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "the native composite production invocation works without Bats observation variables" {
	run env -u FAKE_CURL_LOG -u FAKE_CURL_STATE -u FAKE_DEPLOYMENT_STATE -u FAKE_CLOCK \
		-u FAKE_CF_LOG -u FAKE_MISE_LOG -u FAKE_CF_SECRETS_LOG \
		INPUT_MODE=production INPUT_WORKING_DIRECTORY=worker INPUT_WORKER=worker \
		INPUT_BUILD_MODE=production INPUT_CLOUDFLARE_ACCOUNT_ID=account \
		INPUT_CLOUDFLARE_API_TOKEN=token INPUT_PRODUCTION_STRATEGY=versions \
		INPUT_DEPLOY_TRIGGERS=false \
		bash -c '"$1/src/check-cf.sh" && "$1/src/deploy.sh"' -- "${repo_root}"
	[ "${status}" -eq 0 ]
	assert_file_contains "${GITHUB_OUTPUT}" 'effective-mode=production'
	assert_file_contains "${GITHUB_OUTPUT}" 'version-id=11111111-1111-4111-8111-111111111111'
	assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
	assert_file_contains "${GITHUB_OUTPUT}" 'triggers-deployed=false'
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
	[ ! -e "${FAKE_DEPLOYMENT_STATE}" ]
	[ ! -e "${FAKE_CURL_LOG}" ]
}

set_domain_fixture() {
	export INPUT_DEPLOY_TRIGGERS=true
	printf '%s\n' '{"name":"worker","domains":["example.com"]}' >"${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/default/worker.config.json"
}

@test "domain guard verifies existing attachments three times" {
	set_domain_fixture
	run run_action production account token
	[ "${status}" -eq 0 ]
	[ "$(cat "${FAKE_CURL_STATE}")" -eq 3 ]
	assert_file_contains "${GITHUB_OUTPUT}" 'triggers-deployed=true'
}

@test "domain guard permits a new nonconflicting domain and requires it after deploy" {
	set_domain_fixture
	export FAKE_DOMAIN_API=added
	run run_action production account token
	[ "${status}" -eq 0 ]
	[ "$(cat "${FAKE_CURL_STATE}")" -eq 3 ]
}

@test "domain guard stops before publication on failures and ownership conflicts" {
	set_domain_fixture
	for scenario in forbidden network malformed missing-array empty modified wrong-worker wrong-host malformed-flags removed conflict; do
		export FAKE_DOMAIN_API="${scenario}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
		[ ! -s "${GITHUB_OUTPUT}" ]
		[[ ${output} != *'Bearer token'* ]]
	done
}

@test "domain guard logs only bounded numeric error diagnostics" {
	set_domain_fixture
	for scenario in forbidden malformed-error excess-errors; do
		export FAKE_DOMAIN_API="${scenario}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		case "${scenario}" in
		forbidden) [[ ${output} == *'HTTP status: 403; Cloudflare error codes: [10000]'* ]] ;;
		malformed-error) [[ ${output} == *'HTTP status: 502; Cloudflare error codes: []'* ]] ;;
		excess-errors) [[ ${output} == *'HTTP status: 429; Cloudflare error codes: []'* ]] ;;
		esac
		[[ ${output} == *'domain_guard_response_failed'* ]]
		[[ ${output} != *'secret-'* && ${output} != *'sensitive-provider-message'* && ${output} != *'Bearer token'* ]]
		assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
}

@test "domain guard checks again before trigger writes" {
	set_domain_fixture
	export FAKE_DOMAIN_API=late-conflict
	run run_action production account token
	[ "${status}" -ne 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'workers deployments create'
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers triggers deploy'
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "domain guard refuses a domain still missing after trigger deployment" {
	set_domain_fixture
	export FAKE_DOMAIN_API=persistent-added
	run run_action production account token
	[ "${status}" -ne 0 ]
	assert_file_contains "${FAKE_CF_LOG}" 'workers triggers deploy'
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "domain guard checks the full deployment strategy before mutation" {
	set_domain_fixture
	export INPUT_PRODUCTION_STRATEGY=deploy FAKE_DOMAIN_API=conflict
	run run_action production account token
	[ "${status}" -ne 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" ' :: deploy '
}

@test "domain guard rejects duplicate Worker identities before publication" {
	set_domain_fixture
	mkdir -p "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/another"
	cp "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/default/worker.config.json" "${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/another/worker.config.json"
	run run_action production account token
	[ "${status}" -ne 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
}

@test "domain guard rejects an artifact targeting a different account" {
	set_domain_fixture
	printf '%s\n' '{"accountId":"different-account"}' >"${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/config.json"
	run run_action production account token
	[ "${status}" -ne 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
}

@test "domain guard verifies explicitly declared domain flags" {
	set_domain_fixture
	printf '%s\n' '{"name":"worker","domains":[{"hostname":"example.com","production":false,"previews":true}]}' >"${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/default/worker.config.json"
	run run_action production account token
	[ "${status}" -ne 0 ]
	assert_file_not_contains "${FAKE_CF_LOG}" 'workers versions create'
}

set_observability_fixture() {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	printf '%s\n' '{"name":"worker","observability":{"enabled":true,"issues":{"enabled":true},"logs":{"enabled":true,"headSamplingRate":1,"invocationLogs":true}}}' \
		>"${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/default/worker.config.json"
}

@test "full deployment verifies declared observability in snake case" {
	set_observability_fixture
	export FAKE_SCRIPT_SETTINGS=declared
	run run_action production account token
	[ "${status}" -eq 0 ]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}.settings")" -eq 1 ]
	assert_file_contains "${GITHUB_STEP_SUMMARY}" 'Observability settings matched the Build Output.'
}

@test "an undeclared observability block is not read back" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	for scenario in declared forbidden; do
		export FAKE_SCRIPT_SETTINGS="${scenario}"
		: >"${GITHUB_OUTPUT}"
		: >"${GITHUB_STEP_SUMMARY}"
		run run_action production account token
		[ "${status}" -eq 0 ]
		[ ! -e "${FAKE_DEPLOYMENT_STATE}.settings" ]
		assert_file_contains "${GITHUB_STEP_SUMMARY}" 'Observability is not declared in the Build Output, so its settings were not read back.'
		assert_file_not_contains "${GITHUB_STEP_SUMMARY}" 'Observability settings matched'
		assert_file_contains "${GITHUB_OUTPUT}" 'deployment-id=22222222-2222-4222-8222-222222222222'
	done
}

@test "a declared field the readback omits is a mismatch" {
	set_observability_fixture
	export FAKE_SCRIPT_SETTINGS=absent
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'Script settings differing from the Build Output: ["observability.enabled","observability.issues.enabled","observability.logs.enabled","observability.logs.head_sampling_rate","observability.logs.invocation_logs"]'* ]]
	[[ ${output} == *script_settings_readback_mismatch* ]]
	[ ! -s "${GITHUB_OUTPUT}" ]
}

@test "script settings that lag the deployment are read again within their own budget" {
	set_observability_fixture
	export FAKE_SCRIPT_SETTINGS=lagging
	run run_action production account token
	[ "${status}" -eq 0 ]
	[ "$(cat "${FAKE_DEPLOYMENT_STATE}.settings")" -eq 3 ]
	[ "$(grep -c 'deploy --prebuilt' "${FAKE_CF_LOG}")" -eq 1 ]
}

@test "script settings that never match fail after 30 seconds without redeploying" {
	set_observability_fixture
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'Script settings differing from the Build Output: ["observability.enabled","observability.issues.enabled","observability.logs.enabled"]'* ]]
	[[ ${output} == *script_settings_readback_mismatch* ]]
	[ "$(cat "${FAKE_CLOCK}")" -eq 30000 ]
	[ "$(grep -c 'deploy --prebuilt' "${FAKE_CF_LOG}")" -eq 1 ]
	[ ! -s "${GITHUB_OUTPUT}" ]
	[ ! -s "${GITHUB_STEP_SUMMARY}" ]
	[ -z "$(find "${RUNNER_TEMP}" -type f -print -quit)" ]
}

@test "script settings request and schema failures stop without exposing provider text" {
	set_observability_fixture
	for scenario in forbidden malformed invalid-observability false-success network; do
		export FAKE_SCRIPT_SETTINGS="${scenario}"
		rm -f "${FAKE_DEPLOYMENT_STATE}.settings"
		printf '0' >"${FAKE_CLOCK}"
		: >"${GITHUB_OUTPUT}"
		run run_action production account sensitive-example-token
		[ "${status}" -ne 0 ]
		[ "$(cat "${FAKE_DEPLOYMENT_STATE}.settings")" -eq 1 ]
		[ "$(cat "${FAKE_CLOCK}")" -eq 0 ]
		case "${scenario}" in
		forbidden) [[ ${output} == *'Script settings HTTP status: 403; Cloudflare error codes: [10000]'* ]] ;;
		network) [[ ${output} == *script_settings_readback_request_failed* ]] ;;
		*) [[ ${output} == *script_settings_readback_response_failed* ]] ;;
		esac
		[[ ${output} != *sensitive-example-token* && ${output} != *sensitive-provider-message* ]]
		[ ! -s "${GITHUB_OUTPUT}" ]
	done
}

@test "invalid or ambiguous Build Output observability fails before publication" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true
	local output_root="${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers"
	printf '%s\n' '{"name":"worker","observability":true}' >"${output_root}/default/worker.config.json"
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *script_settings_build_output_invalid* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'deploy --prebuilt'
	printf '%s\n' '{"name":"worker"}' >"${output_root}/default/worker.config.json"
	mkdir -p "${output_root}/copy"
	printf '%s\n' '{"name":"worker"}' >"${output_root}/copy/worker.config.json"
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *script_settings_build_output_invalid* ]]
	rm -r "${output_root}/copy" "${output_root}/default"
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *script_settings_build_output_missing* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'deploy --prebuilt'
	[ ! -s "${GITHUB_OUTPUT}" ]
	[ ! -e "${FAKE_CURL_LOG}" ]
}

@test "a settings mismatch observed before a late request still reports its paths" {
	set_observability_fixture
	export FAKE_CURL_LATENCY_MS=150
	run run_action production account token
	[ "${status}" -ne 0 ]
	[[ ${output} == *'Script settings differing from the Build Output: ["observability.enabled","observability.issues.enabled","observability.logs.enabled"]'* ]]
	[[ ${output} == *script_settings_readback_mismatch* ]]
	[[ ${output} != *script_settings_readback_pending* ]]
}

@test "declared arrays compare whole and a different response shape is a mismatch" {
	export INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true FAKE_SCRIPT_SETTINGS=custom
	printf '%s\n' '{"name":"worker","observability":{"enabled":true,"logs":{"enabled":true,"destinations":["a"]}}}' \
		>"${GITHUB_WORKSPACE}/worker/.cloudflare/output/v1/workers/default/worker.config.json"
	local -A expected=(
		['{"enabled":true,"logs":{"enabled":true,"destinations":["a","b"]}}']='["observability.logs.destinations"]'
		['{"enabled":true,"logs":false}']='["observability.logs.enabled","observability.logs.destinations"]'
	)
	local actual
	for actual in "${!expected[@]}"; do
		export FAKE_SCRIPT_SETTINGS_OBSERVABILITY="${actual}"
		printf '0' >"${FAKE_CLOCK}"
		run run_action production account token
		[ "${status}" -ne 0 ]
		[[ ${output} == *script_settings_readback_mismatch* ]]
		[[ ${output} == *"Script settings differing from the Build Output: ${expected[${actual}]}"$'\n'* ||
			${output} == *"Script settings differing from the Build Output: ${expected[${actual}]}" ]]
	done
	export FAKE_SCRIPT_SETTINGS_OBSERVABILITY='{"enabled":true,"head_sampling_rate":1,"logs":{"enabled":true,"destinations":["a"],"persist":true}}'
	printf '0' >"${FAKE_CLOCK}"
	run run_action production account token
	[ "${status}" -eq 0 ]
}

@test "a missing script settings helper fails full deployment before publication" {
	local action_copy="${BATS_TEST_TMPDIR}/action"
	mkdir -p "${action_copy}/src"
	cp "${repo_root}/src/deploy.sh" "${repo_root}/src/cf.sh" "${repo_root}/src/deployment-readback.sh" "${action_copy}/src/"
	run env INPUT_MODE=production INPUT_WORKING_DIRECTORY=worker INPUT_WORKER=worker \
		INPUT_CLOUDFLARE_ACCOUNT_ID=account INPUT_CLOUDFLARE_API_TOKEN=token \
		INPUT_PRODUCTION_STRATEGY=deploy INPUT_DEPLOY_TRIGGERS=true \
		"${action_copy}/src/deploy.sh"
	[ "${status}" -ne 0 ]
	[[ ${output} == *script_settings_helper_unavailable* ]]
	assert_file_not_contains "${FAKE_CF_LOG}" 'deploy --prebuilt'
	[ ! -s "${GITHUB_OUTPUT}" ]
}

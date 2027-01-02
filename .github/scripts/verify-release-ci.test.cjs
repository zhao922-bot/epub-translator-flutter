const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { verify } = require('./verify-release-ci.cjs');

const commit = '1'.repeat(40);
const old = '2'.repeat(40);
const current = {
  RELEASE_SHA: commit,
  LIVE_TAG_SHA: commit,
  CI_WINDOWS_SHA: commit,
  CI_ANDROID_SHA: commit,
  CI_RESULT: 'success',
};

for (const [field, value] of [
  ['CI_RESULT', 'failure'], ['CI_RESULT', 'cancelled'],
  ['CI_RESULT', 'skipped'], ['CI_RESULT', 'in_progress'],
  ['CI_RESULT', ''], ['CI_WINDOWS_SHA', ''], ['CI_ANDROID_SHA', ''],
  ['CI_WINDOWS_SHA', old], ['CI_ANDROID_SHA', old], ['LIVE_TAG_SHA', old],
  ['RELEASE_SHA', old], ['RELEASE_SHA', ''],
]) {
  test(`block publication with ${field}=${value}`, () => {
    assert.throws(() => verify({ ...current, [field]: value }));
  });
}

test('only complete CI for both platforms and the current tag may publish', () => {
  assert.throws(() => verify({ ...current, CI_WINDOWS_SHA: old, CI_ANDROID_SHA: old }));
  assert.doesNotThrow(() => verify(current));
});

test('publish requires reusable CI and checks the live tag before creating a release', () => {
  const read = name => readFileSync(join(__dirname, '..', 'workflows', name), 'utf8').replaceAll('\r', '');
  const release = read('release.yml');
  const ci = read('ci.yml');
  const publish = release.split('\n  publish:\n')[1];
  assert.match(release, /uses: \.\/\.github\/workflows\/ci\.yml/);
  assert.ok(release.includes('source_sha: ${{ needs.prepare.outputs.sha }}'));
  assert.match(publish, /needs: \[.*\bverify\b.*\]/);
  assert.ok(publish.includes('needs.verify.outputs.windows_sha'));
  assert.ok(publish.includes('needs.verify.outputs.android_sha'));
  const gate = publish.indexOf('node .github/scripts/verify-release-ci.cjs');
  assert.ok(gate > 0 && gate < publish.indexOf('gh release create'));
  assert.match(ci, /workflow_call:/);
  assert.equal(ci.split('ref: ${{ inputs.source_sha || github.sha }}').length - 1, 2);
});

test('only reusable CI stages the tested Windows build, after package validation', () => {
  const read = name => readFileSync(join(__dirname, '..', 'workflows', name), 'utf8').replaceAll('\r', '');
  const ci = read('ci.yml');
  const release = read('release.yml');
  assert.doesNotMatch(release, /release-windows|flutter build windows/);
  assert.ok(release.includes('release_tag: ${{ needs.prepare.outputs.tag }}'));
  assert.equal(ci.match(/flutter build windows/g)?.length, 1);
  const validation = ci.indexOf('scripts\\package-windows.ps1');
  const staging = ci.indexOf('uses: actions/upload-artifact@v4');
  assert.ok(validation > 0 && staging > validation);
  assert.ok(ci.slice(validation, staging).includes("inputs.release_tag != '' && inputs.source_sha == steps.source.outputs.sha"));
  for (const suffix of ['-setup.exe', '.zip']) {
    assert.ok(ci.includes('dist/folioferry-${{ inputs.release_tag }}-windows-x64' + suffix));
  }
  assert.equal(ci.match(/uses: \.\/\.github\/actions\/cargo-cache/g)?.length, 2);
  assert.match(release, /uses: \.\/\.github\/actions\/cargo-cache/);
});

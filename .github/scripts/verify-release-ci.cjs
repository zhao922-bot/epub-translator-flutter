// Read only evidence produced inside this run. No release credentials or
// network access are needed to exercise the guard.
function verify({ RELEASE_SHA, LIVE_TAG_SHA, CI_RESULT, CI_WINDOWS_SHA, CI_ANDROID_SHA }) {
  if (!/^[a-f0-9]{40}$/.test(RELEASE_SHA) || CI_RESULT !== 'success') {
    throw new Error('Release requires a complete commit SHA and successful CI.');
  }
  if (LIVE_TAG_SHA !== RELEASE_SHA || CI_WINDOWS_SHA !== RELEASE_SHA ||
      CI_ANDROID_SHA !== RELEASE_SHA) {
    throw new Error('Tag, Windows tests and Android tests must match the release commit.');
  }
}

module.exports = { verify };
if (require.main === module) verify(process.env);

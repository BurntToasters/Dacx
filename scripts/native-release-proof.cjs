const path = require('node:path');

const PINNED_FFMPEG_VERSION = '9.0.2';
const PINNED_MPV_VERSION = '0.42.0';

function acceptsPinnedNativeVersions(ffmpegVersion, mpvVersion, platform) {
  if (!['windows', 'macos', 'linux'].includes(platform)) return false;
  const suffix = platform === 'macos' ? '(?:-dirty)?' : '';
  const ffmpeg = typeof ffmpegVersion === 'string' ? ffmpegVersion.trim() : '';
  const mpv = typeof mpvVersion === 'string' ? mpvVersion.trim() : '';
  return new RegExp(`^n?${PINNED_FFMPEG_VERSION.replaceAll('.', '\\.')}${suffix}$`, 'u')
      .test(ffmpeg) &&
    new RegExp(`^mpv v${PINNED_MPV_VERSION.replaceAll('.', '\\.')}${suffix}$`, 'u')
      .test(mpv);
}

function packagePathApi(platform) {
  return platform === 'windows' ? path.win32 : path.posix;
}

function expectedPackagedLibraryPath(platform, executablePath) {
  if (!['windows', 'macos', 'linux'].includes(platform) ||
      typeof executablePath !== 'string') return null;
  const pathApi = packagePathApi(platform);
  if (!pathApi.isAbsolute(executablePath)) return null;
  const executableDirectory = pathApi.dirname(executablePath);
  if (platform === 'windows') return pathApi.join(executableDirectory, 'libmpv-2.dll');
  if (platform === 'macos') {
    return pathApi.join(
      pathApi.dirname(executableDirectory),
      'Frameworks',
      'Mpv.framework',
      'Mpv',
    );
  }
  return pathApi.join(executableDirectory, 'lib', 'libmpv.so.2');
}

function normalizeMacFrameworkPath(value) {
  return path.posix.normalize(value).replace(
    /\/Mpv\.framework\/Versions\/(?:A|Current)\/Mpv$/u,
    '/Mpv.framework/Mpv',
  );
}

function pathsEqualForPlatform(actual, expected, platform) {
  if (!['windows', 'macos', 'linux'].includes(platform) ||
      typeof actual !== 'string' || typeof expected !== 'string') return false;
  const pathApi = packagePathApi(platform);
  if (!pathApi.isAbsolute(actual) || !pathApi.isAbsolute(expected)) return false;
  const normalize = platform === 'macos'
    ? normalizeMacFrameworkPath
    : pathApi.normalize.bind(pathApi);
  const lhs = normalize(actual);
  const rhs = normalize(expected);
  return platform === 'windows'
    ? lhs.toLowerCase() === rhs.toLowerCase()
    : lhs === rhs;
}

module.exports = {
  PINNED_FFMPEG_VERSION,
  PINNED_MPV_VERSION,
  acceptsPinnedNativeVersions,
  expectedPackagedLibraryPath,
  pathsEqualForPlatform,
};
